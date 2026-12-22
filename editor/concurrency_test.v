module editor

import cmd
import ecs
import os
import protocol
import sim
import ui

// Editor and agent concurrency (M4c Task 10): two sources change the same world at the same time.
// Real Server + Context, synthetic frames; agent requests go through srv.handle (source agent), editor requests
// go through their own paths (handle_from, .editor). No GL.

fn cc_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn cc_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

// Entity with Transform + Sprite; the id is read from the response.
fn cc_spawn(mut srv protocol.Server, x f32, y f32, size f32) ecs.EntityID {
	line := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":${x},"y":${y}},"Sprite":{"size":${size}}}}}'
	resp := srv.handle(line) or { panic('no response') }
	return protocol.response_entity(resp) or { panic('no id: ${resp}') }
}

// Agent request (source agent): single field write; the response must succeed.
fn cc_agent_set(mut srv protocol.Server, id ecs.EntityID, comp string, field string, v f32) {
	mut r := ReqBuf{}
	r.begin('component.set')
	r.param_entity('entity', id)
	r.param_str('component', comp)
	r.param_str('field', field)
	r.param_f32('value', v)
	resp := srv.handle(r.end()) or { panic('no response') }
	assert protocol.response_ok(resp), 'agent component.set: ${resp}'
}

fn cc_field(srv &protocol.Server, id ecs.EntityID, comp u16, field string) f32 {
	cs := srv.registry().component(comp) or { panic('no component') }
	fi := cs.field_index(field) or { panic('no field: ${field}') }
	return read_f32(srv.world(), id, comp, fi) or { panic('could not read field') }
}

// Two idle frames: the scene rectangle is read from the previous frame's layout.
fn cc_warm(mut c ui.Context, mut e Editor, mut srv protocol.Server) ui.Rect {
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return fr.scene
}

// Hover, press, release (three frames).
fn cc_click_at(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	cc_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	cc_frame(mut c, mut e, mut srv, up)
}

// Click on a button (by its label): the position is read from the previous frame's layout.
fn cc_click_label(mut c ui.Context, mut e Editor, mut srv protocol.Server, label string) {
	r := c.last_rect(label) or { panic('no button: ${label}') }
	cc_click_at(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2)
}

// Clicks the sprite to select it (world (0,0) at the camera center).
fn cc_select_at_origin(mut c ui.Context, mut e Editor, mut srv protocol.Server, r ui.Rect) {
	sx, sy := e.cam.world_to_screen(r, 0, 0)
	cc_click_at(mut c, mut e, mut srv, sx, sy)
}

// Press and drag on the gizmo x arm: crosses the threshold (group opens), first move frame.
fn cc_gizmo_drag_start(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	cc_frame(mut c, mut e, mut srv, down)
	mut drag := ui.Input{ mouse_x: x + 30, mouse_y: y }
	drag.down[0] = true
	cc_frame(mut c, mut e, mut srv, drag)
}

// With the mouse held: Esc (cancels the drag), then release.
fn cc_gizmo_cancel(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	mut esc := ui.Input{ mouse_x: x + 30, mouse_y: y }
	esc.down[0] = true
	esc.keys[0] = .escape
	esc.key_count = 1
	cc_frame(mut c, mut e, mut srv, esc)
	mut up := ui.Input{ mouse_x: x + 30, mouse_y: y }
	up.released[0] = true
	cc_frame(mut c, mut e, mut srv, up)
}

fn cc_undo_count(srv &protocol.Server) int {
	u, _ := srv.history_lens()
	return u
}

// The agent changes another field while a field is being dragged; cancel only undoes the editor's group (D1).
fn test_agent_change_to_other_field_survives_drag_cancel() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := cc_spawn(mut srv, 0, 0, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	has, sel := e.sv.selected()
	assert has && sel == id, 'entity must be selected'
	ox, oy := e.cam.world_to_screen(r, 0, 0)
	undo0 := cc_undo_count(&srv)
	cc_gizmo_drag_start(mut c, mut e, mut srv, ox + 40, oy)
	assert e.sv.mode == .move, 'drag group must be open'
	assert cc_field(&srv, id, ecs.transform_id, 'x') > 0, 'editor is dragging the x field'
	// The agent changes another field (Sprite.size) during the drag.
	cc_agent_set(mut srv, id, 'Sprite', 'size', 9)
	cc_gizmo_cancel(mut c, mut e, mut srv, ox + 40, oy)
	// The editor's drag is cancelled: x went back to its start; the agent's Sprite.size change stays.
	assert cc_field(&srv, id, ecs.transform_id, 'x') == 0, 'cancel returns x to its start'
	assert cc_field(&srv, id, ecs.sprite_id, 'size') == 9, 'agent change must be kept'
	// Only the agent request remains as an undo step.
	assert cc_undo_count(&srv) == undo0 + 1, 'undo: ${cc_undo_count(&srv)} ${undo0}'
	assert !e.ins.grouping && e.sv.mode == .idle
}

