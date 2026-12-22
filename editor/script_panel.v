module editor

import protocol
import ui

// Script panel (M6c Task 5): a collapsible "Scripts" section at the bottom of the left column. A row: status dot, name,
// handler count,
// reload and unload. The compile errors of the selected script and its last 8 runtime errors are shown below. All texts are built in fixed buffers:
// no frame allocation while idle (compile error text only when the error set changes; runtime errors on a 500 ms poll).
// Writes to the world happen only through script.load / script.reload / script.unload requests.

const sp_max_rows = 24 // shortcut: at most 24 script rows are drawn; more are not visible in the list, upgrade: grow if needed.
const sp_err_slots = 8
const sp_poll_ms = f64(500)
const sp_tip_cap = 320
const sp_h_min = f32(96)
const sp_h_max = f32(420)
const sp_dot = f32(8)
const sp_ok = u8(0)
const sp_bad = u8(1)
const sp_gone = u8(2)

// One record in the runtime error ring (copied from the script.errors response).
struct RtErr {
mut:
	text [status_cap]u8
	len  int
	a    int // end of the position text
	b    int // end of the error code (code [a+1, b), message [b+1, len))
}

struct ScriptPanel {
mut:
	h        f32  = 272 // panel height (the splitter changes it); a deviation from the 160 in plan C11: at 160, runtime errors were scrolled out of view
	open     bool = true // is the section open (one frame behind)
	n        int
	names    [sp_max_rows][status_cap]u8
	name_len [sp_max_rows]int
	counts   [sp_max_rows][status_cap]u8
	count_n  [sp_max_rows]int
	handlers [sp_max_rows]int
	state    [sp_max_rows]u8
	refus    [sp_max_rows]u8 // protocol.refusal_*: why the watcher's reload is pending
	row_r    [sp_max_rows]ui.Rect
	reload_r [sp_max_rows]ui.Rect
	remove_r [sp_max_rows]ui.Rect
	load_r   ui.Rect
	sel      [status_cap]u8
	more     [status_cap]u8 // "+N more lines" text
	more_n   int
	errs_top bool // selection changed: the error area's scroll goes back to the top
	sel_len  int
	// Compile errors of the selected script.
	ce_sig  u64
	ce_n    int
	ce_more int
	ce_text [sp_err_slots][status_cap]u8
	ce_len  [sp_err_slots]int
	ce_a    [sp_err_slots]int
	ce_b    [sp_err_slots]int
	ce_tip  [sp_err_slots][sp_tip_cap]u8 // hint: the full message, with the code explanation
	tip_len [sp_err_slots]int
	ce_doc  [sp_err_slots]int // doc_codes index; -1: no explanation
	// schema.script error descriptions: fetched on the first error.
	docs_loaded bool
	doc_codes   []string
	doc_descs   []string
	// Runtime errors: an 8-entry ring (the oldest is head), polled every 500 ms via script.errors.
	rt_sel     [status_cap]u8 // the script the ring belongs to (reset when the selection changes)
	rt_sel_len int
	rt        [sp_err_slots]RtErr
	rt_head   int
	rt_n      int
	polled    bool
	poll_ms   f64
	poll_tick u64
	last_tick u64
	seen      int // number of records already taken at last_tick (since_tick is inclusive, so repeats are skipped)
	// Layout migration counter (layout_generation).
	layout_seen int
}

fn (e &Editor) sp_name(i int) string {
	return unsafe { tos(&e.sp.names[i][0], e.sp.name_len[i]) }
}

fn (e &Editor) sp_sel() string {
	return unsafe { tos(&e.sp.sel[0], e.sp.sel_len) }
}

// Start of frame: layout migration reset, row cache, runtime error polling, compile error texts.
fn (mut e Editor) sp_frame(mut srv protocol.Server) {
	e.sp_layout_sync(mut srv)
	e.sp_sync(srv)
	e.sp_poll(mut srv)
	e.sp_ce_sync(mut srv)
}

