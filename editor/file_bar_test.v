module editor

import os
import ecs
import protocol
import sim
import ui

// Undo / redo, save / open, the unsaved-changes strip and status bar errors (M4c Task 9).
// Test files compile separately: the helpers are the same as in editor_test.v.

fn edt_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn edt_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

fn edt_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, label string) {
	r := c.last_rect(label) or { panic('no button: ${label}') }
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	edt_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	edt_frame(mut c, mut e, mut srv, up)
}

fn edt_key(k ui.Key) ui.Input {
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1 }
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

fn fb_spawn(mut srv protocol.Server) ecs.EntityID {
	resp := srv.handle('{"jsonrpc":"2.0","id":3,"method":"entity.spawn"}') or { panic('no response') }
	return protocol.response_entity(resp) or { panic('no id') }
}

fn fb_ctrl(k ui.Key, shift bool) ui.Input {
	mut inp := edt_key(k)
	inp.ctrl = true
	inp.shift = shift
	return inp
}

// Strip buttons are drawn under push_id(1): the id is computed in the same stack.
fn fb_strip_id(mut c ui.Context, label string) u32 {
	c.push_id(1)
	id := c.id(label)
	c.pop_id()
	return id
}

fn fb_click_id(mut c ui.Context, mut e Editor, mut srv protocol.Server, id u32) {
	r := c.last_rect_id(id) or { panic('no button') }
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	edt_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	edt_frame(mut c, mut e, mut srv, up)
}

fn fb_tmp(name string) string {
	return os.join_path(os.temp_dir(), 'vcore_m4c9_${name}_${os.getpid()}.vscene')
}

fn test_ctrl_z_y_undo_redo() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fb_spawn(mut srv)
	assert srv.world().alive_count() == 1
	edt_frame(mut c, mut e, mut srv, fb_ctrl(.z, false))
	assert srv.world().alive_count() == 0, 'Ctrl+Z undoes'
	edt_frame(mut c, mut e, mut srv, fb_ctrl(.z, true))
	assert srv.world().alive_count() == 1, 'Ctrl+Shift+Z redoes'
	edt_frame(mut c, mut e, mut srv, fb_ctrl(.z, false))
	assert srv.world().alive_count() == 0
	edt_frame(mut c, mut e, mut srv, fb_ctrl(.y, false))
	assert srv.world().alive_count() == 1, 'Ctrl+Y redoes'
}

fn test_undo_buttons_disabled_when_empty() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	// Empty stack: the buttons do nothing; a click produces no error or notice.
	edt_click(mut c, mut e, mut srv, 'Undo')
	edt_click(mut c, mut e, mut srv, 'Redo')
	assert e.flash_text() == '', 'no error on an empty stack'
	fb_spawn(mut srv)
	edt_click(mut c, mut e, mut srv, 'Undo')
	assert srv.world().alive_count() == 0, 'an enabled button undoes'
	edt_click(mut c, mut e, mut srv, 'Redo')
	assert srv.world().alive_count() == 1, 'an enabled button redoes'
}

fn test_undo_remaps_selection() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut e := Editor.new('')
	a := fb_spawn(mut srv)
	resp := srv.handle('{"jsonrpc":"2.0","id":4,"method":"entity.despawn","params":{"entity":${u64(a)}}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp)
	// The selected entity (before it is dropped at the start of the frame) is moved to the new id on undo.
	e.sv.sel = a
	e.history_step(mut srv, true)
	has, sel := e.sv.selected()
	assert has && sel != a, 'selection must move to the new id'
	assert srv.world().is_alive(sel)
}

fn test_undo_skipped_while_drag_group_open() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut e := Editor.new('')
	fb_spawn(mut srv)
	e.ins.grouping = true
	e.history_step(mut srv, true)
	assert srv.world().alive_count() == 1, 'undo must not be requested while the drag group is open'
}

fn test_save_with_path_clears_dirty() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	path := fb_tmp('save')
	defer {
		os.rm(path) or {}
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	e.path.set(path) // Editor.new(path) tries to load at startup; the path is cleared if the file is missing
	fb_spawn(mut srv)
	assert e.saved_count != srv.change_count(), 'dirty'
	edt_click(mut c, mut e, mut srv, 'Save')
	assert e.saved_count == srv.change_count(), "save clears the dirty state: flash=${e.flash_text()}"
	assert os.exists(path)
}

