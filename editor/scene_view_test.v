module editor

import ecs
import protocol
import sim
import ui

// Scene view tests: real Server + Context; virtual mouse/keyboard frames (no GL).
fn sv_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn sv_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

// Entity with Transform + Sprite; the id is read from the response.
fn sv_spawn(mut srv protocol.Server, x f32, y f32, size f32) u64 {
	line := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":${x},"y":${y}},"Sprite":{"size":${size}}}}}'
	resp := srv.handle(line) or { panic('no response') }
	id := protocol.response_entity(resp) or { panic('no entity id: ${resp}') }
	return u64(id)
}

fn sv_sel(e &Editor) u64 {
	id := e.sv.sel or { return 0 }
	return u64(id)
}

fn sv_x(srv &protocol.Server, id u64) f32 {
	tx := srv.registry().component(ecs.transform_id) or { panic('no Transform') }
	fx := tx.field_index('x') or { panic('no x') }
	st := srv.world().store(ecs.transform_id)
	row := st.row_of(ecs.EntityID(id).index()) or { panic('no row') }
	return unsafe { st.column_f32(fx)[row] }
}

// Two idle frames: the scene rectangle is read from the previous frame's layout.
fn sv_warm(mut c ui.Context, mut e Editor, mut srv protocol.Server) ui.Rect {
	sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return fr.scene
}

// The mouse hovers over it (one frame), presses (one frame).
fn sv_press(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32, space bool) {
	sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y, space: space })
	mut down := ui.Input{ mouse_x: x, mouse_y: y, space: space }
	down.down[0] = true
	down.pressed[0] = true
	sv_frame(mut c, mut e, mut srv, down)
}

// Held mouse with a move frame (Esc optional).
fn sv_drag(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32, esc bool) {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.down[0] = true
	if esc {
		inp.keys[0] = .escape
		inp.key_count = 1
	}
	sv_frame(mut c, mut e, mut srv, inp)
}

fn sv_release(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.released[0] = true
	sv_frame(mut c, mut e, mut srv, inp)
}

// Click: hover, press, release.
fn sv_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	sv_press(mut c, mut e, mut srv, x, y, false)
	sv_release(mut c, mut e, mut srv, x, y)
}

// Screen position of a world point, from the camera and the scene rectangle.
fn sv_at(e &Editor, r ui.Rect, x f32, y f32) (f32, f32) {
	return e.cam.world_to_screen(r, x, y)
}

fn test_pick_topmost_sprite() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_ = sv_spawn(mut srv, 0, 0, 4)
	top := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == top, 'the top drawn (last in row order) must be selected: ${sv_sel(&e)}'
}

fn test_click_empty_clears_selection() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id
	ex, ey := sv_at(&e, r, 5, 5)
	sv_click(mut c, mut e, mut srv, ex, ey)
	assert sv_sel(&e) == 0, 'a click on empty space clears the selection'
}

// The gizmo x arm is dragged while held: a single undo step, value = start + world delta.
fn test_gizmo_drag_is_one_undo_step() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id

	k := r.h / e.cam.view_h
	gx := sx + 30
	gy := sy
	u0, _ := srv.history_lens()
	sv_press(mut c, mut e, mut srv, gx, gy, false)
	sv_drag(mut c, mut e, mut srv, gx + 20, gy, false)
	sv_drag(mut c, mut e, mut srv, gx + 40, gy, false)
	sv_release(mut c, mut e, mut srv, gx + 40, gy)
	want := 40 / k
	assert sv_close(sv_x(&srv, id), want), 'x = start + world delta: ${sv_x(&srv, id)} ≠ ${want}'
	u1, _ := srv.history_lens()
	assert u1 == u0 + 1, 'the drag is a single undo step: ${u0} → ${u1}'
	_ = srv.history_undo() or { panic(err) }
	assert sv_close(sv_x(&srv, id), 0), 'a single undo returns to the start: ${sv_x(&srv, id)}'
}

