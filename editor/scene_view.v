module editor

import ecs
import math
import protocol
import ui

// Scene view (M4c Task 6): click to select, move gizmo, Space/middle-button pan, wheel zoom.
// Writes to the world happen only through component.set requests (handle_from, .editor); a gizmo drag is a single undo group.

// Gizmo and selection measures (logical px): arm length, visible thickness, hit band, center square, frame.
const gizmo_len = f32(64)
const gizmo_thick = f32(2)
const gizmo_band = f32(10)
const gizmo_center = f32(10)
const gizmo_tip = f32(8) // filled square at the axis tip
const outline_w = f32(1)

enum SceneMode {
	idle
	pan
	pending // handle pressed, drag threshold not yet crossed
	move // gizmo drag: undo group open
}

enum Handle {
	center
	arm_x
	arm_y
}

// Indices of the Transform x/y and Sprite size fields, resolved from the registry at init (same fields as render).
struct SceneFields {
	tx    u16
	ty    u16
	sz    u16
	sh    u16
	r     u16
	g     u16
	b     u16
	shape u16
}

// Scene view state: selection and drag (press position, start value, pan start camera).
struct SceneState {
mut:
	fields    SceneFields
	fields_ok bool
	sel       ?ecs.EntityID
	mode    SceneMode
	grab    Handle
	btn     int // pan button: 2 middle, 0 Space + left
	press_x f32
	press_y f32
	start_x f32
	start_y f32
	cam_cx  f32
	cam_cy  f32
}

fn (s &SceneState) selected() (bool, ecs.EntityID) {
	id := s.sel or { return false, ecs.EntityID(0) }
	return true, id
}

fn resolve_scene_fields(reg &ecs.Registry) !SceneFields {
	t := reg.component(ecs.transform_id) or { return error('Transform component is not registered') }
	s := reg.component(ecs.sprite_id) or { return error('Sprite component is not registered') }
	return SceneFields{
		tx:    t.field_index('x') or { return error('Transform.x is missing') }
		ty:    t.field_index('y') or { return error('Transform.y is missing') }
		sz:    s.field_index('size') or { return error('Sprite.size is missing') }
		sh:    s.field_index('h') or { return error('Sprite.h is missing') }
		r:     s.field_index('r') or { return error('Sprite.r is missing') }
		g:     s.field_index('g') or { return error('Sprite.g is missing') }
		b:     s.field_index('b') or { return error('Sprite.b is missing') }
		shape: s.field_index('shape') or { return error('Sprite.shape is missing') }
	}
}

fn in_rect(r ui.Rect, x f32, y f32) bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

// Fits the rectangle into the clip area; a zero rectangle if the intersection is empty.
fn clip_rect(r ui.Rect, clip ui.Rect) ui.Rect {
	x0 := if r.x > clip.x { r.x } else { clip.x }
	y0 := if r.y > clip.y { r.y } else { clip.y }
	x1 := if r.x + r.w < clip.x + clip.w { r.x + r.w } else { clip.x + clip.w }
	y1 := if r.y + r.h < clip.y + clip.h { r.y + r.h } else { clip.y + clip.h }
	if x1 <= x0 || y1 <= y0 {
		return ui.Rect{}
	}
	return ui.Rect{
		x: x0
		y: y0
		w: x1 - x0
		h: y1 - y0
	}
}

// Overlay clipped to the scene area; nothing is drawn if no part of it is visible. If bg is 0, only the hit area.
fn rect_overlay(mut c ui.Context, label string, r ui.Rect, clip ui.Rect, bg ui.Color) {
	vis := clip_rect(r, clip)
	if vis.w <= 0 || vis.h <= 0 {
		return
	}
	c.overlay(label, vis.x, vis.y, ui.Box{
		width:  ui.fixed(vis.w)
		height: ui.fixed(vis.h)
		bg:     bg
	})
	c.close()
}

// Field of an entity (if it is alive and has the component).
fn read_f32(w &ecs.World, e ecs.EntityID, comp u16, field u16) ?f32 {
	if !w.is_alive(e) {
		return none
	}
	st := w.store(comp)
	row := st.row_of(e.index()) or { return none }
	return unsafe { st.column_f32(field)[row] }
}

