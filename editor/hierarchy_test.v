module editor

import ecs
import protocol
import sim
import ui

// Hierarchy tests: real Server + Context; virtual mouse/keyboard frames (no GL).
fn hier_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 2048, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn hier_handle(mut srv protocol.Server, line string) string {
	return srv.handle(line) or { panic('no response') }
}

fn hier_field(srv &protocol.Server, comp u16, id u64, name string) f32 {
	sc := srv.registry().component(comp) or { panic('no component') }
	fi := sc.field_index(name) or { panic('no field') }
	st := srv.world().store(comp)
	row := st.row_of(ecs.EntityID(id).index()) or { panic('no row') }
	return unsafe { st.column_f32(fi)[row] }
}

fn test_hierarchy_lists_live_entities() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	mut ids := []u64{}
	for _ in 0 .. 6 {
		ids << hier_spawn(mut srv, 0, 0, 1)
	}
	// Gapped world: 1 and 3 are deleted; 2 gets Body.
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"entity.despawn","params":{"entity":${ids[1]}}}')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"entity.despawn","params":{"entity":${ids[3]}}}')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"component.add","params":{"entity":${ids[2]},"component":"Body"}}')
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.hier.nrows == 4
	assert e.hier.label(0) == '#0'
	assert e.hier.label(1) == '#2'
	assert e.hier.label(2) == '#4'
	assert e.hier.label(3) == '#5'
	// The last component in registry order: Body comes before Sprite.
	assert e.hier.comp(0) == 'Sprite'
	assert e.hier.comp(1) == 'Sprite'
}

// The row names the most specific component: each one added later in registry order takes over.
fn test_hierarchy_names_last_component() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := hier_spawn(mut srv, 0, 0, 1)
	for comp in ['Dynamics', 'Collider', 'Wall'] {
		hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"component.add","params":{"entity":${id},"component":"${comp}"}}')
		hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
		assert e.hier.comp(0) == comp
	}
}

fn test_plus_spawns_at_camera_and_selects() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	e.cam.cx = 5
	e.cam.cy = -3
	e.cam.view_h = 60
	hier_warm(mut c, mut e, mut srv)
	// Add button: at the right end of the header row (left panel width minus padding); the header is under the toolbar (40), at 40..80.
	hier_click(mut c, mut e, mut srv, e.left_w - ui.space_3 - ui.control_h / 2, ui.toolbar_h + ui.toolbar_h / 2)
	assert srv.world().alive_count() == 1
	has, id := e.sv.selected()
	assert has
	assert e.hier.nrows == 1
	assert e.hier.ids[0] == id
	raw := u64(id)
	assert hier_field(&srv, ecs.transform_id, raw, 'x') == f32(5)
	assert hier_field(&srv, ecs.transform_id, raw, 'y') == f32(-3)
	assert hier_field(&srv, ecs.sprite_id, raw, 'size') == f32(3)
	assert hier_field(&srv, ecs.sprite_id, raw, 'r') == f32(0.8)
	assert hier_field(&srv, ecs.sprite_id, raw, 'g') == f32(0.8)
	assert hier_field(&srv, ecs.sprite_id, raw, 'b') == f32(0.85)
}

fn test_delete_despawns_selected() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := hier_spawn(mut srv, 0, 0, 1)
	hier_warm(mut c, mut e, mut srv)
	e.sv.sel = ecs.EntityID(id)
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1 }
	inp.keys[0] = .delete
	inp.key_count = 1
	hier_frame(mut c, mut e, mut srv, inp)
	assert !srv.world().is_alive(ecs.EntityID(id))
	assert e.sv.sel == none
}

fn test_agent_despawn_clears_selection() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := hier_spawn(mut srv, 0, 0, 1)
	hier_warm(mut c, mut e, mut srv)
	e.sv.sel = ecs.EntityID(id)
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"entity.despawn","params":{"entity":${id}}}')
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.sv.sel == none
	assert e.hier.nrows == 0
}

