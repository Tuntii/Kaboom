module editor

import protocol
import ui

// G3 parity (M6c Task 6): every command in the protocol has an equivalent in the editor. The table states the equivalent;
// the "Protocol → ..." rows are items of the Protocol menu in the toolbar (the menu order is the table order).
// The component.define equivalent is a @component script (Scripts panel); a separate form is in the backlog.
pub struct G3Entry {
pub:
	method string
	ui     string
}

const proto_prefix = 'Protocol → '
const pm_max_items = 8
const ref_w = f32(720)
const ref_rows = 12 // visible row count: the scroll area fits whole rows
const ref_tip_cap = 120
const ref_name_w = f32(140)
const ref_ui_w = f32(200)
const ref_params_min = f32(120) // the Parameters column is hidden if it would be narrower than this
const ref_col_min = f32(60)

pub const g3_table = [
	G3Entry{'entity.spawn', 'Hierarchy → Add'},
	G3Entry{'entity.clone', 'Hierarchy → Duplicate (Ctrl+D)'},
	G3Entry{'entity.despawn', 'Hierarchy → Delete (Delete)'},
	G3Entry{'component.add', 'Inspector → Add component'},
	G3Entry{'component.remove', 'Inspector → component header, trash icon'},
	G3Entry{'component.set', 'Inspector → fields; scene gizmo'},
	G3Entry{'component.define', 'Scripts panel → load a @component script'},
	G3Entry{'entity.get', 'Inspector'},
	G3Entry{'query.entities', 'Hierarchy'},
	G3Entry{'schema.components', 'Inspector → component schema'},
	G3Entry{'schema.script', 'Scripts panel → error descriptions'},
	G3Entry{'sim.step', 'Toolbar → Step (F10)'},
	G3Entry{'sim.pause', 'Toolbar → Pause (F5)'},
	G3Entry{'sim.resume', 'Toolbar → Play (F5)'},
	G3Entry{'history.undo', 'Toolbar → Undo (Ctrl+Z)'},
	G3Entry{'history.redo', 'Toolbar → Redo (Ctrl+Y)'},
	G3Entry{'scene.save', 'Toolbar → Save (Ctrl+S)'},
	G3Entry{'scene.load', 'Toolbar → Open'},
	G3Entry{'script.load', 'Scripts panel → load'},
	G3Entry{'script.reload', 'Scripts panel → reload'},
	G3Entry{'script.unload', 'Scripts panel → unload'},
	G3Entry{'script.list', 'Scripts panel → list'},
	G3Entry{'script.errors', 'Scripts panel → runtime errors'},
	G3Entry{'sim.state_hash', 'Protocol → State hash'},
	G3Entry{'sim.physics_stats', 'Protocol → Physics stats'},
	G3Entry{'capture.screenshot', 'Protocol → Screenshot…'},
	G3Entry{'record.start', 'Protocol → Start recording'},
	G3Entry{'record.stop', 'Protocol → Stop recording…'},
	G3Entry{'replay.run', 'Protocol → Play recording…'},
	G3Entry{'sim.reset', 'Protocol → Reset world'},
	G3Entry{'schema.commands', 'Protocol → Command reference'},
]

// State of the Protocol menu and the command reference. The reference data is loaded on first open (no frame allocation while idle).
struct ProtoMenu {
mut:
	btn_r       ui.Rect
	item_r      [pm_max_items]ui.Rect
	ref_open    bool
	ref_loaded  bool
	ref_names   []string
	ref_params  []string
	ref_ui      []string
	ref_r       ui.Rect
	ref_close_r ui.Rect
	ref_pshown  bool // was the Parameters column shown in the last frame
}

// Visible name of a menu item: the part of the table row after "Protocol → " (no new string is built).
fn pm_label(s string) string {
	return unsafe { tos(s.str + proto_prefix.len, s.len - proto_prefix.len) }
}

pub fn (e &Editor) protocol_menu_rect() ?ui.Rect {
	if e.pm.btn_r.w <= 0 {
		return none
	}
	return e.pm.btn_r
}

// Rectangle of the k-th menu item (while the menu is open, and after layout).
pub fn (e &Editor) protocol_item_rect(k int) ?ui.Rect {
	if k < 0 || k >= pm_max_items || e.pm.item_r[k].w <= 0 {
		return none
	}
	return e.pm.item_r[k]
}

pub fn (e &Editor) reference_open() bool {
	return e.pm.ref_open
}