// If the layout migration counter changed, the layout caches are reset. Called at the start of the frame and right after the panel's own migration buttons
// (the inspector is drawn later in the same frame, so a stale field error must not appear for a frame).
fn (mut e Editor) sp_layout_sync(mut srv protocol.Server) {
	lg := srv.layout_generation()
	if lg != e.sp.layout_seen {
		e.sp.layout_seen = lg
		// Migration clears the history and changes the field indices: the open drag group and field errors become invalid.
		if e.ins.grouping {
			srv.history_end_group()
			e.ins.grouping = false
		}
		e.ins.reset_layout()
		e.hier.reset_layout(srv.registry())
	}
}

fn (mut e Editor) sp_sync(srv &protocol.Server) {
	n := srv.script_count()
	e.sp.n = if n < sp_max_rows { n } else { sp_max_rows }
	mut found := false
	for i in 0 .. e.sp.n {
		info := srv.script_info_at(i)
		e.sp.name_len[i] = put_str(mut e.sp.names[i], 0, info.name)
		e.sp.handlers[i] = info.handlers
		e.sp.refus[i] = info.refusal
		e.sp.count_n[i] = put_uint(mut e.sp.counts[i], 0, u64(info.handlers))
		e.sp.state[i] = if info.missing {
			sp_gone
		} else if !info.ok {
			sp_bad
		} else {
			sp_ok
		}
		if e.sp_name(i) == e.sp_sel() {
			found = true
		}
	}
	// If the selected script was unloaded, or none was selected, the first script is selected.
	if !found {
		e.sp.sel_len = if e.sp.n > 0 { put_str(mut e.sp.sel, 0, e.sp_name(0)) } else { 0 }
	}
	// The runtime error ring belongs only to the selected script: it is reset when the selection changes and read again from the server ring.
	if e.sp_sel() != unsafe { tos(&e.sp.rt_sel[0], e.sp.rt_sel_len) } {
		e.sp.rt_sel_len = put_str(mut e.sp.rt_sel, 0, e.sp_sel())
		e.sp.rt_n = 0
		e.sp.rt_head = 0
		e.sp.last_tick = 0
		e.sp.seen = 0
		e.sp.polled = false
		e.sp.errs_top = true
	}
}

// script.errors poll: at most every 500 ms, while a script exists and the tick has changed. Because
// since_tick is inclusive, records of the last tick that were already taken (seen) are skipped;
// info records are counted but not shown.
fn (mut e Editor) sp_poll(mut srv protocol.Server) {
	if e.sp.n == 0 {
		return
	}
	// shortcut: while paused, runtime errors produced without a tick change stay hidden until the tick advances (or the selection changes); script.errors allocates an array on each call, so it is not polled while idle. upgrade: the server tracks an error counter.
	if e.sp.polled && (srv.tick() == e.sp.poll_tick || e.now_ms - e.sp.poll_ms < sp_poll_ms) {
		return
	}
	e.sp.polled = true
	e.sp.poll_ms = e.now_ms
	e.sp.poll_tick = srv.tick()
	// shortcut: a reset is detected only at poll time and only if the tick went backwards; after sim.reset the ring may stay stale until the tick reaches the old one. upgrade: track world_generation.
	if srv.tick() < e.sp.last_tick {
		e.sp.last_tick = 0
		e.sp.seen = 0
		e.sp.rt_n = 0
		e.sp.rt_head = 0
	}
	mut r := ReqBuf{}
	r.begin('script.errors')
	r.param_int('since_tick', int(e.sp.last_tick))
	resp := editor_reply(mut srv, r.end()) or { return }
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	list := res.get('errors') or { return }
	old_tick := e.sp.last_tick
	old_seen := e.sp.seen
	mut idx := 0
	for i in 0 .. list.len() {
		it := list.at(i) or { continue }
		tv := it.get('tick') or { continue }
		tick := u64(tv.f64())
		if tick == old_tick {
			idx++
			if idx <= old_seen {
				continue
			}
			e.sp.seen = idx
		} else if tick > e.sp.last_tick {
			e.sp.last_tick = tick
			e.sp.seen = 1
		} else {
			e.sp.seen++
		}
		kind := if k := it.get('kind') { k.str() } else { '' }
		if kind != 'error' {
			continue
		}
		script := if s := it.get('script') { s.str() } else { '' }
		if script != e.sp_sel() {
			continue
		}
		code := if c := it.get('code') { c.str() } else { '' }
		msg := if m := it.get('message') { m.str() } else { '' }
		line := if l := it.get('line') { int(l.f64()) } else { 0 }
		col := if c := it.get('col') { int(c.f64()) } else { 0 }
		e.sp_rt_push(tick, line, col, code, msg)
	}
}