fn test_selecting_in_scene_reveals_row() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	for _ in 0 .. 59 {
		hier_spawn(mut srv, 1000, 1000, 4)
	}
	last := hier_spawn(mut srv, 0, 0, 4)
	scene := hier_warm(mut c, mut e, mut srv)
	sx, sy := e.cam.world_to_screen(scene, 0, 0)
	hier_click(mut c, mut e, mut srv, sx, sy)
	assert hier_sel(&e) == last
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	// At the start the visible window is ~33 rows (row 59 is outside): a row enters the list only with reveal.
	assert e.hier.first <= 59
	assert 59 < e.hier.first + e.hier.nrows
}

fn hier_spawn(mut srv protocol.Server, x f32, y f32, size f32) u64 {
	line := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":${x},"y":${y}},"Sprite":{"size":${size}}}}}'
	resp := srv.handle(line) or { panic('no response') }
	id := protocol.response_entity(resp) or { panic('no entity id') }
	return u64(id)
}

fn hier_sel(e &Editor) u64 {
	id := e.sv.sel or { return 0 }
	return u64(id)
}

fn hier_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

// Two empty frames: the scene rectangle is read from the previous frame's layout.
fn hier_warm(mut c ui.Context, mut e Editor, mut srv protocol.Server) ui.Rect {
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return fr.scene
}

// Click: hover, press, release.
fn hier_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	hier_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	hier_frame(mut c, mut e, mut srv, up)
}

// A component defined at runtime is named too; a name longer than the buffer is cut, not overrun.
fn test_component_name_after_define() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	hier_spawn(mut srv, 0, 0, 1)
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32"}]}}')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{},"Health":{"hp":5}}}}')
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.hier.comp(1) == 'Health'
	long := 'L'.repeat(60)
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":3,"method":"component.define","params":{"name":"${long}","fields":[{"name":"v","type":"f32"}]}}')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":4,"method":"component.add","params":{"entity":0,"component":"${long}"}}')
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.hier.comp(0) == 'L'.repeat(hier_comp_cap)
}

fn hier_ctrl_d() ui.Input {
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1, ctrl: true }
	inp.keys[0] = .d
	inp.key_count = 1
	return inp
}

fn test_hierarchy_duplicate_button_and_ctrl_d() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	hier_spawn(mut srv, 0, 0, 1)
	id := hier_spawn(mut srv, 3, 4, 2)
	// A long component name must not push the buttons out of a narrow panel.
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"AVeryLongComponentNameForThisRow","fields":[{"name":"v","type":"f32"}]}}')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"component.add","params":{"entity":${id},"component":"AVeryLongComponentNameForThisRow"}}')
	e.left_w = 160
	hier_warm(mut c, mut e, mut srv)
	// With no selection there is no button, and Ctrl+D does nothing.
	assert c.last_rect('Duplicate') == none
	hier_frame(mut c, mut e, mut srv, hier_ctrl_d())
	assert srv.world().alive_count() == 2
	e.sv.sel = ecs.EntityID(id)
	hier_warm(mut c, mut e, mut srv)
	// The button is on the selected row, at its right end.
	row := c.last_rect('#1') or { panic('no row') }
	b := c.last_rect('Duplicate') or { panic('no Duplicate button') }
	assert b.y == row.y && b.h == row.h
	del := c.last_rect('Delete') or { panic('no Delete button') }
	assert b.x > row.x + row.w / 2 && del.x > b.x && del.x + del.w <= row.x + row.w - ui.space_1 + 0.01
	hier_click(mut c, mut e, mut srv, b.x + b.w / 2, b.y + b.h / 2)
	assert srv.world().alive_count() == 3
	n1 := hier_sel(&e)
	assert n1 == 2
	assert hier_field(&srv, ecs.transform_id, n1, 'x') == f32(3)
	assert hier_field(&srv, ecs.sprite_id, n1, 'size') == f32(2)
	// The button moved to the copy's row.
	hier_warm(mut c, mut e, mut srv)
	row2 := c.last_rect('#2') or { panic('no row') }
	b2 := c.last_rect('Duplicate') or { panic('no Duplicate button') }
	assert b2.y == row2.y
	// Ctrl+D: one more duplicate, of the selected copy.
	hier_frame(mut c, mut e, mut srv, hier_ctrl_d())
	assert srv.world().alive_count() == 4
	assert hier_sel(&e) == 3
	// D without Ctrl does nothing.
	mut plain := hier_ctrl_d()
	plain.ctrl = false
	hier_frame(mut c, mut e, mut srv, plain)
	assert srv.world().alive_count() == 4
}