pub fn (e &Editor) reference_count() int {
	return e.pm.ref_names.len
}

pub fn (e &Editor) reference_method(i int) string {
	return e.pm.ref_names[i]
}

// Was the Parameters column shown in the last frame (hidden in a narrow window).
pub fn (e &Editor) reference_params_shown() bool {
	return e.pm.ref_open && e.pm.ref_pshown
}

pub fn (e &Editor) reference_rect() ?ui.Rect {
	if !e.pm.ref_open || e.pm.ref_r.w <= 0 {
		return none
	}
	return e.pm.ref_r
}

pub fn (e &Editor) reference_close_rect() ?ui.Rect {
	if !e.pm.ref_open || e.pm.ref_close_r.w <= 0 {
		return none
	}
	return e.pm.ref_close_r
}

// Toolbar Protocol menu; items in g3_table order.
fn (mut e Editor) protocol_menu(mut c ui.Context, mut srv protocol.Server) {
	open := c.menu_button('protocol_menu', 'Protocol')
	e.pm.btn_r = c.prev_rect(c.id('protocol_menu')) or { ui.Rect{} }
	if !open {
		return
	}
	mut k := 0
	mut pick := -1
	for i in 0 .. g3_table.len {
		if !g3_table[i].ui.starts_with(proto_prefix) {
			continue
		}
		label := pm_label(g3_table[i].ui)
		if c.menu_item(label) {
			pick = i
		}
		if k < pm_max_items {
			c.push_id(2)
			e.pm.item_r[k] = c.prev_rect(c.id(label)) or { ui.Rect{} }
			c.pop_id()
		}
		k++
	}
	c.menu_end()
	if pick >= 0 {
		e.pm_run(mut srv, g3_table[pick].method)
	}
}

fn (mut e Editor) pm_run(mut srv protocol.Server, method string) {
	match method {
		'sim.state_hash' { e.pm_hash(mut srv) }
		'sim.physics_stats' { e.pm_stats(mut srv) }
		'capture.screenshot' { e.show_field(.screenshot) }
		'record.start' { e.pm_record_start(mut srv) }
		'record.stop' { e.show_field(.record) }
		'replay.run' { e.show_field(.replay) }
		'sim.reset' { e.pm_ask_reset() }
		'schema.commands' { e.pm_open_reference(mut srv) }
		else {}
	}
}

// Reset asks for confirmation like an unsaved scene: the same strip, different text.
fn (mut e Editor) pm_ask_reset() {
	e.file_field = .idle
	e.confirm = .reset
}

// Number in the result object (0 if there is none).
fn pm_num(res protocol.Val, key string) u64 {
	if v := res.get(key) {
		return u64(v.f64())
	}
	return 0
}

fn pm_text(res protocol.Val, key string) string {
	if v := res.get(key) {
		return v.str()
	}
	return ''
}

fn (mut e Editor) pm_plain(mut srv protocol.Server, method string, what string) ?protocol.Val {
	mut r := ReqBuf{}
	r.begin(method)
	resp := editor_request(mut e, mut srv, r.end(), what)?
	v := protocol.parse(resp) or { return none }
	return v.get('result')
}

fn (mut e Editor) pm_hash(mut srv protocol.Server) {
	res := e.pm_plain(mut srv, 'sim.state_hash', 'state hash') or { return }
	mut n := put_str(mut e.note, 0, 'state hash ')
	n = put_str(mut e.note, n, pm_text(res, 'hash'))
	n = put_str(mut e.note, n, ' · tick ')
	n = put_uint(mut e.note, n, pm_num(res, 'tick'))
	e.note_len = n
}

fn (mut e Editor) pm_stats(mut srv protocol.Server) {
	res := e.pm_plain(mut srv, 'sim.physics_stats', 'physics stats') or { return }
	mut n := put_str(mut e.note, 0, 'physics: contacts ')
	n = put_uint(mut e.note, n, pm_num(res, 'contacts'))
	n = put_str(mut e.note, n, ' · dynamic ')
	n = put_uint(mut e.note, n, pm_num(res, 'dynamic'))
	n = put_str(mut e.note, n, ' · static circles ')
	n = put_uint(mut e.note, n, pm_num(res, 'static_circles'))
	n = put_str(mut e.note, n, ' · walls ')
	n = put_uint(mut e.note, n, pm_num(res, 'walls'))
	n = put_str(mut e.note, n, ' · dropped contacts ')
	n = put_uint(mut e.note, n, pm_num(res, 'dropped_contacts'))
	e.note_len = n
}