fn (mut e Editor) sp_rt_push(tick u64, line int, col int, code string, msg string) {
	mut slot := (e.sp.rt_head + e.sp.rt_n) % sp_err_slots
	if e.sp.rt_n == sp_err_slots {
		slot = e.sp.rt_head
		e.sp.rt_head = (e.sp.rt_head + 1) % sp_err_slots
	} else {
		e.sp.rt_n++
	}
	mut n := put_str(mut e.sp.rt[slot].text, 0, 't')
	n = put_uint(mut e.sp.rt[slot].text, n, tick)
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_uint(mut e.sp.rt[slot].text, n, u64(line))
	n = put_str(mut e.sp.rt[slot].text, n, ':')
	n = put_uint(mut e.sp.rt[slot].text, n, u64(col))
	e.sp.rt[slot].a = n
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_str(mut e.sp.rt[slot].text, n, code)
	e.sp.rt[slot].b = n
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_str(mut e.sp.rt[slot].text, n, msg)
	e.sp.rt[slot].len = n
}

// Ring slot of the k-th newest runtime error (the ring belongs only to the selected script); -1 if none.
fn (e &Editor) sp_rt_nth(k int) int {
	if k < 0 || k >= e.sp.rt_n {
		return -1
	}
	return (e.sp.rt_head + e.sp.rt_n - 1 - k) % sp_err_slots
}

// schema.script's error_codes table (code → description): loaded on the first compile error; the response lives in the arena, and strings are copied.
fn (mut e Editor) sp_load_docs(mut srv protocol.Server) {
	e.sp.docs_loaded = true
	mut r := ReqBuf{}
	r.begin('schema.script')
	resp := editor_reply(mut srv, r.end()) or { return }
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	list := res.get('error_codes') or { return }
	for i in 0 .. list.len() {
		it := list.at(i) or { continue }
		code := it.get('code') or { continue }
		desc := it.get('desc') or { continue }
		e.sp.doc_codes << code.str().clone()
		e.sp.doc_descs << desc.str().clone()
	}
}

fn (e &Editor) sp_doc_index(code string) int {
	for i in 0 .. e.sp.doc_codes.len {
		if e.sp.doc_codes[i] == code {
			return i
		}
	}
	return -1
}

// Compile error texts of the selected script: rebuilt when the error set (signature) changes; otherwise no allocation.
fn (mut e Editor) sp_ce_sync(mut srv protocol.Server) {
	if e.sp.sel_len == 0 {
		e.sp.ce_n = 0
		e.sp.ce_more = 0
		e.sp.ce_sig = 0
		return
	}
	sel := e.sp_sel()
	errs := srv.script_compile_errors(sel)
	mut sig := u64(errs.len) * 1000003 + u64(errs.data)
	for i in 0 .. e.sp.sel_len {
		sig = sig * 31 + u64(e.sp.sel[i])
	}
	for i in 0 .. errs.len {
		if i >= sp_err_slots {
			break
		}
		sig = sig * 31 + u64(errs[i].line) * 7 + u64(errs[i].col) + u64(errs[i].message.len) * 13 +
			u64(int(errs[i].code))
	}
	if sig == e.sp.ce_sig {
		return
	}
	e.sp.ce_sig = sig
	e.sp.ce_n = if errs.len < sp_err_slots { errs.len } else { sp_err_slots }
	e.sp.ce_more = errs.len - e.sp.ce_n
	if e.sp.ce_n > 0 && !e.sp.docs_loaded {
		e.sp_load_docs(mut srv)
	}
	for i in 0 .. e.sp.ce_n {
		er := errs[i]
		file := srv.script_compile_error_file(sel, i)
		mut n := put_str(mut e.sp.ce_text[i], 0, label_of(file))
		n = put_str(mut e.sp.ce_text[i], n, ':')
		n = put_uint(mut e.sp.ce_text[i], n, u64(er.line))
		n = put_str(mut e.sp.ce_text[i], n, ':')
		n = put_uint(mut e.sp.ce_text[i], n, u64(er.col))
		e.sp.ce_a[i] = n
		n = put_str(mut e.sp.ce_text[i], n, ' ')
		// name() allocates a new string on each call: it is freed after copying.
		code := er.code.name()
		n = put_str(mut e.sp.ce_text[i], n, code)
		e.sp.ce_doc[i] = e.sp_doc_index(code)
		unsafe { code.free() }
		e.sp.ce_b[i] = n
		n = put_str(mut e.sp.ce_text[i], n, ' ')
		n = put_str(mut e.sp.ce_text[i], n, er.message)
		e.sp.ce_len[i] = n
		// Hint: the full message, plus the code explanation if there is one.
		mut t := put_tip(mut e.sp.ce_tip[i], 0, er.message)
		if e.sp.ce_doc[i] >= 0 {
			t = put_tip(mut e.sp.ce_tip[i], t, ' — ')
			t = put_tip(mut e.sp.ce_tip[i], t, e.sp.doc_descs[e.sp.ce_doc[i]])
		}
		e.sp.tip_len[i] = t
	}
}

