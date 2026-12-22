module editor

import ecs
import math
import os
import protocol
import sim
import ui

// Inspector tests: real Server + Context, synthetic mouse/keyboard frames (no GL).
fn ins_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn ins_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) {
	c.begin(inp, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	c.end()
}

fn ins_hover(x f32, y f32) ui.Input {
	return ui.Input{ mouse_x: x, mouse_y: y }
}

fn ins_down(x f32, y f32, pressed bool) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.down[0] = true
	inp.pressed[0] = pressed
	return inp
}

fn ins_up(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.released[0] = true
	return inp
}

fn ins_key(x f32, y f32, k ui.Key) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

fn ins_text(x f32, y f32, s string) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	for i, ch in s {
		inp.chars[i] = u32(ch)
	}
	inp.char_count = s.len
	return inp
}

// Hover, press, release (three frames): enters typing mode on the number field.
fn ins_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x, y, true))
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
}

// Drag: held mouse from x0 to x1 in two steps (threshold crossed), then released.
fn ins_drag(mut c ui.Context, mut e Editor, mut srv protocol.Server, x0 f32, y f32, x1 f32) {
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y, true))
	mid := x0 + (x1 - x0) / 2
	ins_frame(mut c, mut e, mut srv, ins_down(mid, y, false))
	ins_frame(mut c, mut e, mut srv, ins_down(x1, y, false))
	ins_frame(mut c, mut e, mut srv, ins_up(x1, y))
}

// Transform x/y + Sprite size; Sprite r=0 (range [0, 1]). Entity selected, two frames for the layout.
fn ins_setup(mut c ui.Context, mut e Editor, mut srv protocol.Server) u64 {
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	id := u64(protocol.response_entity(resp) or { panic('no id') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return id
}

fn ins_field_index(srv &protocol.Server, comp u16, field string) u16 {
	cs := srv.registry().component(comp) or { panic('no component') }
	return cs.field_index(field) or { panic('no field: ${field}') }
}

fn ins_field_rect(e &Editor, c &ui.Context, srv &protocol.Server, comp u16, field string) ui.Rect {
	fi := ins_field_index(srv, comp, field)
	return e.inspector_rect(c, hit_field, comp, fi) or { panic('no field box: ${field}') }
}

fn ins_field_value(srv &protocol.Server, id u64, comp u16, field string) f32 {
	fi := ins_field_index(srv, comp, field)
	return read_f32(srv.world(), ecs.EntityID(id), comp, fi) or { panic('could not read field') }
}

fn ins_undo_count(srv &protocol.Server) int {
	u, _ := srv.history_lens()
	return u
}

fn test_inspector_shows_components_and_fields() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ins_setup(mut c, mut e, mut srv)
	for f in ['x', 'y'] {
		r := ins_field_rect(&e, &c, &srv, ecs.transform_id, f)
		assert r.h > 0
	}
	// prev_* is the interpolation's own state: it is not shown.
	assert e.inspector_rect(&c, hit_field, ecs.transform_id, ins_field_index(&srv, ecs.transform_id, 'prev_x')) == none
	for f in ['size', 'r', 'g', 'b'] {
		r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, f)
		assert r.h > 0
	}
	assert e.inspector_rect(&c, hit_section, ecs.transform_id, 0) != none
	assert e.inspector_rect(&c, hit_section, ecs.sprite_id, 0) != none
}

fn test_field_drag_is_one_undo_step() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	undo0 := ins_undo_count(&srv)
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	x := ins_field_value(&srv, id, ecs.transform_id, 'x')
	assert x > 1
	assert ins_undo_count(&srv) == undo0 + 1
	srv.history_undo() or { panic(err) }
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
}

fn test_field_drag_cancel_restores() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x0 := r.x + r.w / 2
	y0 := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y0))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y0, true))
	ins_frame(mut c, mut e, mut srv, ins_down(x0 + 40, y0, false))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') > 1
	// Esc cancels the drag with the mouse still held (before release).
	mut esc := ins_down(x0 + 40, y0, false)
	esc.keys[0] = .escape
	esc.key_count = 1
	ins_frame(mut c, mut e, mut srv, esc)
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
	assert !e.ins.grouping
	ins_frame(mut c, mut e, mut srv, ins_up(x0 + 40, y0))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
	assert ins_undo_count(&srv) == undo0
	assert !e.ins.grouping
}

fn test_typed_commit_sets_value() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2.5'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 2.5
	assert ins_undo_count(&srv) == undo0 + 1
}