fn read_pos(w &ecs.World, e ecs.EntityID, f SceneFields) (bool, f32, f32) {
	x := read_f32(w, e, ecs.transform_id, f.tx) or { return false, 0, 0 }
	y := read_f32(w, e, ecs.transform_id, f.ty) or { return false, 0, 0 }
	return true, x, y
}

// The entity with a Sprite that contains the world point: the last sprite in row order (drawn on top).
// The extent matches the quad in render: center ± size/2 (Transform x/y, no interpolation).
// Sprite height: if h is 0, a square (size).
fn sprite_h(size f32, h f32) f32 {
	return if h > 0 { h } else { size }
}

fn pick_sprite(w &ecs.World, f SceneFields, wx f32, wy f32) ?ecs.EntityID {
	sp := w.store(ecs.sprite_id)
	tf := w.store(ecs.transform_id)
	xs := tf.column_f32(f.tx)
	ys := tf.column_f32(f.ty)
	zs := sp.column_f32(f.sz)
	hs := sp.column_f32(f.sh)
	mut hit := ?ecs.EntityID(none)
	for row in 0 .. sp.len() {
		idx := sp.index_at(row)
		trow := tf.row_of(idx) or { continue }
		half := unsafe { zs[row] } / 2
		halfh := sprite_h(unsafe { zs[row] }, unsafe { hs[row] }) / 2
		x := unsafe { xs[trow] }
		y := unsafe { ys[trow] }
		if wx >= x - half && wx < x + half && wy >= y - halfh && wy < y + halfh {
			if id := w.entities().handle_at(idx) {
				hit = id
			}
		}
	}
	return hit
}