// put_str variant for the hint buffer (sp_tip_cap): bytes that do not fit are cut, and the cut is moved back to a UTF-8
// boundary.
fn put_tip(mut out [sp_tip_cap]u8, at int, s string) int {
	mut take := s.len
	if at + take > sp_tip_cap {
		take = sp_tip_cap - at
	}
	for take > 0 && take < s.len && (s[take] & 0xC0) == 0x80 {
		take--
	}
	mut n := at
	for i in 0 .. take {
		out[n] = s[i]
		n++
	}
	return n
}

// Test and diagnostic hooks: rectangles drawn in the last frame (one frame behind).
pub fn (e &Editor) script_row_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.row_r[i]
		}
	}
	return none
}

pub fn (e &Editor) script_reload_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.reload_r[i]
		}
	}
	return none
}

pub fn (e &Editor) script_remove_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.remove_r[i]
		}
	}
	return none
}

// "Load script" button (to the right of the section title).
pub fn (e &Editor) script_load_rect() ?ui.Rect {
	if e.sp.load_r.w <= 0 {
		return none
	}
	return e.sp.load_r
}

pub fn (e &Editor) script_count() int {
	return e.sp.n
}

pub fn (e &Editor) script_name(i int) string {
	return e.sp_name(i)
}

pub fn (e &Editor) script_handlers(i int) int {
	return e.sp.handlers[i]
}

// "ok", "error" or "missing".
pub fn (e &Editor) script_status(i int) string {
	return match e.sp.state[i] {
		sp_bad { 'error' }
		sp_gone { 'missing' }
		else { 'ok' }
	}
}

// Why the watcher reload is waiting (fixed text, no allocation); empty if nothing is pending.
fn sp_refusal_str(r u8) string {
	return match r {
		protocol.refusal_recording { 'Waiting: recording in progress (1008)' }
		protocol.refusal_busy { 'Waiting: edit in progress (1017)' }
		protocol.refusal_budget { 'Budget exceeded (1015); retries on next save' }
		protocol.refusal_unreadable { 'Cannot read file; retries on next save' }
		else { '' }
	}
}

// Why the i-th script's pending watcher reload is waiting; empty if none.
pub fn (e &Editor) script_refusal_text(i int) string {
	if i < 0 || i >= e.sp.n {
		return ''
	}
	return sp_refusal_str(e.sp.refus[i])
}

// i-th compile error line ("file:line:column CODE message"); empty if none.
pub fn (e &Editor) script_error_text(i int) string {
	if i < 0 || i >= e.sp.ce_n {
		return ''
	}
	return unsafe { tos(&e.sp.ce_text[i][0], e.sp.ce_len[i]) }
}

// Error code explanation (hint) of the i-th compile error; empty if none.
pub fn (e &Editor) script_error_hint(i int) string {
	if i < 0 || i >= e.sp.ce_n || e.sp.ce_doc[i] < 0 {
		return ''
	}
	return e.sp.doc_descs[e.sp.ce_doc[i]]
}