// The agent deletes the selected entity: the editor clears the selection on the next frame and the Inspector shows "No selection".
fn test_agent_despawn_clears_selection_next_frame() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := cc_spawn(mut srv, 0, 0, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	has, _ := e.sv.selected()
	assert has, 'a selection must be made'
	assert !e.inspector_empty(), 'Inspector must not be empty when there is a selection'
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.despawn","params":{"entity":${u64(id)}}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp), resp
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	still, _ := e.sv.selected()
	assert !still, 'selection of the deleted entity must drop'
	assert e.inspector_empty(), 'Inspector must show "No selection"'
}

// The agent changes the field being edited: the typed text is kept (it is committed with the next keys).
fn test_agent_change_keeps_user_typed_text() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := cc_spawn(mut srv, 1, 2, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := e.inspector_rect(&c, hit_field, ecs.transform_id, cc_x_index(&srv)) or { panic('no x field') }
	x := fr.x + fr.w / 2
	y := fr.y + fr.h / 2
	cc_click_at(mut c, mut e, mut srv, x, y)
	cc_frame(mut c, mut e, mut srv, cc_text_input(x, y, '2.5'))
	cc_agent_set(mut srv, id, 'Transform', 'x', 7)
	cc_frame(mut c, mut e, mut srv, cc_text_input(x, y, '5'))
	cc_frame(mut c, mut e, mut srv, cc_enter_input(x, y))
	assert cc_field(&srv, id, ecs.transform_id, 'x') == 2.55, 'user text must overwrite the agent value'
}

// The agent changes the field being edited and the user presses Esc: the new world value is shown and the typing is not sent.
fn test_agent_change_then_escape_shows_new_value() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := cc_spawn(mut srv, 1, 2, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := e.inspector_rect(&c, hit_field, ecs.transform_id, cc_x_index(&srv)) or { panic('no x field') }
	x := fr.x + fr.w / 2
	y := fr.y + fr.h / 2
	cc_click_at(mut c, mut e, mut srv, x, y)
	cc_frame(mut c, mut e, mut srv, cc_text_input(x, y, '2.5'))
	undo0 := cc_undo_count(&srv)
	cc_agent_set(mut srv, id, 'Transform', 'x', 7)
	mut esc := ui.Input{ mouse_x: x, mouse_y: y }
	esc.keys[0] = .escape
	esc.key_count = 1
	cc_frame(mut c, mut e, mut srv, esc)
	cc_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert !c.keyboard_captured(), 'Esc exits typing mode'
	assert e.inspector_shown(ecs.transform_id, cc_x_index(&srv)) or { panic('nothing shown') } == 7
	assert cc_field(&srv, id, ecs.transform_id, 'x') == 7
	// Esc sends no typing: only the agent's single undo step exists.
	assert cc_undo_count(&srv) == undo0 + 1, 'Esc must not add an undo step'
}

fn cc_x_index(srv &protocol.Server) u16 {
	cs := srv.registry().component(ecs.transform_id) or { panic('no Transform') }
	return cs.field_index('x') or { panic('no x') }
}

fn cc_text_input(x f32, y f32, s string) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	for i, ch in s {
		inp.chars[i] = u32(ch)
	}
	inp.char_count = s.len
	return inp
}

fn cc_enter_input(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.keys[0] = .enter
	inp.key_count = 1
	return inp
}

// While recording, editor actions are written with source "editor" and agent actions with source "agent"; replay gives the live hash.
fn test_recording_tags_sources_and_replays_to_live_hash() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	cc_warm(mut c, mut e, mut srv)
	path := os.join_path(os.temp_dir(), 'vcore_m4c10_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	started := srv.handle('{"jsonrpc":"2.0","id":1,"method":"record.start"}') or { panic('no response') }
	assert protocol.response_ok(started), started
	// Editor action: the "Add" button (entity.spawn, source editor).
	cc_click_label(mut c, mut e, mut srv, 'Add')
	id := e.sv.sel or { panic('editor must select the new entity') }
	// Agent action: a field of the same entity (source agent).
	cc_agent_set(mut srv, id, 'Transform', 'x', 3)
	stopped := srv.handle('{"jsonrpc":"2.0","id":2,"method":"record.stop","params":{"path":"${path}"}}') or {
		panic('no response')
	}
	assert protocol.response_ok(stopped), stopped
	rec := cmd.load_recording(path) or { panic('could not read recording: ${err}') }
	mut editor_n := 0
	mut agent_n := 0
	for entry in rec.entries {
		match entry.cmd.source {
			.editor { editor_n++ }
			.agent { agent_n++ }
			else {}
		}
	}
	assert editor_n >= 1, 'editor action must be recorded with source editor'
	assert agent_n >= 1, 'agent action must be recorded with source agent'
	res := sim.replay(rec, srv.registry()) or { panic('replay: ${err}') }
	assert res.hash == sim.state_hash(srv.world(), srv.tick()), 'replay hash must equal the live hash'
}