// One frame of the scene view. r: the scene rectangle (previous frame); it is zero on the first frame and no work is done.
pub fn (mut e Editor) scene_view(mut c ui.Context, mut srv protocol.Server, r ui.Rect) {
	w := srv.world()
	// If the selected entity died (e.g. on load), the selection is dropped; if it is being dragged, the group closes.
	alive_sel, dead_check := e.sv.selected()
	if alive_sel && !w.is_alive(dead_check) {
		e.sv.sel = none
		e.leave_drag(mut srv)
	}
	// If the scene shrank (or the fields could not be resolved), the drag closes: no open group is left behind.
	if r.w <= 0 || r.h <= 0 || !e.sv.fields_ok {
		e.leave_drag(mut srv)
		return
	}
	// Framing after load: once, in the first frame where the scene rectangle is known.
	if e.fit_pending {
		e.fit_pending = false
		e.frame_all(w, r)
	}
	has_sel, sel_id := e.sv.selected()
	mut has_tf := false
	mut tx := f32(0)
	mut ty := f32(0)
	if has_sel {
		has_tf, tx, ty = read_pos(w, sel_id, e.sv.fields)
	}
	ox, oy := e.cam.world_to_screen(r, tx, ty)

	// Handles: the interaction state is read in this frame; the position comes from the previous frame's hit boxes.
	it_c := if has_tf { c.interact(c.id('gz_c'), false) } else { ui.Interaction{} }
	it_x := if has_tf { c.interact(c.id('gz_x'), false) } else { ui.Interaction{} }
	it_y := if has_tf { c.interact(c.id('gz_y'), false) } else { ui.Interaction{} }

	inp := c.input()
	mx := inp.mouse_x
	my := inp.mouse_y
	// An open reference overlay or dropdown menu consumes scene input (click, wheel, drag).
	blocked := e.pm.ref_open || c.menu_open()
	in_scene := in_rect(r, mx, my) && !blocked
	mut grab := Handle.center
	mut on_handle := false
	if has_tf && inp.pressed[0] && !blocked {
		if it_c.pressed {
			grab = .center
			on_handle = true
		} else if it_x.pressed {
			grab = .arm_x
			on_handle = true
		} else if it_y.pressed {
			grab = .arm_y
			on_handle = true
		}
	}

	// Esc: cancels the drag. The group is undone (not pushed onto the stacks); the value returns to the start.
	// Overflow: cancel cannot undo the group; the start value is written back while the group is still open, then the
	// group closes normally
	// (the overflowing group does not enter the stack). The notice is shown in the status bar: no silent loss.
	mut cancelled := false
	if e.sv.mode == .move && c.shortcut(.escape) {
		e.sv.mode = .idle
		cancelled = true
		srv.history_cancel_group() or {
			e.restore_start(mut srv)
			srv.history_end_group()
			e.set_note('undo history is full; value restored')
		}
	}

	match e.sv.mode {
		.move {
			if !cancelled {
				if inp.down[0] {
					e.move_to(mut srv, r, mx, my)
				} else {
					srv.history_end_group()
					e.sv.mode = .idle
				}
			}
		}
		.pending {
			if !inp.down[0] {
				e.sv.mode = .idle
			} else if math.abs(mx - e.sv.press_x) >= ui.drag_threshold || math.abs(my - e.sv.press_y) >= ui.drag_threshold {
				// Threshold crossed: a single undo group starts; this frame's move also joins the group.
				srv.history_begin_group()
				e.sv.mode = .move
				e.move_to(mut srv, r, mx, my)
			}
		}
		.pan {
			if inp.down[e.sv.btn] {
				e.pan_to(r, mx, my)
			} else {
				e.sv.mode = .idle
			}
		}
		.idle {
			space := inp.space
			if in_scene && (inp.pressed[2] || (inp.pressed[0] && space)) {
				e.sv.mode = .pan
				e.sv.btn = if inp.pressed[2] { 2 } else { 0 }
				e.sv.press_x = mx
				e.sv.press_y = my
				e.sv.cam_cx = e.cam.cx
				e.sv.cam_cy = e.cam.cy
			} else if on_handle {
				e.sv.mode = .pending
				e.note_len = 0
				e.sv.grab = grab
				e.sv.press_x = mx
				e.sv.press_y = my
				e.sv.start_x = tx
				e.sv.start_y = ty
			} else if in_scene && inp.pressed[0] && !space {
				wx, wy := e.cam.screen_to_world(r, mx, my)
				e.sv.sel = pick_sprite(w, e.sv.fields, wx, wy)
			}
			if in_scene && inp.wheel_y != 0 {
				e.cam.zoom_at(r, mx, my, f32(math.pow(cam_zoom_notch, f64(inp.wheel_y))))
			}
		}
	}
	if e.sv.mode == .pan || (in_scene && inp.space) {
		c.set_cursor_hint(.hand)
	}

	// Drawing: the selection frame, then the gizmo (on top). Each edge is clipped to the scene rectangle.
	if has_tf {
		if sz := read_f32(w, sel_id, ecs.sprite_id, e.sv.fields.sz) {
			h := read_f32(w, sel_id, ecs.sprite_id, e.sv.fields.sh) or { f32(0) }
			e.outline_overlays(mut c, r, ox, oy, sz, sprite_h(sz, h))
		}
		e.gizmo_overlays(mut c, r, ox, oy, it_x.hovered && !blocked, it_y.hovered && !blocked, it_c.hovered && !blocked)
	}
}

// World box of all sprites (center ± size/2); ok is false if there are no sprites. Read-only.
fn sprite_box(w &ecs.World, f SceneFields) (bool, f32, f32, f32, f32) {
	sp := w.store(ecs.sprite_id)
	tf := w.store(ecs.transform_id)
	xs := tf.column_f32(f.tx)
	ys := tf.column_f32(f.ty)
	zs := sp.column_f32(f.sz)
	hs := sp.column_f32(f.sh)
	mut ok := false
	mut x0 := f32(0)
	mut y0 := f32(0)
	mut x1 := f32(0)
	mut y1 := f32(0)
	for row in 0 .. sp.len() {
		idx := sp.index_at(row)
		trow := tf.row_of(idx) or { continue }
		half := unsafe { zs[row] } / 2
		halfh := sprite_h(unsafe { zs[row] }, unsafe { hs[row] }) / 2
		x := unsafe { xs[trow] }
		y := unsafe { ys[trow] }
		if !ok {
			x0 = x - half
			x1 = x + half
			y0 = y - halfh
			y1 = y + halfh
			ok = true
		} else {
			x0 = if x - half < x0 { x - half } else { x0 }
			x1 = if x + half > x1 { x + half } else { x1 }
			y0 = if y - halfh < y0 { y - halfh } else { y0 }
			y1 = if y + halfh > y1 { y + halfh } else { y1 }
		}
	}
	return ok, x0, y0, x1, y1
}