// Hint text of the i-th compile error (full message, code explanation); empty if none.
pub fn (e &Editor) script_error_tip(i int) string {
	if i < 0 || i >= e.sp.ce_n {
		return ''
	}
	return unsafe { tos(&e.sp.ce_tip[i][0], e.sp.tip_len[i]) }
}

// The k-th newest runtime error line of the selected script; empty if none.
pub fn (e &Editor) script_runtime_text(k int) string {
	slot := e.sp_rt_nth(k)
	if slot < 0 {
		return ''
	}
	return unsafe { tos(&e.sp.rt[slot].text[0], e.sp.rt[slot].len) }
}

// Number of visible runtime error lines of the selected script (at most 8).
pub fn (e &Editor) script_runtime_count() int {
	mut n := 0
	for e.sp_rt_nth(n) >= 0 {
		n++
	}
	return n
}

pub fn (e &Editor) script_selected() string {
	return e.sp_sel()
}

// Notice of the button result: on success "<done><name>", on a compile error the first error. The response lives in the arena; the text is copied to the buffer.
fn (mut e Editor) sp_report(resp string, name string, done string) {
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	ok := if o := res.get('ok') { o.as_bool() } else { true }
	mut n := 0
	if ok {
		n = put_str(mut e.note, 0, done)
		n = put_str(mut e.note, n, name)
	} else {
		n = put_str(mut e.note, 0, 'compile error: ')
		n = put_str(mut e.note, n, name)
		if errs := res.get('errors') {
			if first := errs.at(0) {
				n = put_str(mut e.note, n, ' ')
				n = put_uint(mut e.note, n, u64(if l := first.get('line') { int(l.f64()) } else { 0 }))
				n = put_str(mut e.note, n, ':')
				n = put_uint(mut e.note, n, u64(if c := first.get('col') { int(c.f64()) } else { 0 }))
				n = put_str(mut e.note, n, ' ')
				n = put_str(mut e.note, n, if m := first.get('message') { m.str() } else { '' })
			}
		}
	}
	e.note_len = n
}

fn (mut e Editor) sp_named(mut srv protocol.Server, method string, name string, what string, done string) {
	mut r := ReqBuf{}
	r.begin(method)
	r.param_str('name', name)
	resp := editor_request(mut e, mut srv, r.end(), what) or { return }
	e.sp_report(resp, name, done)
	e.sp_layout_sync(mut srv)
}

// Path equality: case and \ / differences are ignored (Windows); no allocation.
fn same_path(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		mut x := if a[i] == `\\` { u8(`/`) } else { a[i] }
		mut y := if b[i] == `\\` { u8(`/`) } else { b[i] }
		if x >= `A` && x <= `Z` {
			x += 32
		}
		if y >= `A` && y <= `Z` {
			y += 32
		}
		if x != y {
			return false
		}
	}
	return true
}

// Enter in the path field (mode .script_load): the script name is the file name without its extension.
fn (mut e Editor) script_load_commit(mut srv protocol.Server, path string) {
	base := label_of(path)
	mut stem := base
	for i := base.len - 1; i > 0; i-- {
		if base[i] == `.` {
			stem = unsafe { tos(base.str, i) }
			break
		}
	}
	// A script of the same name loaded from a different file is not silently replaced (script.load treats the same name as
	// a reload and may migrate the layout).
	for i in 0 .. srv.script_count() {
		info := srv.script_info_at(i)
		if info.name == stem && info.path != '' && !same_path(info.path, path) {
			e.flash_error('a script with this name is already loaded: ', info.path)
			return
		}
	}
	mut r := ReqBuf{}
	r.begin('script.load')
	r.param_str('name', stem)
	r.param_str('path', path)
	resp := editor_request(mut e, mut srv, r.end(), 'load script') or { return }
	e.file_field = .idle
	e.sp_report(resp, stem, 'script loaded: ')
	e.sp_layout_sync(mut srv)
}

// Horizontal splitter: dragging up enlarges the panel.
fn (mut e Editor) sp_splitter(mut c ui.Context) {
	id := c.id('split_s')
	it := c.interact(id, false)
	if it.dragging {
		e.sp.h -= it.drag_dy
	}
	if e.sp.h < sp_h_min {
		e.sp.h = sp_h_min
	}
	if e.sp.h > sp_h_max {
		e.sp.h = sp_h_max
	}
	t := c.hover_t(id, it.hovered || it.dragging)
	c.open('split_s', ui.Box{
		dir:        .column
		width:      ui.grow()
		height:     ui.fixed(ui.splitter_w)
		align_main: .center
	})
	c.open('split_s_line', ui.Box{
		width:  ui.grow()
		height: ui.fixed(1)
		bg:     ui.mix(ui.border, ui.accent, t)
	})
	c.close()
	c.close()
}