fn test_save_without_path_opens_field() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	path := fb_tmp('field')
	defer {
		os.rm(path) or {}
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	edt_click(mut c, mut e, mut srv, 'Save')
	assert e.file_field == .save, 'the path field opens when there is no path'
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert c.last_rect('Path') != none, 'field is drawn'
	e.field.set(path)
	edt_frame(mut c, mut e, mut srv, edt_key(.enter))
	assert e.file_field == .idle, 'Enter closes the field'
	assert e.path.str() == path
	assert os.exists(path)
}

fn test_open_loads_scene_and_clears_selection() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	path := fb_tmp('open')
	defer {
		os.rm(path) or {}
	}
	mut e := Editor.new('')
	fb_spawn(mut srv)
	assert e.save_to(mut srv, path)
	fb_spawn(mut srv)
	assert srv.world().alive_count() == 2
	e.sv.sel = fb_spawn(mut srv)
	assert e.open_path(mut srv, path)
	assert srv.world().alive_count() == 1, 'the file is loaded'
	has, _ := e.sv.selected()
	assert !has, 'load clears the selection'
	assert e.saved_count == srv.change_count(), 'clean start after load'
	assert e.path.str() == path
}

fn test_dirty_close_shows_confirm_strip() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	path := fb_tmp('close')
	defer {
		os.rm(path) or {}
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	e.path.set(path) // Editor.new(path) tries to load at startup; the path is cleared if the file is missing
	fb_spawn(mut srv)
	e.request_close()
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.confirm == .close, 'closing while dirty opens the strip'
	assert !e.should_close(), 'the window stays open while the strip is shown'
	assert c.last_rect('confirm') != none, 'strip is drawn'
	fb_click_id(mut c, mut e, mut srv, fb_strip_id(mut c, 'Cancel'))
	assert e.confirm == .idle && !e.should_close(), 'Cancel closes the strip'
	e.request_close()
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fb_click_id(mut c, mut e, mut srv, fb_strip_id(mut c, 'Save'))
	assert e.should_close(), 'Save saves and closes'
	assert os.exists(path)
}

fn test_close_clean_closes_at_once() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	e.request_close()
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.should_close(), 'with no unsaved changes it closes immediately'
}

fn test_save_error_shows_status() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fb_spawn(mut srv)
	assert !e.save_to(mut srv, 'C:/vcore_no_such_dir_m4c9/x.vscene')
	assert e.flash_text().len > 0, 'the error is visible in the status bar'
	assert e.saved_count != srv.change_count(), 'a failed save stays dirty'
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: 3999 })
	assert e.flash_text().len > 0, 'visible before 4 s elapses'
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: 4001 })
	assert e.flash_text() == '', 'disappears after 4 s'
}

fn test_poll_close_clean_closes_at_once() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	e.request_close()
	e.poll_close(mut srv)
	assert e.should_close(), 'a minimized clean window closes immediately'
}

fn test_poll_close_dirty_keeps_request_pending() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fb_spawn(mut srv)
	e.request_close()
	e.poll_close(mut srv)
	assert !e.should_close(), 'a dirty window does not close before a frame is drawn'
	assert e.confirm_pending(), 'the strip stays as a pending request'
	assert e.confirm == .close
}

fn test_esc_closes_field_and_cancels_confirm() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	edt_click(mut c, mut e, mut srv, 'Save')
	assert e.file_field == .save
	edt_frame(mut c, mut e, mut srv, edt_key(.escape))
	assert e.file_field == .idle, 'Esc closes the path field'
	fb_spawn(mut srv)
	e.request_close()
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.confirm == .close
	edt_frame(mut c, mut e, mut srv, edt_key(.escape))
	assert e.confirm == .idle && !e.should_close(), 'Esc cancels the pending request'
}

fn test_strip_save_failure_keeps_window_open() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fb_spawn(mut srv)
	e.path.set('C:/vcore_no_such_dir_m4c9/x.vscene')
	e.request_close()
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.confirm == .close
	fb_click_id(mut c, mut e, mut srv, fb_strip_id(mut c, 'Save'))
	assert !e.should_close(), 'the window stays open if the save fails'
	assert e.confirm == .close, 'the strip stays open'
	assert e.flash_text().len > 0, 'the error is visible'
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.flash_text().len > 0, 'the error stays visible in the status bar across frames'
}