fn (mut e Editor) pm_record_start(mut srv protocol.Server) {
	_ = e.pm_plain(mut srv, 'record.start', 'start recording') or { return }
	e.set_note('recording started; use Stop recording… to save it')
}

fn (mut e Editor) pm_reset(mut srv protocol.Server) {
	e.confirm = .idle
	_ = e.pm_plain(mut srv, 'sim.reset', 'reset') or { return }
	// The history is cleared too, so the scene on disk is the only copy: the path is cleared so the
	// next Save asks for one and the empty world does not overwrite that file.
	e.path.set('')
	e.sync_shown()
	e.set_note('world reset')
}

// Enter in the path field (mode .screenshot, .record, .replay): the matching request is sent with
// that path, and the result appears in the notice.
fn (mut e Editor) pm_commit(mut srv protocol.Server, path string) {
	method := match e.file_field {
		.screenshot { 'capture.screenshot' }
		.record { 'record.stop' }
		else { 'replay.run' }
	}
	mut r := ReqBuf{}
	r.begin(method)
	r.param_str('path', path)
	resp := editor_request(mut e, mut srv, r.end(), match e.file_field {
		.screenshot { 'screenshot' }
		.record { 'stop recording' }
		else { 'play recording' }
	}) or { return }
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	e.file_field = .idle
	mut n := 0
	match method {
		'capture.screenshot' {
			n = put_str(mut e.note, 0, 'screenshot saved: ')
			n = put_uint(mut e.note, n, pm_num(res, 'width'))
			n = put_str(mut e.note, n, '×')
			n = put_uint(mut e.note, n, pm_num(res, 'height'))
		}
		'record.stop' {
			n = put_str(mut e.note, 0, 'recording saved · hash ')
			n = put_str(mut e.note, n, pm_text(res, 'hash'))
			n = put_str(mut e.note, n, ' · ')
			n = put_uint(mut e.note, n, pm_num(res, 'commands'))
			n = put_str(mut e.note, n, ' commands')
		}
		else {
			n = put_str(mut e.note, 0, 'recording played · hash ')
			n = put_str(mut e.note, n, pm_text(res, 'hash'))
			n = put_str(mut e.note, n, ' · tick ')
			n = put_uint(mut e.note, n, pm_num(res, 'end_tick'))
		}
	}
	e.note_len = n
}

// Opens the command reference; the data (schema.commands) is loaded on first open.
fn (mut e Editor) pm_open_reference(mut srv protocol.Server) {
	if !e.pm.ref_loaded {
		res := e.pm_plain(mut srv, 'schema.commands', 'command reference') or { return }
		list := res.get('commands') or { return }
		e.pm.ref_names = []string{cap: list.len()}
		e.pm.ref_params = []string{cap: list.len()}
		e.pm.ref_ui = []string{cap: list.len()}
		for i in 0 .. list.len() {
			it := list.at(i) or { continue }
			name := pm_text(it, 'method')
			params := pm_text(it, 'params')
			e.pm.ref_names << name.clone()
			e.pm.ref_params << params.clone()
			mut counterpart := ''
			for g in g3_table {
				if g.method == name {
					counterpart = g.ui
				}
			}
			e.pm.ref_ui << counterpart
		}
		e.pm.ref_loaded = true
	}
	e.pm.ref_open = true
}

