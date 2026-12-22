module editor

import ecs
import os
import ui
import protocol

// vcore editor skeleton (M4c Task 5): toolbar, panels, status bar, play/pause/step.
// Writing to the world happens only through handle_from(..., .editor); reading the world with srv.world() is free.

const panel_left_w = f32(240)
const panel_right_w = f32(300)
const cam_view_h = f32(40)
// Frame time EMA: the weight of the new frame; 0.1 ≈ the average of the last ~10 frames.
const fps_alpha = f32(0.1)
const status_cap = 160
const shown_cap = 256 // same size as the path field (ui.TextBuf)

// Result of a frame: cmd_main draws the scene quads with this camera and in this rectangle.
pub struct EditorFrame {
pub:
	scene      ui.Rect
	cam_cx     f32
	cam_cy     f32
	cam_view_h f32
	cursor     ui.CursorHint
}

pub struct Editor {
mut:
	left_w     f32
	right_w    f32
	cam        EditorCamera
	sv         SceneState
	hier       Hierarchy
	ins        Inspector
	sp         ScriptPanel
	pm         ProtoMenu
	path       ui.TextBuf
	started    bool
	timed      bool
	last_ms    f64
	fps        f32
	status     [status_cap]u8
	status_len int
	err        [status_cap]u8
	err_len    int
	note       [status_cap]u8 // status bar notice (e.g. Esc on overflow); cleared on the next drag
	note_len   int
	file_field FileField  // path field: closed, save, or open
	field      ui.TextBuf // text of the path field
	target     ui.TextBuf // path to load after the strip confirmation
	confirm    Confirm    // unsaved-changes strip (idle: hidden)
	focus_next bool       // path field just opened: focus is given in this frame
	saved_count u64       // change counter at the last save or load (change_count)
	close_asked bool      // window close request (request_close), handled in this frame
	closing     bool      // close confirmed: cmd_main ends the loop
	now_ms     f64        // input time of the last frame (error notice duration)
	flash      [status_cap]u8
	flash_len  int
	flash_until f64
	fit_pending bool // after a load: all sprites are framed as soon as the scene rectangle is known
	loads_seen  u64       // last seen successful scene.load count (the editor's own loads update it too, so a difference means an agent load)
	gen_seen    u64       // last seen world creation count (protocol.Server.world_generation); when it changes, id-keyed state is dropped
	shown       [shown_cap]u8 // path copy for the name and hint: refreshed only when the path changes (so text measurements stay consistent within a frame)
	shown_len   int
}

// New editor: panel widths 240/300, camera at 0,0 with view height 40, no selection.
// shortcut: if the path does not fit the 256-byte TextBuf, it is cut at a code point boundary; loading the cut path shows a file-not-found error. upgrade: when Task 9 keeps the path separate.
pub fn Editor.new(scene_path string) Editor {
	mut e := Editor{
		left_w:  panel_left_w
		right_w: panel_right_w
		cam:     EditorCamera{
			view_h: cam_view_h
		}
	}
	e.path.set(scene_path)
	return e
}

// Scene load error text; empty if there is no error. Allocation-free view.
pub fn (e &Editor) load_error() string {
	return unsafe { tos(&e.err[0], e.err_len) }
}

// Startup load (on the first frame only). If nothing exists at the path yet, start with an empty scene: the path is
// kept and no error is shown.
// If the file exists and cannot be loaded, the error is shown and the path is cleared (so the user's file is not overwritten).
fn (mut e Editor) load_scene(mut srv protocol.Server) {
	if !os.exists(e.path.str()) {
		e.saved_count = srv.change_count()
		return
	}
	mut r := ReqBuf{}
	r.begin('scene.load')
	r.param_str('path', e.path.str())
	line := r.end()
	if line == '' {
		e.set_load_error('path is too long')
		return
	}
	resp := editor_reply(mut srv, line) or {
		e.set_load_error('no response')
		return
	}
	if !protocol.response_ok(resp) {
		e.set_load_error(protocol.response_error_message(resp))
		return
	}
	e.saved_count = srv.change_count()
	e.loads_seen = srv.load_count()
	e.fit_pending = true
}

// Error line (red status text): a resolution (fields) error.
fn (mut e Editor) set_error(msg string) {
	e.err_len = put_str(mut e.err, 0, msg)
}