// Square icon button at the end of the row (row_h); true if clicked, and the drawn rectangle.
fn (mut e Editor) sp_icon_btn(mut c ui.Context, label string, icon ui.Icon, tip string) (bool, ui.Rect) {
	id := c.id(label)
	it := c.interact(id, true)
	t := c.hover_t(id, it.hovered)
	c.open(label, ui.Box{
		width:       ui.fixed(ui.row_h)
		height:      ui.fixed(ui.row_h)
		align_main:  .center
		align_cross: .center
		bg:          ui.mix(ui.surface_hover.with_alpha(0), ui.surface_hover, t)
		radius:      ui.radius_control
	})
	c.icon(icon, ui.text_secondary)
	c.close()
	c.tooltip(tip)
	return it.clicked, c.prev_rect(id) or { ui.Rect{} }
}

fn (mut e Editor) sp_row(mut c ui.Context, mut srv protocol.Server, i int) {
	name := e.sp_name(i)
	c.push_id(i)
	rid := c.id('srow')
	it := c.interact(rid, true)
	t := c.hover_t(rid, it.hovered)
	state := e.sp.state[i]
	waiting := state != sp_gone && e.sp.refus[i] != protocol.refusal_none
	cnt := if state == sp_gone {
		'file missing'
	} else if waiting {
		'pending'
	} else {
		unsafe { tos(&e.sp.counts[i][0], e.sp.count_n[i]) }
	}
	// Remaining width for the name: the previous frame's row minus padding, dot, count, two buttons, and gaps.
	row_w := (c.prev_rect(rid) or { ui.Rect{ w: f32(1e9) } }).w
	name_room := row_w - ui.space_3 - ui.space_1 - sp_dot - c.atlas().measure(cnt, .caption) - 2 * ui.row_h - 5 * ui.space_1
	c.open('srow', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.row_h)
		padding:     ui.Pad{
			l: ui.space_3
			r: ui.space_1
		}
		gap:         ui.space_1
		align_cross: .center
		bg:          if name == e.sp_sel() {
			ui.selection_bg
		} else {
			ui.mix(ui.surface_hover.with_alpha(0), ui.surface_hover, t)
		}
	})
	c.open('dot', ui.Box{
		width:  ui.fixed(sp_dot)
		height: ui.fixed(sp_dot)
		radius: sp_dot / 2
		bg:     match state {
			sp_bad { ui.danger }
			sp_gone { ui.warning }
			else { ui.success }
		}
	})
	c.close()
	c.text_trunc(name, .body, ui.text_primary, name_room)
	c.spacer()
	c.open('count', ui.Box{
		width:  ui.fit()
		height: ui.fit()
	})
	c.text(cnt, .caption, if state == sp_gone || waiting { ui.warning } else { ui.text_muted })
	c.close()
	c.tooltip(if state == sp_gone {
		'file not found; script stays loaded'
	} else if waiting {
		sp_refusal_str(e.sp.refus[i])
	} else {
		'handler count'
	})
	reload, rr := e.sp_icon_btn(mut c, 'reload', .refresh, 'Reload')
	remove, dr := e.sp_icon_btn(mut c, 'remove', .trash, 'Unload (cannot be undone)')
	c.close()
	e.sp.row_r[i] = c.prev_rect(rid) or { ui.Rect{} }
	e.sp.reload_r[i] = rr
	e.sp.remove_r[i] = dr
	c.pop_id()
	if reload {
		e.sp_named(mut srv, 'script.reload', name, 'reload', 'script reloaded: ')
	} else if remove {
		e.sp_named(mut srv, 'script.unload', name, 'unload', 'script unloaded: ')
	} else if it.clicked {
		e.sp.sel_len = put_str(mut e.sp.sel, 0, name)
	}
}