fn test_out_of_range_shows_error_and_sends_nothing() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ri := ins_field_index(&srv, ecs.sprite_id, 'r')
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == 'Sprite.r must be in [0, 1]'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	assert ins_undo_count(&srv) == undo0
	// The error text is below the color row: r, g and b stay on one line and the next row moves down.
	g := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'g')
	assert ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r') == r && g.y == r.y && g.h == r.h
	// A rejected value stays in the field edit; Esc leaves the edit and clears the error.
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .escape))
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == ''
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	// A valid typed value clears the error.
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '0.5'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0.5
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == ''
}

fn test_drag_clamps_to_schema_range() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 5000)
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 1
}

fn test_readonly_script_field_not_editable() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	meter := ins_add_meter(mut c, mut e, mut srv, id)
	before := ins_field_value(&srv, id, meter, 'level')
	r := ins_field_rect(&e, &c, &srv, meter, 'level')
	undo0 := ins_undo_count(&srv)
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	assert ins_field_value(&srv, id, meter, 'level') == before
	assert ins_undo_count(&srv) == undo0
	assert !e.ins.grouping
}

fn test_remove_component_icon() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	h := e.inspector_rect(&c, hit_section, ecs.sprite_id, 0) or { panic('no Sprite section') }
	// Trash icon at the right end of the header; a square button of row_h size.
	x := h.x + h.w - ui.row_h / 2
	y := h.y + h.h / 2
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert !srv.world().has(ecs.EntityID(id), ecs.sprite_id)
	assert srv.world().has(ecs.EntityID(id), ecs.transform_id)
}

fn test_add_component_menu() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	// First missing component (registry order): first item in the menu.
	reg := srv.registry()
	mut missing := ecs.transform_id
	for comp in u16(0) .. reg.count() {
		if !srv.world().has(ecs.EntityID(id), comp) {
			missing = comp
			break
		}
	}
	assert !srv.world().has(ecs.EntityID(id), missing)
	btn := e.inspector_rect(&c, hit_add, 0, 0) or { panic('no add button') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	ins_click(mut c, mut e, mut srv, x, y)
	// The menu is open; keyboard navigation works after a frame is drawn: down, Enter.
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ins_key(-1, -1, .down))
	ins_frame(mut c, mut e, mut srv, ins_key(-1, -1, .enter))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert srv.world().has(ecs.EntityID(id), missing)
}

fn test_external_change_updates_field_when_not_editing() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	line := '{"jsonrpc":"2.0","id":1,"method":"component.set","params":{"entity":${id},"component":"Transform","field":"x","value":7}}'
	_ = srv.handle(line) or { panic('no response') }
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 7
	// The shown value comes from the world: the drag starts at 7, not at 1.
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') > 7
}

// The shown value during a long drag (every frame) never leaves the range; the world value is clamped too.
fn test_displayed_value_stays_in_range_during_long_drag() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x0 := r.x + r.w / 2
	y := r.y + r.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y, true))
	mut x := x0
	for _ in 0 .. 40 {
		x += 15
		ins_frame(mut c, mut e, mut srv, ins_down(x, y, false))
		shown := e.inspector_shown(ecs.sprite_id, ins_field_index(&srv, ecs.sprite_id, 'r')) or { panic('no shown value') }
		assert shown >= 0 && shown <= 1, 'shown ${shown}'
		assert ins_field_value(&srv, id, ecs.sprite_id, 'r') <= 1
	}
	assert e.inspector_shown(ecs.sprite_id, ins_field_index(&srv, ecs.sprite_id, 'r')) or { panic('none') } == 1
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 1
}

// Range error: the field stays in edit mode, the typed text is kept, the error is visible; Esc drops the edit and the error.
fn test_rejected_value_stays_in_edit() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	ri := ins_field_index(&srv, ecs.sprite_id, 'r')
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	assert c.keyboard_captured(), 'a rejected value must keep the field in edit mode'
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == 'Sprite.r must be in [0, 1]'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .escape))
	assert !c.keyboard_captured(), 'Esc must leave the edit'
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == '', 'Esc must clear the error'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
}

// Agent load in the middle of an Inspector drag: the field group drops and nothing is written to the new world (with its own helpers).
fn ins_scene_file(tag string) string {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_${tag}_${os.getpid()}.vscene'
	mut writer := ins_server()
	writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":5},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()
	return path
}