// Resolution: Transform/Sprite fields. If there is an error, the editor cannot edit; the error stays in the status bar.
fn (mut e Editor) init_fields(reg &ecs.Registry) {
	f := resolve_scene_fields(reg) or {
		e.set_error('could not resolve scene fields: ${err.msg()}')
		return
	}
	e.sv.fields = f
	e.sv.fields_ok = true
}

// The world was rebuilt (scene.load or sim.reset): id-keyed state is dropped. The undo group is not closed:
// the new world's history is empty and the old group no longer exists (the server resets the editor depth).
fn (mut e Editor) world_replaced(mut c ui.Context) {
	e.sv.sel = none
	e.sv.mode = .idle
	e.ins.grouping = false
	e.hier.shown = false
	e.file_field = .idle
	e.confirm = .idle
	e.focus_next = false
	c.abandon_edit()
}

// Agent's scene.load: the path is adopted, the scene is treated as clean, and a notice is shown.
fn (mut e Editor) adopt_agent_load(srv &protocol.Server) {
	e.path.set(srv.last_load_path())
	e.saved_count = srv.change_count()
	mut n := put_str(mut e.note, 0, 'agent loaded the scene: ')
	n = put_str(mut e.note, n, label_of(e.path.str()))
	e.note_len = n
}

// Notice: shown in place of the counter text in the status bar when there is no error.
fn (mut e Editor) set_note(msg string) {
	e.note_len = put_str(mut e.note, 0, msg)
}

// Last notice; empty if there is none. Allocation-free view.
pub fn (e &Editor) note_text() string {
	return unsafe { tos(&e.note[0], e.note_len) }
}

// Load error: the path is cleared in every case; the message is written only if there is no error yet (a resolution error is not overwritten).
fn (mut e Editor) set_load_error(msg string) {
	if e.err_len == 0 {
		mut n := put_str(mut e.err, 0, 'could not load scene: ')
		n = put_str(mut e.err, n, msg)
		e.err_len = n
	}
	e.path.len = 0
}

// Status text prepared in the last frame (allocation-free view; valid until the next frame).
pub fn (e &Editor) status_text() string {
	return unsafe { tos(&e.status[0], e.status_len) }
}

// One frame: lays out the UI and sends the requests needed. The caller provides the ui.Context.begin/end wrapping.
pub fn (mut e Editor) frame(mut c ui.Context, mut srv protocol.Server) EditorFrame {
	if !e.started {
		e.started = true
		// Paused on startup: the play/step buttons explicitly control when the simulation advances.
		e.send_plain(mut srv, 'sim.pause')
		e.init_fields(srv.registry())
		if e.path.len > 0 {
			e.load_scene(mut srv)
		}
	}
	// If the world was rebuilt (scene.load or sim.reset, from the agent or the editor), id-keyed state is dropped.
	g := srv.world_generation()
	if g != e.gen_seen {
		e.gen_seen = g
		e.world_replaced(mut c)
	}
	// The agent's successful scene.load: adopts the path and shows a notice; every load schedules a fit (fit_pending).
	// The editor's own loads already update loads_seen.
	n := srv.load_count()
	if n != e.loads_seen {
		e.loads_seen = n
		e.fit_pending = true
		e.adopt_agent_load(srv)
	}
	e.measure(c.input().time_ms)
	e.now_ms = c.input().time_ms
	e.sp_frame(mut srv)
	// Toolbar (undo/redo, file field) before the body: undo remaps the selection before a dead selection is dropped.
	e.toolbar(mut c, mut srv)
	e.file_shortcuts(mut c, mut srv)
	e.settle_confirm(mut srv)
	if e.confirm != .idle {
		e.confirm_strip(mut c, mut srv)
	}
	e.body(mut c, mut srv)
	// Scene view: the previous frame's scene rectangle (layout is one frame behind; zero on the first frame, so no work is done).
	scene := c.prev_rect(c.id('scene')) or { ui.Rect{} }
	e.scene_view(mut c, mut srv, scene)
	// Reference overlay after the scene view: drawn above the gizmo and selection frame, and takes the hits.
	e.reference_overlay(mut c)
	// Shortcuts after the fields are drawn: skipped if the keyboard is in a field (ui.Context.shortcut).
	// While the reference overlay is open, these shortcuts do not act on the world behind it (same rule as scene input).
	free_keys := !e.pm.ref_open
	if free_keys && c.shortcut(.f5) {
		if srv.paused() {
			e.send_plain(mut srv, 'sim.resume')
		} else {
			e.send_plain(mut srv, 'sim.pause')
		}
	}
	if free_keys && c.shortcut(.f6) {
		e.send_plain(mut srv, 'sim.pause')
	}
	if free_keys && c.shortcut(.f10) {
		e.step(mut srv)
	}
	// F: frames the selection; if there is none, frames everything.
	if free_keys && e.sv.fields_ok && scene.w > 0 && scene.h > 0 && c.shortcut(.f) {
		if !e.frame_selected(srv.world(), scene) {
			e.frame_all(srv.world(), scene)
		}
	}
	e.format_status(srv)
	// Status bar priority (single rule): temporary error (flash, 4 s) > persistent error (load/resolution) > notice (note) > counter.
	c.statusbar_begin()
	flash := e.flash_text()
	if flash != '' {
		c.text(flash, .caption, ui.danger)
	} else if e.err_len > 0 {
		c.text(e.load_error(), .caption, ui.danger)
	} else if e.note_len > 0 {
		c.statusbar_text(e.note_text())
	} else {
		c.statusbar_text(e.status_text())
	}
	c.statusbar_end()
	return EditorFrame{
		scene:      scene
		cam_cx:     e.cam.cx
		cam_cy:     e.cam.cy
		cam_view_h: e.cam.view_h
		cursor:     c.cursor_hint()
	}
}