// Framing (F key and load): all sprites. If there are no sprites, the camera does not change.
fn (mut e Editor) frame_all(w &ecs.World, r ui.Rect) {
	if !e.sv.fields_ok {
		return
	}
	ok, x0, y0, x1, y1 := sprite_box(w, e.sv.fields)
	if ok {
		e.cam.frame_box(r, x0, y0, x1, y1)
	}
}

// Framing (F key): the sprite box of the selected entity (its position if it has no sprite). If there is no selection, false: the caller frames all.
fn (mut e Editor) frame_selected(w &ecs.World, r ui.Rect) bool {
	if !e.sv.fields_ok {
		return false
	}
	has, id := e.sv.selected()
	if !has {
		return false
	}
	ok, x, y := read_pos(w, id, e.sv.fields)
	if !ok {
		return false
	}
	sz := read_f32(w, id, ecs.sprite_id, e.sv.fields.sz) or { f32(0) }
	sh := read_f32(w, id, ecs.sprite_id, e.sv.fields.sh) or { f32(0) }
	half := sz / 2
	halfh := sprite_h(sz, sh) / 2
	e.cam.frame_box(r, x - half, y - halfh, x + half, y + halfh)
	return true
}

// Move (gizmo): start value + world delta from the press position; only the held axes are written.
fn (mut e Editor) move_to(mut srv protocol.Server, r ui.Rect, mx f32, my f32) {
	k := e.cam.px_per_unit(r)
	if k <= 0 {
		return
	}
	if e.sv.grab != .arm_y {
		e.set_transform(mut srv, 'x', e.sv.start_x + (mx - e.sv.press_x) / k)
	}
	if e.sv.grab != .arm_x {
		e.set_transform(mut srv, 'y', e.sv.start_y - (my - e.sv.press_y) / k)
	}
}

// Writes the values from before the drag (held axes). The call must be inside the open editor group.
fn (mut e Editor) restore_start(mut srv protocol.Server) {
	if e.sv.grab != .arm_y {
		e.set_transform(mut srv, 'x', e.sv.start_x)
	}
	if e.sv.grab != .arm_x {
		e.set_transform(mut srv, 'y', e.sv.start_y)
	}
}

// Single field write: component.set (Transform), with the editor source.
fn (mut e Editor) set_transform(mut srv protocol.Server, field string, v f32) {
	_, id := e.sv.selected()
	mut r := ReqBuf{}
	r.begin('component.set')
	r.param_entity('entity', id)
	r.param_str('component', 'Transform')
	r.param_str('field', field)
	r.param_f32('value', v)
	_ = editor_request(mut e, mut srv, r.end(), 'request')
}

// Pan: the camera at press time + mouse difference (not accumulated, so the drag ends at the exact
// position).
fn (mut e Editor) pan_to(r ui.Rect, mx f32, my f32) {
	k := e.cam.px_per_unit(r)
	if k <= 0 {
		return
	}
	e.cam.cx = e.sv.cam_cx - (mx - e.sv.press_x) / k
	e.cam.cy = e.sv.cam_cy + (my - e.sv.press_y) / k
}

// The drag stops (when the selection is dropped): the group closes if it is open.
fn (mut e Editor) leave_drag(mut srv protocol.Server) {
	if e.sv.mode == .move {
		srv.history_end_group()
	}
	e.sv.mode = .idle
}

