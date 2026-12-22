module editor

import ui
import protocol

// File and history (M4c Task 9): undo/redo, the save/open path field, the unsaved-changes strip,
// and a 4 s error notice in the status bar. Writes to the world go through history.* and scene.* requests.

const flash_ms = f64(4000) // how long an error notice stays visible (ms)
const field_w = f32(240) // path field width

// Mode of the path field: closed, save (Enter = save), or open (Enter = load).
enum FileField {
	idle
	save
	open
	script_load // Scripts section: Enter = script.load {name: file name, path}
	screenshot  // Protocol menu: Enter = capture.screenshot {path}
	record      // Protocol menu: Enter = record.stop {path}
	replay      // Protocol menu: Enter = replay.run {path}
}

// Pending action of the unsaved-changes strip: open the path in target, or close the window.
enum Confirm {
	idle
	open
	close
	reset // Protocol → Reset world: confirmation strip (regardless of dirtiness)
}

fn (e &Editor) dirty(count u64) bool {
	return count != e.saved_count
}

// Window close request (cmd_main): dirtiness is checked at the start of the frame.
pub fn (mut e Editor) request_close() {
	e.close_asked = true
}

// Can the window close: it was saved, or the unsaved changes were confirmed.
pub fn (e &Editor) should_close() bool {
	return e.closing
}

// Undo and redo are not requested while a drag group is open (the protocol rejects them with editor_group_open).
fn (e &Editor) group_open() bool {
	return e.sv.mode == .move || e.ins.grouping
}

// history.undo / history.redo: if applied, the selection moves to the new id per the remap.
fn (mut e Editor) history_step(mut srv protocol.Server, undo bool) {
	if e.group_open() {
		return
	}
	mut r := ReqBuf{}
	r.begin(if undo { 'history.undo' } else { 'history.redo' })
	resp := editor_request(mut e, mut srv, r.end(), if undo { 'undo' } else { 'redo' }) or { return }
	has, sel := e.sv.selected()
	if has {
		if n := protocol.response_remap(resp, sel) {
			e.sv.sel = n
		}
	}
}

// Status bar error notice (4 s). The text is copied into a buffer; no allocation.
fn (mut e Editor) flash_error(a string, b string) {
	mut n := put_str(mut e.flash, 0, a)
	n = put_str(mut e.flash, n, b)
	e.flash_len = n
	e.flash_until = e.now_ms + flash_ms
}

// The visible error notice, or empty if it has expired or does not exist. Allocation-free view.
fn (e &Editor) flash_text() string {
	if e.flash_len == 0 || e.now_ms >= e.flash_until {
		return ''
	}
	return unsafe { tos(&e.flash[0], e.flash_len) }
}

// scene.save: on success the path and saved_count are updated, and the path field closes. An error appears in the
// status bar.
fn (mut e Editor) save_to(mut srv protocol.Server, path string) bool {
	mut r := ReqBuf{}
	r.begin('scene.save')
	r.param_str('path', path)
	_ = editor_request(mut e, mut srv, r.end(), 'save') or { return false }
	e.path.set(path)
	e.saved_count = srv.change_count()
	e.file_field = .idle
	return true
}

// scene.load: on success the selection is cleared, the camera resets, and saved_count is synced. An error changes
// neither the path nor the world.
fn (mut e Editor) open_path(mut srv protocol.Server, path string) bool {
	e.close_drag(mut srv)
	mut r := ReqBuf{}
	r.begin('scene.load')
	r.param_str('path', path)
	_ = editor_request(mut e, mut srv, r.end(), 'load') or { return false }
	e.path.set(path)
	e.saved_count = srv.change_count()
	e.loads_seen = srv.load_count()
	e.sv.sel = none
	e.cam.cx = 0
	e.cam.cy = 0
	e.cam.view_h = cam_view_h
	e.fit_pending = true
	e.file_field = .idle
	e.confirm = .idle
	return true
}

// Closes the open drag group, so that load and undo never run into an open group.
fn (mut e Editor) close_drag(mut srv protocol.Server) {
	e.leave_drag(mut srv)
	if e.ins.grouping {
		srv.history_end_group()
		e.ins.grouping = false
	}
}