fn test_agent_load_during_inspector_drag_drops_drag() {
	path := ins_scene_file('inspector')
	defer {
		os.rm(path) or {}
	}
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_ = ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	px := r.x + r.w / 2
	py := r.y + r.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(px, py))
	ins_frame(mut c, mut e, mut srv, ins_down(px, py, true))
	ins_frame(mut c, mut e, mut srv, ins_down(px + 30, py, false))
	assert e.ins.grouping, 'the field drag group must be open'
	resp := srv.handle('{"jsonrpc":"2.0","id":3,"method":"scene.load","params":{"path":"${path}"}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp), resp
	ins_frame(mut c, mut e, mut srv, ins_down(px + 50, py, false))
	assert !e.ins.grouping && e.sv.mode == .idle, 'the group must close after the load'
	sp := srv.world().store(ecs.sprite_id)
	assert sp.len() > 0, 'the new world must have a sprite'
	id := srv.world().entities().handle_at(sp.index_at(0)) or { panic('no id') }
	x0 := ins_field_value(&srv, u64(id), ecs.transform_id, 'x')
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_down(px + 80, py, false))
	ins_frame(mut c, mut e, mut srv, ins_up(px + 80, py))
	assert ins_field_value(&srv, u64(id), ecs.transform_id, 'x') == x0, 'the new world field must not change'
	assert ins_undo_count(&srv) == undo0, 'no extra undo step may be created'
	assert !e.note_text().contains('undo'), 'spurious notice: ${e.note_text()}'
}

// Health: all five field types; hp 0..100.
const ins_health_def = '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"},{"name":"target","type":"entity"},{"name":"kind","type":"symbol"}]}}'

// Defines Health, spawns an entity with all of its fields and selects it; returns (id, Health component id).
fn ins_health_setup(mut c ui.Context, mut e Editor, mut srv protocol.Server) (u64, u16) {
	srv.handle(ins_health_def) or { panic('no response') }
	comp := srv.registry().find('Health') or { panic('no Health') }
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Sprite":{"size":4},"Health":{"hp":75,"armor":3,"alive":true,"target":null,"kind":7}}}}') or {
		panic('no response')
	}
	id := u64(protocol.response_entity(resp) or { panic('no id') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return id, comp
}

fn ins_get_health(mut srv protocol.Server, id u64, field string) string {
	resp := srv.handle('{"jsonrpc":"2.0","id":9,"method":"entity.get","params":{"entity":${id}}}') or {
		panic('no response')
	}
	i := resp.index('"${field}":') or { panic('no field: ${resp}') }
	rest := resp[i + field.len + 3..]
	return rest.all_before(',').all_before('}')
}

fn test_inspector_shows_all_field_types() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_, comp := ins_health_setup(mut c, mut e, mut srv)
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'hp')) or { -1 } == 75
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'armor')) or { -1 } == 3
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'alive')) or { -1 } == 1
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'target')) or { '' } == 'none'
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'kind')) or { '' } == '7'
	assert e.inspector_rect(&c, hit_bool, comp, ins_field_index(&srv, comp, 'alive')) or { ui.Rect{} }.h > 0
}

fn test_inspector_edits_i32_and_bool() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id, comp := ins_health_setup(mut c, mut e, mut srv)
	// armor: type 12, Enter.
	r := ins_field_rect(&e, &c, &srv, comp, 'armor')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '12'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_get_health(mut srv, id, 'armor') == '12'
	assert ins_undo_count(&srv) == undo0 + 1
	// alive: a click makes it false; a single undo step.
	b := e.inspector_rect(&c, hit_bool, comp, ins_field_index(&srv, comp, 'alive')) or { panic('no box') }
	ins_click(mut c, mut e, mut srv, b.x + 4, b.y + b.h / 2)
	assert ins_get_health(mut srv, id, 'alive') == 'false'
	assert ins_undo_count(&srv) == undo0 + 2
	srv.history_undo() or { panic(err) }
	assert ins_get_health(mut srv, id, 'alive') == 'true'
}

// A read-only entity/symbol row, same box as a read-only number field: control_h height.
fn test_text_rows_are_boxed_like_readonly_fields() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id, comp := ins_health_setup(mut c, mut e, mut srv)
	meter := ins_add_meter(mut c, mut e, mut srv, id)
	t := e.inspector_rect(&c, hit_text, comp, ins_field_index(&srv, comp, 'target')) or { panic('no box') }
	k := e.inspector_rect(&c, hit_text, comp, ins_field_index(&srv, comp, 'kind')) or { panic('no box') }
	px := ins_field_rect(&e, &c, &srv, meter, 'level')
	py := ins_field_rect(&e, &c, &srv, meter, 'peak')
	assert k.y - t.y == py.y - px.y // same row rhythm
	assert t.h == ui.control_h && k.h == ui.control_h
	assert t.x == px.x && t.w == px.w
}