// Selection frame: a 1 px dark (surface_0) halo just outside the sprite, and a 1 px accent ring outside that. The halo separates the accent
// from a same-colored sprite; the accent ring is visible around every sprite color on a dark background. Edges are
// clipped to the scene, so nothing is drawn outside it.
fn (e &Editor) outline_overlays(mut c ui.Context, r ui.Rect, ox f32, oy f32, sz f32, sh f32) {
	k := e.cam.px_per_unit(r)
	side := sz * k
	sideh := sh * k
	left := ox - side / 2
	top := oy - sideh / 2
	// Halo: 1 px outside the sprite box.
	rect_overlay(mut c, 'sel_h_t', ui.Rect{ x: left - outline_w, y: top - outline_w, w: side + 2 * outline_w, h: outline_w }, r, ui.surface_0)
	rect_overlay(mut c, 'sel_h_b', ui.Rect{ x: left - outline_w, y: top + sideh, w: side + 2 * outline_w, h: outline_w }, r, ui.surface_0)
	rect_overlay(mut c, 'sel_h_l', ui.Rect{ x: left - outline_w, y: top, w: outline_w, h: sideh }, r, ui.surface_0)
	rect_overlay(mut c, 'sel_h_r', ui.Rect{ x: left + side, y: top, w: outline_w, h: sideh }, r, ui.surface_0)
	// Accent ring: 1 px outside the halo.
	ax := left - 2 * outline_w
	ay := top - 2 * outline_w
	aw := side + 4 * outline_w
	ah := sideh + 4 * outline_w
	rect_overlay(mut c, 'sel_t', ui.Rect{ x: ax, y: ay, w: aw, h: outline_w }, r, ui.accent)
	rect_overlay(mut c, 'sel_b', ui.Rect{ x: ax, y: ay + ah - outline_w, w: aw, h: outline_w }, r, ui.accent)
	rect_overlay(mut c, 'sel_l', ui.Rect{ x: ax, y: ay, w: outline_w, h: ah }, r, ui.accent)
	rect_overlay(mut c, 'sel_r', ui.Rect{ x: ax + aw - outline_w, y: ay, w: outline_w, h: ah }, r, ui.accent)
}

// Gizmo: the X arm points right, the Y arm points up (screen y is down). The axis line is 2 px,
// with an 8 px filled square at the tip (axis color, lightens on hover);
// a 10 px square in the middle (surface fill, 1 px text_primary border). The hit band is over the visible arm.
fn (e &Editor) gizmo_overlays(mut c ui.Context, r ui.Rect, ox f32, oy f32, hx bool, hy bool, hc bool) {
	half := gizmo_center / 2
	tip := gizmo_tip / 2
	rect_overlay(mut c, 'gz_x_vis', ui.Rect{ x: ox + half, y: oy - gizmo_thick / 2, w: gizmo_len - half, h: gizmo_thick }, r, ui.axis_x)
	rect_overlay(mut c, 'gz_x_tip', ui.Rect{ x: ox + gizmo_len - tip, y: oy - tip, w: gizmo_tip, h: gizmo_tip }, r, if hx { ui.axis_x_hover } else { ui.axis_x })
	rect_overlay(mut c, 'gz_x', ui.Rect{ x: ox + half, y: oy - gizmo_band / 2, w: gizmo_len - half + tip, h: gizmo_band }, r, ui.Color(0))
	rect_overlay(mut c, 'gz_y_vis', ui.Rect{ x: ox - gizmo_thick / 2, y: oy - gizmo_len, w: gizmo_thick, h: gizmo_len - half }, r, ui.axis_y)
	rect_overlay(mut c, 'gz_y_tip', ui.Rect{ x: ox - tip, y: oy - gizmo_len - tip, w: gizmo_tip, h: gizmo_tip }, r, if hy { ui.axis_y_hover } else { ui.axis_y })
	rect_overlay(mut c, 'gz_y', ui.Rect{ x: ox - gizmo_band / 2, y: oy - gizmo_len - tip, w: gizmo_band, h: gizmo_len - half + tip }, r, ui.Color(0))
	rect_overlay(mut c, 'gz_c', ui.Rect{ x: ox - half, y: oy - half, w: gizmo_center, h: gizmo_center }, r, if hc { ui.surface_hover } else { ui.surface_2 })
	rect_overlay(mut c, 'gz_c_t', ui.Rect{ x: ox - half, y: oy - half, w: gizmo_center, h: outline_w }, r, ui.text_primary)
	rect_overlay(mut c, 'gz_c_b', ui.Rect{ x: ox - half, y: oy + half - outline_w, w: gizmo_center, h: outline_w }, r, ui.text_primary)
	rect_overlay(mut c, 'gz_c_l', ui.Rect{ x: ox - half, y: oy - half, w: outline_w, h: gizmo_center }, r, ui.text_primary)
	rect_overlay(mut c, 'gz_c_r', ui.Rect{ x: ox + half - outline_w, y: oy - half, w: outline_w, h: gizmo_center }, r, ui.text_primary)
}