// Opens the path field; focus is given to the field in the next frame.
fn (mut e Editor) show_field(mode FileField) {
	e.file_field = mode
	e.field.set(if mode == .save || mode == .open { e.path.str() } else { '' })
	e.focus_next = true
}

// Pending action (after a save or a strip decision): close or load (the path field if there is no target).
fn (mut e Editor) proceed(mut srv protocol.Server) {
	pending := e.confirm
	e.confirm = .idle
	match pending {
		.close {
			e.closing = true
		}
		.open {
			if e.target.len > 0 {
				e.open_path(mut srv, e.target.str())
			} else {
				e.show_field(.open)
			}
		}
		.idle, .reset {}
	}
}

// Title of the path field (per mode): says what Enter does; there is no title in save or open mode.
fn (e &Editor) field_caption() string {
	return match e.file_field {
		.script_load { 'Script path (.vs)' }
		.screenshot { 'Screenshot path (.png)' }
		.record { 'Recording path (.vcrec)' }
		.replay { 'Recording to play (.vcrec)' }
		else { '' }
	}
}

// Save (button or Ctrl+S): saves if there is a path; otherwise the path field opens in save mode.
fn (mut e Editor) save_click(mut srv protocol.Server) {
	if e.path.len == 0 {
		if e.file_field != .save {
			e.show_field(.save)
		}
		return
	}
	_ = e.save_to(mut srv, e.path.str())
}

// Open: if dirty, the strip appears (the path field opens after Save or Don't save); otherwise the path field opens.
fn (mut e Editor) open_click(mut srv protocol.Server) {
	if e.dirty(srv.change_count()) {
		e.confirm = .open
		e.target.len = 0
		return
	}
	e.show_field(.open)
}

// Enter in the path field: in save mode it saves (if the strip is up, the pending action continues); in open mode it
// shows the strip if dirty, otherwise loads.
fn (mut e Editor) field_commit(mut srv protocol.Server) {
	p := e.field.str()
	if p == '' {
		e.flash_error('path is empty', '')
		return
	}
	if e.file_field == .script_load {
		e.script_load_commit(mut srv, p)
		return
	}
	if e.file_field in [.screenshot, .record, .replay] {
		e.pm_commit(mut srv, p)
		return
	}
	if e.file_field == .save {
		if e.save_to(mut srv, p) {
			e.proceed(mut srv)
		}
		return
	}
	if e.dirty(srv.change_count()) {
		e.target.set(p)
		e.file_field = .idle
		e.confirm = .open
		return
	}
	_ = e.open_path(mut srv, p)
}

// Strip Save: if there is a path, it saves and continues the pending action; otherwise the path field
// opens in save mode.
fn (mut e Editor) confirm_save(mut srv protocol.Server) {
	if e.path.len == 0 {
		if e.file_field != .save {
			e.show_field(.save)
		}
		return
	}
	if e.save_to(mut srv, e.path.str()) {
		e.proceed(mut srv)
	}
}

// Strip Cancel: the pending action and the path field close; the window stays open.
fn (mut e Editor) cancel_confirm() {
	e.confirm = .idle
	e.file_field = .idle
}

// Close request and strip state: if not dirty, the pending action proceeds immediately; if dirty, the strip is shown.
fn (mut e Editor) settle_confirm(mut srv protocol.Server) {
	if e.close_asked {
		e.close_asked = false
		if e.dirty(srv.change_count()) {
			e.confirm = .close
		} else {
			e.closing = true
		}
	}
	if e.confirm != .idle && e.confirm != .reset && !e.dirty(srv.change_count()) {
		e.proceed(mut srv)
	}
}