// Component with 16 entity fields + Health's entity/symbol fields: more than 16 text lines are also shown.
fn test_many_text_fields_all_shown() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	mut fields := []string{}
	for i in 0 .. 16 {
		fields << '{"name":"e${i}","type":"entity"}'
	}
	srv.handle('{"jsonrpc":"2.0","id":3,"method":"component.define","params":{"name":"Many","fields":[${fields.join(',')}]}}') or {
		panic('no response')
	}
	srv.handle(ins_health_def) or { panic('no response') }
	many := srv.registry().find('Many') or { panic('no Many') }
	comp := srv.registry().find('Health') or { panic('no Health') }
	mut ents := []string{}
	for i in 0 .. 16 {
		ents << '"e${i}":null'
	}
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Many":{${ents.join(',')}},"Health":{"kind":9}}}}') or {
		panic('no response')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('no id') }))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	for i in 0 .. 16 {
		assert e.inspector_text(many, u16(i)) or { 'MISSING' } == 'none', 'e${i}'
	}
	msg := e.inspector_text(comp, ins_field_index(&srv, comp, 'target')) or { 'MISSING' }
	assert msg == 'none', msg // an unset entity field is null
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'kind')) or { 'MISSING' } == '9'
}

// Unranged i32: a typed value outside the i32 range is not clamped silently; it is rejected like a ranged field, and no
// request is sent.
fn test_unranged_i32_out_of_range_rejected() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id, comp := ins_health_setup(mut c, mut e, mut srv)
	fi := ins_field_index(&srv, comp, 'armor')
	r := ins_field_rect(&e, &c, &srv, comp, 'armor')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '3000000000'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert ins_get_health(mut srv, id, 'armor') == '3'
	assert ins_undo_count(&srv) == undo0
	msg := e.ins.err_text(ecs.EntityID(id), comp, fi)
	assert msg == 'Health.armor must be in [-2147483648, 2147483647]', msg
}

// Read-only bool: a click does not change the value, sends no request, and the box does not flip even for one frame.
fn test_readonly_bool_ignores_clicks() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Lock","fields":[{"name":"locked","type":"bool","readonly":true}]}}') or {
		panic('no response')
	}
	comp := srv.registry().find('Lock') or { panic('no Lock') }
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Lock":{}}}}') or {
		panic('no response')
	}
	id := u64(protocol.response_entity(resp) or { panic('no id') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	b := e.inspector_rect(&c, hit_bool, comp, 0) or { panic('no box') }
	undo0 := ins_undo_count(&srv)
	x := b.x + 4
	y := b.y + b.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x, y, true))
	assert e.inspector_shown(comp, 0) or { -1 } == 0
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
	assert e.inspector_shown(comp, 0) or { -1 } == 0
	assert (srv.world().get_field(ecs.EntityID(id), comp, 0) or { 99 }) == 0
	assert ins_undo_count(&srv) == undo0
}

// Ctrl+D while a number field is dragged is ignored: the copy would share the drag's undo step.
fn test_ctrl_d_during_field_drag_is_ignored() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x0 := r.x + r.w / 2
	y0 := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y0))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y0, true))
	ins_frame(mut c, mut e, mut srv, ins_down(x0 + 20, y0, false))
	mut dup := ins_down(x0 + 20, y0, false)
	dup.ctrl = true
	dup.keys[0] = .d
	dup.key_count = 1
	ins_frame(mut c, mut e, mut srv, dup)
	ins_frame(mut c, mut e, mut srv, ins_down(x0 + 40, y0, false))
	ins_frame(mut c, mut e, mut srv, ins_up(x0 + 40, y0))
	assert srv.world().alive_count() == 1
	assert ins_undo_count(&srv) == undo0 + 1
	srv.history_undo() or { panic(err) }
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
}

// A tap (press and release in one frame) on Duplicate while a value is being typed: the value is committed first, then copied.
fn test_duplicate_tap_keeps_typed_value() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2.5'))
	b := c.last_rect('Duplicate') or { panic('no Duplicate button') }
	bx := b.x + b.w / 2
	by := b.y + b.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(bx, by))
	mut tap := ins_down(bx, by, true)
	tap.released[0] = true
	ins_frame(mut c, mut e, mut srv, tap)
	assert srv.world().alive_count() == 2
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 2.5
	assert ins_field_value(&srv, 1, ecs.transform_id, 'x') == 2.5
}