// The Scripts section at the bottom of the left column (below the hierarchy).
fn (mut e Editor) script_panel(mut c ui.Context, mut srv protocol.Server) {
	if e.sp.open {
		e.sp_splitter(mut c)
	}
	c.open('scripts', ui.Box{
		dir:    .column
		width:  ui.grow()
		height: ui.fixed(if e.sp.open { e.sp.h } else { ui.row_h })
		clip:   true
	})
	c.open('script_head', ui.Box{
		width:   ui.grow()
		height:  ui.fit()
		padding: ui.Pad{
			l: ui.space_2
			r: ui.space_1
		}
	})
	c.push_id(1)
	tid := c.id('trail')
	c.pop_id()
	res := c.section_ex('script_sec', 'Scripts', ui.SectionOpts{
		trailing_icon: ui.Icon.plus
		trailing_tip:  'Load script'
	})
	e.sp.load_r = c.prev_rect(tid) or { ui.Rect{} }
	c.close()
	e.sp.open = res.open
	if res.trailing_clicked {
		e.show_field(.script_load)
	}
	if !res.open {
		c.close()
		return
	}
	// Remaining width for error rows (previous frame): the error box minus side padding.
	room := (c.prev_rect(c.id('script_rows')) or { ui.Rect{ w: f32(1e9) } }).w - 2 * ui.space_3
	// Script rows live in their own box: if they do not fit, they scroll. The error area keeps at least a header, one row, a footer, and the inner padding (sp_lines' pad_v).
	lh := c.atlas().line_height(.caption)
	has_errs := e.sp.ce_n > 0 || e.script_runtime_count() > 0 || e.sp_sel_refusal() != protocol.refusal_none
	rows_cap := e.sp.h - ui.row_h - (if has_errs { 3 * lh + 2 * ui.space_1 + ui.space_2 + 1 } else { f32(0) })
	rows_h := f32(e.sp.n) * ui.row_h
	rows_over := rows_h > rows_cap
	c.open('script_rows', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   if rows_over { ui.fixed(rows_cap) } else { ui.fit() }
		scroll_y: true
	})
	if e.sp.n == 0 {
		c.open('script_none', ui.Box{
			width:   ui.grow()
			height:  ui.fit()
			padding: ui.pad_xy(ui.space_3, ui.space_1)
		})
		c.text('No scripts', .caption, ui.text_muted)
		c.close()
	}
	for i in 0 .. e.sp.n {
		e.sp_row(mut c, mut srv, i)
	}
	c.close()
	e.sp_lines(mut c, room, if rows_over { rows_cap } else { rows_h })
	c.close()
}

fn (e &Editor) sp_sel_index() int {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == e.sp_sel() {
			return i
		}
	}
	return -1
}

fn (e &Editor) sp_sel_refusal() u8 {
	i := e.sp_sel_index()
	return if i >= 0 { e.sp.refus[i] } else { protocol.refusal_none }
}

// Rejected reload: there are compile errors, but the script is still running on its handlers (the previous version).
fn (e &Editor) sp_rejected() bool {
	i := e.sp_sel_index()
	return i >= 0 && e.sp.ce_n > 0 && e.sp.handlers[i] > 0
}

// Error line: position (secondary color), code (accent color), message (secondary, shortened). seg: end of position a, end of code b.
fn (mut e Editor) sp_err_row(mut c ui.Context, text string, a int, b int, accent ui.Color, room f32) {
	c.open('erow', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fit()
		gap:         ui.space_1
		align_cross: .center
	})
	// If a very long file name or code filled the buffer, the sections are invalid: the line is shown as one piece.
	if a < 0 || b <= a || b >= text.len {
		c.text_trunc(text, .caption, ui.text_secondary, room)
		c.close()
		return
	}
	// A view, not a slice: text[..a] would allocate a new string on every frame.
	loc := unsafe { tos(text.str, a) }
	code := unsafe { tos(text.str + a + 1, b - a - 1) }
	msg := unsafe { tos(text.str + b + 1, text.len - b - 1) }
	c.text(loc, .caption, ui.text_secondary)
	c.text(code, .caption, accent)
	left := room - c.atlas().measure(loc, .caption) - c.atlas().measure(code, .caption) - 2 * ui.space_1
	c.text_trunc(msg, .caption, ui.text_secondary, if left > 24 { left } else { 24 })
	c.close()
}