fn test_delete_button_on_selected_row() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	hier_spawn(mut srv, 0, 0, 1)
	id := hier_spawn(mut srv, 3, 4, 2)
	e.sv.sel = ecs.EntityID(id)
	hier_warm(mut c, mut e, mut srv)
	row := c.last_rect('#1') or { panic('no row') }
	dup := c.last_rect('Duplicate') or { panic('no Duplicate button') }
	del := c.last_rect('Delete') or { panic('no Delete button') }
	assert del.y == row.y && dup.y == row.y
	assert del.x >= dup.x + dup.w && del.x + del.w <= row.x + row.w
	hier_click(mut c, mut e, mut srv, del.x + del.w / 2, del.y + del.h / 2)
	assert srv.world().alive_count() == 1
	assert !srv.world().is_alive(ecs.EntityID(id))
	assert e.sv.sel == none
	srv.history_undo() or { panic(err) }
	assert srv.world().alive_count() == 2
}

// The first click selects the row and its buttons appear under the pointer: the second click of a double-click must not hit them.
fn test_double_click_on_row_end_only_selects() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := hier_spawn(mut srv, 0, 0, 1)
	other := hier_spawn(mut srv, 3, 4, 2)
	e.sv.sel = ecs.EntityID(other)
	hier_warm(mut c, mut e, mut srv)
	row := c.last_rect('#0') or { panic('no row') }
	for name in ['Duplicate', 'Delete'] {
		e.sv.sel = ecs.EntityID(other)
		hier_warm(mut c, mut e, mut srv)
		b := c.last_rect(name) or { panic('no ${name} button') }
		x := b.x + b.w / 2
		y := row.y + row.h / 2
		hier_click_at(mut c, mut e, mut srv, x, y, 10_000)
		hier_click_at(mut c, mut e, mut srv, x, y, 10_200)
		assert srv.world().alive_count() == 2, name
		assert hier_sel(&e) == id, name
	}
	// A later, separate click works.
	d := c.last_rect('Delete') or { panic('no Delete button') }
	hier_click_at(mut c, mut e, mut srv, d.x + d.w / 2, d.y + d.h / 2, 12_000)
	assert !srv.world().is_alive(ecs.EntityID(id))
}

fn hier_click_at(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32, ms f64) {
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y, time_ms: ms })
	mut down := ui.Input{ mouse_x: x, mouse_y: y, time_ms: ms + 16 }
	down.down[0] = true
	down.pressed[0] = true
	hier_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y, time_ms: ms + 32 }
	up.released[0] = true
	hier_frame(mut c, mut e, mut srv, up)
}

// Number of glyphs drawn inside r.
fn hier_glyphs_in(l &ui.DrawList, r ui.Rect) int {
	mut n := 0
	for i in 0 .. l.len() {
		cmd := l.at(i)
		if cmd.kind == u32(ui.DrawKind.glyph) && cmd.x >= r.x && cmd.x < r.x + r.w && cmd.y >= r.y && cmd.y < r.y + r.h {
			n++
		}
	}
	return n
}

// An empty scene says what to do, in the list and in the scene area; the texts go away with the first entity.
fn test_empty_scene_shows_hint() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	idle := ui.Input{ mouse_x: -1, mouse_y: -1 }
	hier_frame(mut c, mut e, mut srv, idle)
	c.begin(idle, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	empty := c.end()
	scene := c.last_rect('scene') or { panic('no scene') }
	assert c.last_rect('hier_none') != none
	assert hier_glyphs_in(empty, scene) > 20
	hier_spawn(mut srv, 0, 0, 1)
	hier_frame(mut c, mut e, mut srv, idle)
	c.begin(idle, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	assert hier_glyphs_in(c.end(), scene) == 0
}

// An entity without a Sprite still has a row, with its component name.
fn test_row_without_sprite() {
	mut srv := hier_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	hier_handle(mut srv, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{}}}}')
	hier_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.hier.nrows == 1
	assert e.hier.comp(0) == 'Transform'
}