// Single-entity scene file (x=5, y=5) for the agent load tests. The writer process is a separate Server.
fn cc_scene_file(tag string) string {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_${tag}_${os.getpid()}.vscene'
	mut writer := cc_server()
	writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":5},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()
	return path
}

fn cc_agent_load(mut srv protocol.Server, path string) {
	resp := srv.handle('{"jsonrpc":"2.0","id":3,"method":"scene.load","params":{"path":"${path}"}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp), resp
}

fn cc_agent_reset(mut srv protocol.Server) {
	resp := srv.handle('{"jsonrpc":"2.0","id":4,"method":"sim.reset"}') or { panic('no response') }
	assert protocol.response_ok(resp), resp
}

// First entity of the new world (first row in sprite order).
fn cc_first_entity(srv &protocol.Server) ecs.EntityID {
	sp := srv.world().store(ecs.sprite_id)
	assert sp.len() > 0, 'the new world must have a sprite'
	id := srv.world().entities().handle_at(sp.index_at(0)) or { panic('no id') }
	return id
}

// Agent load/reset in the middle of a drag: the editor drops its selection and group; remaining movement and Esc do not write to the new world.
fn test_agent_load_during_gizmo_drag_drops_drag() {
	path := cc_scene_file('gizmo')
	defer {
		os.rm(path) or {}
	}
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_ = cc_spawn(mut srv, 0, 0, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	ox, oy := e.cam.world_to_screen(r, 0, 0)
	cc_gizmo_drag_start(mut c, mut e, mut srv, ox + 40, oy)
	assert e.sv.mode == .move, 'drag group must be open'
	cc_agent_load(mut srv, path)
	// Load frame: the selection and group drop; the undo history belongs to the new world (empty).
	cc_frame(mut c, mut e, mut srv, cc_held(ox + 60, oy))
	has, _ := e.sv.selected()
	assert !has, 'selection must drop after load'
	assert e.sv.mode == .idle && !e.ins.grouping, 'drag must stop'
	id := cc_first_entity(&srv)
	x0 := cc_field(&srv, id, ecs.transform_id, 'x')
	undo0 := cc_undo_count(&srv)
	// The held mouse moves to new positions, then Esc and release: no write reaches the new world.
	cc_frame(mut c, mut e, mut srv, cc_held(ox + 90, oy))
	cc_gizmo_cancel(mut c, mut e, mut srv, ox + 90, oy)
	assert cc_field(&srv, id, ecs.transform_id, 'x') == x0, 'new world must not change'
	assert cc_undo_count(&srv) == undo0, 'no extra undo step may be created: ${cc_undo_count(&srv)} ${undo0}'
	assert !e.note_text().contains('undo'), 'spurious undo notice: ${e.note_text()}'
}

// sim.reset with a selected entity: the selection drops, no undo step is added, nothing is written to the new world.
fn test_agent_reset_with_selection_clears_selection() {
	mut srv := cc_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_ = cc_spawn(mut srv, 0, 0, 4)
	r := cc_warm(mut c, mut e, mut srv)
	cc_select_at_origin(mut c, mut e, mut srv, r)
	has0, _ := e.sv.selected()
	assert has0, 'a selection must be made'
	ox, oy := e.cam.world_to_screen(r, 0, 0)
	cc_gizmo_drag_start(mut c, mut e, mut srv, ox + 40, oy)
	cc_agent_reset(mut srv)
	// The agent builds a new entity after the reset: the id may match the old one (the selection would wrongly look alive).
	_ = cc_spawn(mut srv, 7, 7, 4)
	cc_frame(mut c, mut e, mut srv, cc_held(ox + 90, oy))
	has, _ := e.sv.selected()
	assert !has, 'selection must drop after reset'
	assert e.sv.mode == .idle && !e.ins.grouping
	assert cc_undo_count(&srv) == 1, 'only the agent spawn step must exist on reset: ${cc_undo_count(&srv)}'
	assert srv.world().alive_count() == 1, 'the new world must contain only the agent entity'
}

// Position with the mouse (left button) held: not the moment of the press but an intermediate frame of the drag.
fn cc_held(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.down[0] = true
	return inp
}