// Unsaved-changes strip: a thin warning edge, Save / Don't save / Cancel.
fn (mut e Editor) confirm_strip(mut c ui.Context, mut srv protocol.Server) {
	c.open('confirm', ui.Box{
		dir:    .row
		width:  ui.grow()
		height: ui.fixed(ui.toolbar_h)
		bg:     ui.surface_2
	})
	c.open('confirm_edge', ui.Box{
		width:  ui.fixed(ui.notice_edge_w)
		height: ui.grow()
		bg:     ui.warning
	})
	c.close()
	c.open('confirm_row', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.grow()
		padding:     ui.pad_xy(ui.space_3, 0)
		gap:         ui.space_2
		align_cross: .center
	})
	c.text(if e.confirm == .reset { 'Reset the world? This deletes all entities and cannot be undone' } else { 'Unsaved changes' }, .body_strong, ui.text_primary)
	c.spacer()
	// The strip buttons carry the same labels as the toolbar buttons: a separate ID stack.
	c.push_id(1)
	if e.confirm == .reset {
		if c.button_ex('Reset', .secondary, true) {
			e.pm_reset(mut srv)
		}
		if c.button_ex('Cancel', .ghost, true) {
			e.cancel_confirm()
		}
		c.pop_id()
		c.close()
		c.close()
		return
	}
	if c.button_ex('Save', .primary, true) {
		e.confirm_save(mut srv)
	}
	if c.button_ex('Don\'t save', .secondary, true) {
		e.proceed(mut srv)
	}
	if c.button_ex('Cancel', .ghost, true) {
		e.cancel_confirm()
	}
	c.pop_id()
	c.close()
	c.close()
}

// File section of the toolbar: dirty dot, label, path field (when open), Open and Save.
fn (mut e Editor) file_bar(mut c ui.Context, mut srv protocol.Server) {
	if e.dirty(srv.change_count()) {
		c.text('•', .body_strong, ui.warning)
	}
	// Name box: a long name is cut with … ; the full path is in a hover tip (shown when hovering the name box). The name and the tip read from the same copy:
	// the measured width matches the drawn text even if the path changes later in the frame.
	e.sync_shown()
	c.open('file_name', ui.Box{
		width:  ui.fit()
		height: ui.fit()
	})
	c.text_trunc(label_of(e.shown_str()), .body_strong, ui.text_primary, ui.file_name_max_w)
	c.close()
	if e.shown_len > 0 {
		c.tooltip(e.shown_str())
	}
	if e.file_field != .idle {
		if e.focus_next {
			c.focus_label('Path')
			e.focus_next = false
		}
		cap := e.field_caption()
		if cap != '' {
			c.text(cap, .caption, ui.text_muted)
		}
		enter := c.text_field('Path', mut e.field, field_w)
		if enter {
			e.field_commit(mut srv)
		}
	}
	c.spacer()
	if c.button_ex('Open', .secondary, true) {
		e.open_click(mut srv)
	}
	if c.button_ex('Save', .primary, true) {
		e.save_click(mut srv)
	}
}

// Ctrl+Z undoes; Ctrl+Y and Ctrl+Shift+Z redo; Ctrl+S saves. c.shortcut is skipped while the keyboard is in a field.
fn (mut e Editor) file_shortcuts(mut c ui.Context, mut srv protocol.Server) {
	// Esc: closes the open path field or the pending strip; it is seen here even if the field consumed Esc.
	// While the reference overlay is open, Esc closes only it (the topmost one).
	if !c.menu_open() && !e.pm.ref_open && key_hit(c.input(), .escape) && (e.file_field != .idle || e.confirm != .idle) {
		e.cancel_confirm()
	}
	if !c.input().ctrl {
		return
	}
	if c.shortcut(.z) {
		e.history_step(mut srv, !c.input().shift)
	}
	if c.shortcut(.y) {
		e.history_step(mut srv, false)
	}
	if c.shortcut(.s) {
		e.save_click(mut srv)
	}
}

// Was a key pressed in this frame (auto-repeat does not count).
fn key_hit(inp &ui.Input, k ui.Key) bool {
	for i in 0 .. inp.key_count {
		if inp.keys[i] == k && !inp.key_repeat[i] {
			return true
		}
	}
	return false
}

// Processes the close request without drawing a frame (minimized window): if clean, the window closes immediately; if
// dirty, the strip is shown.
pub fn (mut e Editor) poll_close(mut srv protocol.Server) {
	e.settle_confirm(mut srv)
}

// Is the unsaved-changes strip waiting? (A minimized window is restored to show it.)
pub fn (e &Editor) confirm_pending() bool {
	return e.confirm != .idle && e.confirm != .reset
}