// Command reference overlay: a scrollable table in the middle (command, parameters, editor equivalent). Esc or the close button closes it.
fn (mut e Editor) reference_overlay(mut c ui.Context) {
	if !e.pm.ref_open {
		e.pm.ref_r = ui.Rect{}
		e.pm.ref_close_r = ui.Rect{}
		return
	}
	if key_hit(c.input(), .escape) {
		e.pm.ref_open = false
		return
	}
	// Centered on the scene rectangle, and its width is bounded by it: it does not overflow onto the side panels.
	body := c.prev_rect(c.id('scene')) or { ui.Rect{
		w: 720
	} }
	mut w := if ref_w > body.w - 2 * ui.space_4 { body.w - 2 * ui.space_4 } else { ref_w }
	if w < 1 {
		w = body.w
	}
	// Columns: command, (Parameters), editor equivalent. If Parameters would be narrower than 120 px, it is hidden; the remaining two columns
	// shrink enough to fit the panel (the panel never exceeds the scene rectangle).
	inner := w - 2 * ui.space_3 - 2 * ui.space_1
	mut name_w := ref_name_w
	mut ui_w := ref_ui_w
	mut params_w := w - 2 * ui.space_3 - name_w - ui_w - 2 * ui.space_2 - ui.space_4
	show_params := params_w >= ref_params_min
	e.pm.ref_pshown = show_params
	if !show_params {
		ui_w = inner - name_w - ui.space_2 - ui.space_4
		if ui_w > ref_ui_w {
			ui_w = ref_ui_w
		}
		if ui_w < 80 {
			ui_w = 80
			name_w = inner - ui_w - ui.space_2 - ui.space_4
			if name_w < ref_col_min {
				name_w = ref_col_min
			}
		}
		params_w = 0
	}
	c.overlay('cmd_ref', body.x + (body.w - w) / 2, body.y + ui.space_4, ui.Box{
		dir:      .column
		width:    ui.fixed(w)
		height:   ui.fit()
		padding:  ui.pad_all(ui.space_3)
		gap:      ui.space_2
		bg:       ui.surface_1
		border:   ui.border_strong
		border_w: 1
		radius:   ui.radius_menu
	})
	c.open('ref_head', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fit()
		gap:         ui.space_2
		align_cross: .center
	})
	c.text('Command reference', .title, ui.text_primary)
	c.spacer()
	if c.icon_button('Close reference', .close, false) {
		e.pm.ref_open = false
	}
	e.pm.ref_close_r = c.prev_rect(c.id('Close reference')) or { ui.Rect{} }
	c.close()
	c.open('ref_cols', ui.Box{
		dir:     .row
		width:   ui.grow()
		height:  ui.fit()
		gap:     ui.space_2
		padding: ui.pad_xy(ui.space_1, 0)
	})
	for h in 0 .. 3 {
		if h == 1 && !show_params {
			continue
		}
		c.push_id(h)
		c.open('ref_hcell', ui.Box{
			width:  ui.fixed(if h == 0 {
				name_w
			} else if h == 1 {
				params_w
			} else {
				ui_w
			})
			height: ui.fit()
		})
		c.text(if h == 0 {
			'Command'
		} else if h == 1 {
			'Parameters'
		} else {
			'Editor equivalent'
		}, .caption, ui.text_muted)
		c.close()
		c.pop_id()
	}
	c.close()
	c.separator()
	shown := if e.pm.ref_names.len < ref_rows { e.pm.ref_names.len } else { ref_rows }
	c.open('ref_rows', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   ui.fixed(f32(shown) * ui.row_h)
		scroll_y: true
	})
	for i in 0 .. e.pm.ref_names.len {
		c.push_id(i)
		c.open('ref_row', ui.Box{
			dir:         .row
			width:       ui.grow()
			height:      ui.fixed(ui.row_h)
			gap:         ui.space_2
			padding:     ui.pad_xy(ui.space_1, 0)
			align_cross: .center
		})
		c.open('ref_name', ui.Box{
			width:  ui.fixed(name_w)
			height: ui.fit()
		})
		c.text_trunc(e.pm.ref_names[i], .body_strong, ui.text_primary, name_w)
		c.close()
		if show_params {
			c.open('ref_params', ui.Box{
				width:  ui.fixed(params_w)
				height: ui.fit()
			})
			c.text_trunc(e.pm.ref_params[i], .caption, ui.text_muted, params_w)
			c.close()
		}
		// While Parameters is hidden, the hint is on the command name.
		c.tooltip(pm_tip(e.pm.ref_params[i]))
		c.open('ref_ui', ui.Box{
			width:  ui.fixed(ui_w)
			height: ui.fit()
		})
		c.text_trunc(e.pm.ref_ui[i], .caption, ui.text_secondary, ui_w)
		c.close()
		c.close()
		c.pop_id()
	}
	c.close()
	c.text('Scroll with the wheel; the full text is in the schema.commands response', .caption, ui.text_muted)
	e.pm.ref_r = c.prev_rect(c.id('cmd_ref')) or { ui.Rect{} }
	c.close()
}

// Hint text: the first ref_tip_cap bytes (cut at a code point boundary); no allocation.
fn pm_tip(s string) string {
	mut n := if s.len > ref_tip_cap { ref_tip_cap } else { s.len }
	for n > 0 && n < s.len && (s[n] & 0xC0) == 0x80 {
		n--
	}
	return unsafe { tos(s.str, n) }
}