// Esc while dragging: the value returns to the start, the undo stack does not change.
fn test_gizmo_drag_escape_cancels() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)

	u0, r0 := srv.history_lens()
	gx := sx + 30
	gy := sy
	sv_press(mut c, mut e, mut srv, gx, gy, false)
	sv_drag(mut c, mut e, mut srv, gx + 30, gy, false)
	assert sv_x(&srv, id) > 0, 'the value changes during the drag'
	sv_drag(mut c, mut e, mut srv, gx + 50, gy, true)
	assert sv_close(sv_x(&srv, id), 0), 'Esc returns the value to the start: ${sv_x(&srv, id)}'
	sv_release(mut c, mut e, mut srv, gx + 50, gy)
	assert sv_close(sv_x(&srv, id), 0), 'a release after the cancel does not change the value'
	u1, r1 := srv.history_lens()
	assert u1 == u0 && r1 == r0, 'cancel does not change the stacks: ${u0},${r0} → ${u1},${r1}'
}

// Holding Space while dragging with the left button pans: the camera moves, the entity is not selected.
fn test_space_drag_pans_not_selects() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	k := r.h / e.cam.view_h
	sv_press(mut c, mut e, mut srv, sx, sy, true)
	mut mv := ui.Input{ mouse_x: sx + 40, mouse_y: sy, space: true }
	mv.down[0] = true
	sv_frame(mut c, mut e, mut srv, mv)
	sv_release(mut c, mut e, mut srv, sx + 40, sy)
	assert sv_sel(&e) == 0, 'Space + drag does not select'
	assert sv_close(e.cam.cx, -40 / k), 'the camera moves opposite to the mouse: ${e.cam.cx}'
	assert sv_close(sv_x(&srv, id), 0), 'pan does not move the entity'
}

// Entity near the scene's right edge: the gizmo arm extends outside the scene, but the visible part stays inside the scene.
fn test_overlays_stay_in_scene_rect() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	r := sv_warm(mut c, mut e, mut srv)
	k := r.h / e.cam.view_h
	// The origin is 20 px inside the right edge; the 64 px arm extends beyond the edge.
	id := sv_spawn(mut srv, f32((r.w / 2 - 20) / k), 0, 4)
	sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	sx, sy := sv_at(&e, r, f32((r.w / 2 - 20) / k), 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id
	sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	sel_t := c.last_rect('sel_t') or { panic('no selection frame drawn') }
	assert sel_t.x >= r.x && sel_t.x + sel_t.w <= r.x + r.w + 1e-3
	for label in ['sel_t', 'sel_b', 'sel_l', 'sel_r', 'gz_x', 'gz_y', 'gz_c'] {
		if rr := c.last_rect(label) {
			assert rr.x >= r.x - 1e-3 && rr.x + rr.w <= r.x + r.w + 1e-3, '${label} horizontal overflow: ${rr}'
			assert rr.y >= r.y - 1e-3 && rr.y + rr.h <= r.y + r.h + 1e-3, '${label} vertical overflow: ${rr}'
		}
	}
}

fn sv_close(a f32, b f32) bool {
	d := if a > b { a - b } else { b - a }
	return d < 1e-3
}

// Small history region: a staging area of 4 commands; a long drag overflows the group.
fn sv_server_small() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024, history_capacity: 4, history_groups: 8 }) or {
		panic(err)
	}
}