// The error area of the selected script: "Compile errors" (hint: the full message, plus the code explanation), a note for a rejected reload,
// "Runtime errors" (newest on top). Lines that do not fit are scrolled; "+N more lines" is written at the bottom.
fn (mut e Editor) sp_lines(mut c ui.Context, room f32, rows_used f32) {
	rt_n := e.script_runtime_count()
	wait := e.sp_sel_refusal()
	if e.sp.ce_n == 0 && rt_n == 0 && wait == protocol.refusal_none {
		return
	}
	rejected := e.sp_rejected()
	mut total := 0
	if wait != protocol.refusal_none {
		total++
	}
	if e.sp.ce_n > 0 {
		total += 1 + e.sp.ce_n
		if e.sp.ce_more > 0 {
			total++
		}
		if rejected {
			total++
		}
	}
	if rt_n > 0 {
		total += 1 + rt_n
	}
	// How many rows fit: panel height minus the header and script rows (computed independently of the frame, so it does not jitter). If they do not fit, the box
	// is fixed to a whole number of rows (no half row is cut), and "+N more lines" is added below it.
	lh := c.atlas().line_height(.caption)
	pad_v := ui.space_1 + ui.space_2
	avail := e.sp.h - ui.row_h - rows_used
	over := f32(total) * lh + pad_v > avail
	mut vis := total
	if over {
		vis = int((avail - lh - ui.space_1 - pad_v) / lh)
		if vis < 1 {
			vis = 1
		}
	}
	hidden := total - vis
	if e.sp.errs_top {
		c.scroll_to('script_errs', 0)
		e.sp.errs_top = false
	}
	c.open('script_errs', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   if over { ui.fixed(f32(vis) * lh + ui.space_1) } else { ui.fit() }
		padding:  ui.Pad{
			l: ui.space_3
			t: ui.space_1
			r: ui.space_3
			b: if over { f32(0) } else { ui.space_2 }
		}
		clip:     true
		scroll_y: true
	})
	if wait != protocol.refusal_none {
		c.text_trunc(sp_refusal_str(wait), .caption, ui.warning, room)
	}
	if e.sp.ce_n > 0 {
		c.text('Compile errors', .caption, ui.text_muted)
		for i in 0 .. e.sp.ce_n {
			c.push_id(i)
			text := e.script_error_text(i)
			e.sp_err_row(mut c, text, e.sp.ce_a[i], e.sp.ce_b[i], ui.danger, room)
			tip := e.script_error_tip(i)
			if tip.len > 0 {
				c.tooltip(tip)
			}
			c.pop_id()
		}
		if e.sp.ce_more > 0 {
			c.text('+ more errors', .caption, ui.text_muted)
		}
		if rejected {
			c.text_trunc('Rejected; the previous version is running', .caption, ui.text_muted, room)
		}
	}
	if rt_n > 0 {
		c.text('Runtime errors', .caption, ui.text_muted)
		for k in 0 .. rt_n {
			c.push_id(100 + k)
			slot := e.sp_rt_nth(k)
			text := unsafe { tos(&e.sp.rt[slot].text[0], e.sp.rt[slot].len) }
			e.sp_err_row(mut c, text, e.sp.rt[slot].a, e.sp.rt[slot].b, ui.warning, room)
			c.pop_id()
		}
	}
	c.close()
	if over {
		c.open('script_more', ui.Box{
			width:   ui.grow()
			height:  ui.fit()
			padding: ui.Pad{
				l: ui.space_3
				b: ui.space_1
			}
		})
		// The footer follows the scroll position: only rows below the currently visible range are counted.
		mut below := hidden - int(c.scroll_offset('script_errs') / lh + 0.5)
		if below < 0 {
			below = 0
		}
		e.sp.more_n = 0
		if below > 0 {
			mut n := put_uint(mut e.sp.more, 0, u64(below))
			n = put_str(mut e.sp.more, n, ' more lines (scroll)')
			e.sp.more_n = n
		}
		c.text(unsafe { tos(&e.sp.more[0], e.sp.more_n) }, .caption, ui.text_muted)
		c.close()
	}
}
