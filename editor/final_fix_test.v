module editor

import ecs
import os
import protocol
import sim
import ui

// M4c final fix round (I2, R12, M1, M2): real Server + Context, synthetic frames, no GL.

fn ff_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn ff_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

fn ff_idle(mut c ui.Context, mut e Editor, mut srv protocol.Server) {
	ff_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
}

fn ff_key(k ui.Key, ctrl bool) ui.Input {
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1 }
	inp.keys[0] = k
	inp.key_count = 1
	inp.ctrl = ctrl
	return inp
}

// Click a button: hover, press, release (three frames). The position is read from the previous frame's layout.
fn ff_click_rect(mut c ui.Context, mut e Editor, mut srv protocol.Server, r ui.Rect) {
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	ff_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	ff_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	ff_frame(mut c, mut e, mut srv, up)
}

// Temporary path: a .vscene name that is deleted if it exists; forward slashes.
fn ff_tmp(tag string) string {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_${tag}_${os.getpid()}.vscene'
	os.rm(path) or {}
	return path
}

// Single-entity (Transform + Sprite) scene file, for the load tests.
fn ff_scene_file(tag string) string {
	path := ff_tmp(tag)
	mut writer := ff_server()
	writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":5},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()
	return path
}

fn ff_spawn(mut srv protocol.Server) ecs.EntityID {
	resp := srv.handle('{"jsonrpc":"2.0","id":5,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	return protocol.response_entity(resp) or { panic('no id') }
}

// I2: a missing file starts an empty scene: the path is kept, no error, not dirty.
fn test_missing_scene_starts_empty_with_path() {
	path := ff_tmp('missing')
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new(path)
	ff_idle(mut c, mut e, mut srv)
	assert e.load_error() == '', 'there must be no error for a missing file: ${e.load_error()}'
	assert e.path.str() == path, 'path must be kept: ${e.path.str()}'
	assert e.file_label() == os.file_name(path), 'name must come from the path: ${e.file_label()}'
	assert srv.world().alive_count() == 0, 'empty scene'
	assert !e.dirty(srv.change_count()), 'a new empty scene must not look dirty'
}

// I2: starting with a missing path, Ctrl+S creates the file.
fn test_ctrl_s_creates_missing_scene_at_path() {
	path := ff_tmp('create')
	mut srv := ff_server()
	defer {
		srv.close()
		os.rm(path) or {}
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new(path)
	ff_idle(mut c, mut e, mut srv)
	assert !os.exists(path), 'the file must not exist at the start'
	ff_frame(mut c, mut e, mut srv, ff_key(.s, true))
	assert os.exists(path), 'Ctrl+S must create the file at the path'
	assert e.load_error() == '', 'there must be no error: ${e.load_error()}'
}

// R12: a successful agent load adopts the path, makes the scene clean, and shows a note.
fn test_agent_load_adopts_path_cleans_and_notes() {
	path := ff_scene_file('adopt')
	defer {
		os.rm(path) or {}
	}
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ff_idle(mut c, mut e, mut srv)
	resp := srv.handle('{"jsonrpc":"2.0","id":3,"method":"scene.load","params":{"path":"${path}"}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp), resp
	ff_idle(mut c, mut e, mut srv)
	assert e.path.str() == path, 'the agent path must be adopted: ${e.path.str()}'
	assert !e.dirty(srv.change_count()), 'after the load the scene must be clean'
	assert e.note_text() == 'agent loaded the scene: ${os.file_name(path)}', 'note: ${e.note_text()}'
}

// M1: with the menu open, Delete does not delete the selected entity (shortcuts are left to the menu).
fn test_open_menu_gates_delete_shortcut() {
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ff_spawn(mut srv)
	e.sv.sel = id
	ff_idle(mut c, mut e, mut srv)
	ff_idle(mut c, mut e, mut srv)
	btn := e.add_component_rect(&c) or { panic('no add button') }
	ff_click_rect(mut c, mut e, mut srv, btn)
	ff_idle(mut c, mut e, mut srv)
	ff_idle(mut c, mut e, mut srv)
	assert c.menu_open(), 'menu must be open'
	ff_frame(mut c, mut e, mut srv, ff_key(.delete, false))
	assert srv.world().is_alive(id), 'Delete must not delete the entity while the menu is open'
}

// M1: the Esc that closes the menu does not also close the path field.
fn test_menu_escape_does_not_close_path_field() {
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ff_spawn(mut srv)
	e.sv.sel = id
	ff_idle(mut c, mut e, mut srv)
	ff_idle(mut c, mut e, mut srv)
	// Path field open (the Open button itself is not the subject of this test).
	e.show_field(.open)
	ff_idle(mut c, mut e, mut srv)
	assert e.file_field == .open, 'path field must be open'
	btn := e.add_component_rect(&c) or { panic('no add button') }
	ff_click_rect(mut c, mut e, mut srv, btn)
	ff_idle(mut c, mut e, mut srv)
	ff_idle(mut c, mut e, mut srv)
	ff_frame(mut c, mut e, mut srv, ff_key(.escape, false))
	assert e.file_field == .open, 'Esc from the menu must not close the path field'
}

// M2: a failed editor request is shown as an error in the status bar (flash).
fn test_failed_editor_request_flashes_error() {
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ff_idle(mut c, mut e, mut srv)
	ghost := ecs.EntityID(999999)
	e.sv.sel = ghost
	e.set_transform(mut srv, 'x', 2)
	assert e.flash_text() != '', 'component.set error must be visible in the status bar'
	e.flash_len = 0
	e.comp_request(mut srv, 'component.remove', ghost, 'Sprite')
	assert e.flash_text() != '', 'component.remove error must be visible in the status bar'
}

// M2: a successful request does not remove another notice.
fn test_successful_request_keeps_unrelated_note() {
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ff_idle(mut c, mut e, mut srv)
	e.set_note('unrelated notice')
	e.spawn_at_camera(mut srv)
	assert e.note_text() == 'unrelated notice', 'a successful request must not clear the notice: ${e.note_text()}'
}

// M2 (a): a load error does not overwrite a resolve error.
fn test_load_error_keeps_field_error() {
	mut srv := ff_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ff_idle(mut c, mut e, mut srv)
	e.set_error('could not resolve scene fields: Transform component is not registered')
	e.set_load_error('could not read file')
	assert e.load_error().contains('fields'), 'resolve error must be kept: ${e.load_error()}'
}