fn (mut e Editor) toolbar(mut c ui.Context, mut srv protocol.Server) {
	c.toolbar_begin()
	if c.icon_button_on('Play', .play, !srv.paused()) {
		e.send_plain(mut srv, 'sim.resume')
	}
	c.tooltip('Play')
	if c.icon_button('Pause', .pause, srv.paused()) {
		e.send_plain(mut srv, 'sim.pause')
	}
	if c.icon_button('Step', .step, false) {
		e.step(mut srv)
	}
	// Undo / redo: enabled when the stack is non-empty and no drag group is open.
	undo_n, redo_n := srv.history_lens()
	can_hist := !e.group_open()
	if c.icon_button_ex('Undo', .undo, false, can_hist && undo_n > 0) {
		e.history_step(mut srv, true)
	}
	if c.icon_button_ex('Redo', .redo, false, can_hist && redo_n > 0) {
		e.history_step(mut srv, false)
	}
	e.protocol_menu(mut c, mut srv)
	c.spacer()
	e.file_bar(mut c, mut srv)
	c.toolbar_end()
}

// Name shown in the toolbar (the copy is refreshed when the path changes, see sync_shown).
fn (e &Editor) file_label() string {
	return label_of(e.path.str())
}

// Name: the last component of the path (after / or \); "New scene" for an empty path. Allocation-free view.
fn label_of(p string) string {
	if p.len == 0 {
		return 'New scene'
	}
	mut at := 0
	for i in 0 .. p.len {
		if p[i] == `/` || p[i] == `\\` {
			at = i + 1
		}
	}
	return unsafe { tos(p.str + at, p.len - at) }
}

// Path copy used in drawing (name and full-path hint). Re-copied if the path changed; no allocation.
fn (mut e Editor) sync_shown() {
	p := e.path.str()
	if p == e.shown_str() {
		return
	}
	for i in 0 .. p.len {
		e.shown[i] = p[i]
	}
	e.shown_len = p.len
}

// Copied path; "" if empty or not yet synced.
fn (e &Editor) shown_str() string {
	return unsafe { tos(&e.shown[0], e.shown_len) }
}