// On an overflowing group, Esc cancellation is rejected: the value must stay at the start (not silently committed), and a notice must be visible.
fn test_esc_overflow_restores_value_and_notes() {
	mut srv := sv_server_small()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id

	u0, r0 := srv.history_lens()
	gx := sx + 30
	gy := sy
	sv_press(mut c, mut e, mut srv, gx, gy, false)
	for k in 1 .. 13 {
		sv_drag(mut c, mut e, mut srv, gx + f32(k) * 5, gy, false)
	}
	assert sv_x(&srv, id) > 0, 'the value must have changed before the overflow'
	sv_drag(mut c, mut e, mut srv, gx + 70, gy, true)
	assert sv_close(sv_x(&srv, id), 0), 'Esc writes the start value even on overflow: ${sv_x(&srv, id)}'
	sv_release(mut c, mut e, mut srv, gx + 70, gy)
	assert sv_close(sv_x(&srv, id), 0), 'after the release the value stays at the start'
	u1, r1 := srv.history_lens()
	assert u1 == u0 && r1 == r0, 'the overflowing group does not enter the stack: ${u0},${r0} → ${u1},${r1}'
	assert e.note_text().contains('undo history is full'), 'notice: ${e.note_text()}'
}

// Selected entity: middle square 10 px, end handles 8 px, axis line 2 px; the selection frame has outer halo edges.
fn test_gizmo_handles_drawn() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	r := sv_warm(mut c, mut e, mut srv)
	id := sv_spawn(mut srv, 0, 0, 4)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id
	sv_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	mid := c.last_rect('gz_c') or { panic('middle handle not drawn') }
	assert mid.w == 10 && mid.h == 10, 'middle square 10 px: ${mid}'
	xt := c.last_rect('gz_x_tip') or { panic('no X end handle') }
	assert xt.w == 8 && xt.h == 8, 'X end handle 8 px: ${xt}'
	yt := c.last_rect('gz_y_tip') or { panic('no Y end handle') }
	assert yt.w == 8 && yt.h == 8, 'Y end handle 8 px: ${yt}'
	xv := c.last_rect('gz_x_vis') or { panic('no X axis') }
	assert xv.h == 2, 'axis line 2 px: ${xv}'
	yv := c.last_rect('gz_y_vis') or { panic('no Y axis') }
	assert yv.w == 2, 'axis line 2 px: ${yv}'
	halo := c.last_rect('sel_h_t') or { panic('no selection halo edge') }
	sel := c.last_rect('sel_t') or { panic('no selection frame') }
	assert halo.y == sel.y + 1, 'halo must be 1 px inside the accent ring: ${halo} ${sel}'
}

// Tall rectangle (size 1, h 4): a click at the top of the box (y + 1.5) selects it; without h it would be treated as a square and missed.
fn test_pick_uses_rect_height() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":1,"h":4}}}}') or {
		panic('no response')
	}
	id := u64(protocol.response_entity(resp) or { panic('no entity id') })
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 1.5)
	sv_click(mut c, mut e, mut srv, sx, sy)
	assert sv_sel(&e) == id, 'the h=4 rectangle must be selected at point y=1.5: ${sv_sel(&e)}'
}

// Ctrl+D while dragging is ignored: the copy would join the drag's undo group and take over the rest of the move.
fn test_ctrl_d_during_gizmo_drag_is_ignored() {
	mut srv := sv_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := sv_spawn(mut srv, 0, 0, 4)
	r := sv_warm(mut c, mut e, mut srv)
	sx, sy := sv_at(&e, r, 0, 0)
	sv_click(mut c, mut e, mut srv, sx, sy)
	k := r.h / e.cam.view_h
	gx := sx + 30
	u0, _ := srv.history_lens()
	sv_press(mut c, mut e, mut srv, gx, sy, false)
	sv_drag(mut c, mut e, mut srv, gx + 20, sy, false)
	mut inp := ui.Input{ mouse_x: gx + 20, mouse_y: sy, ctrl: true }
	inp.down[0] = true
	inp.keys[0] = .d
	inp.key_count = 1
	sv_frame(mut c, mut e, mut srv, inp)
	sv_drag(mut c, mut e, mut srv, gx + 40, sy, false)
	sv_release(mut c, mut e, mut srv, gx + 40, sy)
	assert srv.world().alive_count() == 1
	assert sv_sel(&e) == id
	assert sv_close(sv_x(&srv, id), 40 / k)
	u1, _ := srv.history_lens()
	assert u1 == u0 + 1
}