// Delete while a number field is dragged: the drag closes first, so undo brings the entity back without undoing the drag.
fn test_delete_during_field_drag_is_its_own_undo_step() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x0 := r.x + r.w / 2
	y0 := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y0))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y0, true))
	ins_frame(mut c, mut e, mut srv, ins_down(x0 + 40, y0, false))
	mut del := ins_down(x0 + 40, y0, false)
	del.keys[0] = .delete
	del.key_count = 1
	ins_frame(mut c, mut e, mut srv, del)
	ins_frame(mut c, mut e, mut srv, ins_up(x0 + 40, y0))
	assert srv.world().alive_count() == 0
	assert ins_undo_count(&srv) == undo0 + 2
	srv.history_undo() or { panic(err) }
	assert srv.world().alive_count() == 1
	st := srv.world().store(ecs.transform_id)
	fx := ins_field_index(&srv, ecs.transform_id, 'x')
	assert unsafe { st.column_f32(fx)[0] } > 1
}

// An entity with many components is taller than the panel: the wheel brings "Add component" into view.
fn test_inspector_scrolls_to_add_component() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	e.right_w = 240 // narrow panel: every field is on its own row
	for comp in ['Body', 'Dynamics', 'Collider', 'Wall'] {
		srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.add","params":{"entity":${id},"component":"${comp}"}}') or {
			panic('no response')
		}
	}
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	panel := c.last_rect('ins_body') or { panic('no panel') }
	before := e.inspector_rect(&c, hit_add, 0, 0) or { panic('no add button') }
	assert before.y + before.h > panel.y + panel.h
	f := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	for _ in 0 .. 20 {
		mut inp := ins_hover(f.x + 4, f.y + 4)
		inp.wheel_y = -1
		ins_frame(mut c, mut e, mut srv, inp)
	}
	after := e.inspector_rect(&c, hit_add, 0, 0) or { panic('no add button') }
	assert after.y >= panel.y && after.y + after.h <= panel.y + panel.h
}

// Meter: a script component with two read-only f32 fields; added to the entity.
fn ins_add_meter(mut c ui.Context, mut e Editor, mut srv protocol.Server, id u64) u16 {
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Meter","fields":[{"name":"level","type":"f32","readonly":true},{"name":"peak","type":"f32","readonly":true}]}}') or {
		panic('no response')
	}
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.add","params":{"entity":${id},"component":"Meter"}}') or {
		panic('no response')
	}
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return srv.registry().find('Meter') or { panic('no Meter') }
}

// x/y pairs and r g b share a row in a wide panel and are split in a narrow one.
fn test_vector_and_color_fields_share_a_row() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ins_setup(mut c, mut e, mut srv)
	x := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	y := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'y')
	assert x.y == y.y && x.w == y.w && y.x > x.x + x.w
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	g := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'g')
	b := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'b')
	assert r.y == g.y && g.y == b.y && r.w == g.w && g.w == b.w
	size := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'size')
	assert ins_near(b.x + b.w, size.x + size.w) && ins_near(y.x + y.w, size.x + size.w)
	e.right_w = 240
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	nx := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	ny := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'y')
	assert ny.y > nx.y && nx.x == ny.x
}

fn ins_near(a f32, b f32) bool {
	return a - b < 0.6 && b - a < 0.6
}

fn test_group_len_and_pair_label() {
	f := fn (name string) ecs.FieldSchema {
		return ecs.FieldSchema{ name: name, typ: .f32_ }
	}
	assert group_len([f('x'), f('y')], 0) == 2
	assert group_len([f('dir_x'), f('dir_y')], 0) == 2
	assert group_len([f('dir_x'), f('pos_y')], 0) == 1
	assert group_len([f('max'), f('try')], 0) == 1
	assert group_len([f('x'), ecs.FieldSchema{ name: 'y', typ: .i32_ }], 0) == 1
	assert group_len([f('x'), ecs.FieldSchema{ name: 'y', typ: .f32_, unit: 'm' }], 0) == 1
	assert group_len([f('r'), f('g'), f('b')], 0) == 3
	assert group_len([f('r'), f('g')], 0) == 1
	assert group_len([f('x')], 0) == 1
	assert pair_label(ecs.body_id, 'vx') == 'Velocity'
	assert pair_label(200, 'dir_x') == 'dir'
	assert pair_label(200, 'x') == 'x, y'
}

fn test_color_channel_bytes() {
	assert channel(0) == 0
	assert channel(1) == 255
	assert channel(7) == 255
	assert channel(-1) == 0
	assert channel(0.5) == 128
	assert channel(f32(math.nan())) == 0
}