// Body: left panel, scene area, and right panel; the splitters change the widths.
fn (mut e Editor) body(mut c ui.Context, mut srv protocol.Server) {
	c.open('body', ui.Box{
		dir:    .row
		width:  ui.grow()
		height: ui.grow()
	})
	c.open('hier', ui.Box{
		dir:    .column
		width:  ui.fixed(e.left_w)
		height: ui.grow()
		bg:     ui.surface_1
	})
	c.open('hier_head', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.toolbar_h)
		padding:     ui.Pad{
			l: ui.space_3
			r: ui.space_1
		}
		gap:         ui.space_1
		align_cross: .center
	})
	c.text('Hierarchy', .body_strong, ui.text_primary)
	c.spacer()
	add, _ := e.sp_icon_btn(mut c, 'Add', .plus, 'New entity at the camera center')
	if add {
		e.spawn_at_camera(mut srv)
	}
	c.close()
	e.hier_list(mut c, mut srv)
	e.script_panel(mut c, mut srv)
	c.close()
	c.splitter('split_l', mut &e.left_w, 160, 420, true)

	c.open('scene', ui.Box{
		dir:         .column
		width:       ui.grow()
		height:      ui.grow()
		gap:         ui.space_1
		align_main:  .center
		align_cross: .center
	})
	if srv.world().alive_count() == 0 {
		c.text('Empty scene', .body_strong, ui.text_secondary)
		c.text('Add an entity with + in the Hierarchy, or open a scene file.', .body, ui.text_secondary)
	}
	c.close()

	c.splitter('split_r', mut &e.right_w, 240, 420, false)
	c.open('inspector', ui.Box{
		dir:    .column
		width:  ui.fixed(e.right_w)
		height: ui.grow()
		bg:     ui.surface_1
	})
	e.inspector(mut c, mut srv)
	c.close()
	c.close()
	// After the inspector: a value being typed is committed before the entity is copied or deleted.
	action := e.hier.action
	e.hier.action = .none
	match action {
		.none {}
		.duplicate { e.duplicate_selected(mut srv) }
		.delete { e.delete_selected(mut srv) }
	}
}

fn (mut e Editor) step(mut srv protocol.Server) {
	mut r := ReqBuf{}
	r.begin('sim.step')
	r.param_int('n', 1)
	_ = editor_request(mut e, mut srv, r.end(), 'step')
}

// Parameterless request (sim.pause/resume): on success the response is ignored; an error appears in the status bar.
fn (mut e Editor) send_plain(mut srv protocol.Server, method string) {
	mut r := ReqBuf{}
	r.begin(method)
	_ = editor_request(mut e, mut srv, r.end(), 'request')
}

// FPS from the frame-time EMA: the first frame has no time; samples are taken in later frames.
fn (mut e Editor) measure(now_ms f64) {
	if e.timed && now_ms > e.last_ms {
		inst := f32(1000.0 / (now_ms - e.last_ms))
		e.fps = if e.fps == 0 { inst } else { e.fps + (inst - e.fps) * fps_alpha }
	}
	e.timed = true
	e.last_ms = now_ms
}

// The "tick N · K entities · paused|running · F fps" buffer is filled; no allocation.
fn (mut e Editor) format_status(srv &protocol.Server) {
	mut n := 0
	n = put_str(mut e.status, n, 'tick ')
	n = put_uint(mut e.status, n, srv.tick())
	n = put_str(mut e.status, n, ' · ')
	n = put_uint(mut e.status, n, u64(srv.world().alive_count()))
	n = put_str(mut e.status, n, ' entities · ')
	n = put_str(mut e.status, n, if srv.paused() { 'paused' } else { 'running' })
	n = put_str(mut e.status, n, ' · ')
	n = put_uint(mut e.status, n, u64(int(e.fps + 0.5)))
	n = put_str(mut e.status, n, ' fps')
	e.status_len = n
}

// Bytes that do not fit are cut (at most status_cap bytes); the cut is moved back to a UTF-8 code point boundary (like ui.TextBuf.set).
// The returned value is the new length.
fn put_str(mut out [status_cap]u8, at int, s string) int {
	mut take := s.len
	if at + take > status_cap {
		take = status_cap - at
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

fn put_uint(mut out [status_cap]u8, at int, v u64) int {
	mut digits := [20]u8{}
	mut k := 0
	mut x := v
	for {
		digits[k] = u8(48 + x % 10)
		k++
		x /= 10
		if x == 0 {
			break
		}
	}
	mut n := at
	for k > 0 {
		k--
		if n >= status_cap {
			break
		}
		out[n] = digits[k]
		n++
	}
	return n
}
