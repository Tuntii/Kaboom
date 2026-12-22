module render

import ecs
import math
import memory
import platform

// Test world: core registry; field indices are resolved from the registry (no hard-coded indices).
fn open_test_world(cap u32) (ecs.World, QuadFields) {
	reg := ecs.core_registry() or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	w := ecs.World.new(mut a, &reg, cap) or { panic('World.new none') }
	f := resolve_quad_fields(&reg) or { panic(err) }
	return w, f
}

// Creates an entity that has a Transform (and an optional Sprite).
fn spawn_quad(mut w ecs.World, f QuadFields, x f32, prev_x f32, size f32, r f32, g f32, b f32) {
	e := w.spawn() or { panic('spawn none') }
	w.add_component(e, ecs.transform_id)
	w.set_field(e, ecs.transform_id, f.x, u64(math.f32_bits(x)))
	w.set_field(e, ecs.transform_id, f.prev_x, u64(math.f32_bits(prev_x)))
	w.add_component(e, ecs.sprite_id)
	w.set_field(e, ecs.sprite_id, f.size, u64(math.f32_bits(size)))
	w.set_field(e, ecs.sprite_id, f.r, u64(math.f32_bits(r)))
	w.set_field(e, ecs.sprite_id, f.g, u64(math.f32_bits(g)))
	w.set_field(e, ecs.sprite_id, f.b, u64(math.f32_bits(b)))
}

fn test_payload_is_24_bytes() {
	assert sizeof(InstancePayload) == 24
}

// Writes the h and shape fields to the Sprite row of the most recently added entity.
fn set_sprite_hs(mut w ecs.World, f QuadFields, e ecs.EntityID, h f32, shape f32) {
	w.set_field(e, ecs.sprite_id, f.h, u64(math.f32_bits(h)))
	w.set_field(e, ecs.sprite_id, f.shape, u64(math.f32_bits(shape)))
}

fn test_prepare_rect_and_circle_fields() {
	mut w, f := open_test_world(4)
	spawn_quad(mut w, f, 0, 0, 2, 1, 1, 1)
	spawn_quad(mut w, f, 0, 0, 2, 1, 1, 1)
	spawn_quad(mut w, f, 0, 0, 2, 1, 1, 1)
	set_sprite_hs(mut w, f, ecs.make_entity(0, 0), 0, 0) // square rectangle
	set_sprite_hs(mut w, f, ecs.make_entity(1, 0), 5, 0) // 2 x 5 rectangle
	set_sprite_hs(mut w, f, ecs.make_entity(2, 0), 0, 1) // circle
	mut out := []InstancePayload{len: 4}
	n, _ := prepare(&w, f, 1.0, mut out)
	assert n == 3
	assert out[0].w == 2 && out[0].h == 2 && out[0].flags == 0
	assert out[1].w == 2 && out[1].h == 5 && out[1].flags == 0
	assert out[2].w == 2 && out[2].h == 2 && out[2].flags == 1
}

fn test_prepare_interpolates_position() {
	mut w, f := open_test_world(4)
	spawn_quad(mut w, f, 10, 0, 1, 1, 1, 1)
	mut out := []InstancePayload{len: 4}
	n, skipped := prepare(&w, f, 0.25, mut out)
	assert n == 1 && skipped == 0
	assert out[0].x == 2.5
}

fn test_prepare_packs_color_rgba_bytes() {
	mut w, f := open_test_world(4)
	spawn_quad(mut w, f, 0, 0, 1, 1, 0.5, 0)
	mut out := []InstancePayload{len: 4}
	prepare(&w, f, 1.0, mut out)
	// In memory the order is R, G, B, A; little-endian u32 = A<<24 | B<<16 | G<<8 | R.
	assert out[0].rgba == 0xFF0080FF
}

fn test_prepare_skips_entity_without_sprite() {
	mut w, f := open_test_world(4)
	e := w.spawn() or { panic('spawn none') }
	w.add_component(e, ecs.transform_id)
	mut out := []InstancePayload{len: 4}
	n, skipped := prepare(&w, f, 1.0, mut out)
	assert n == 0 && skipped == 0
}

fn test_prepare_counts_capacity_overflow() {
	mut w, f := open_test_world(4)
	for _ in 0 .. 3 {
		spawn_quad(mut w, f, 0, 0, 1, 1, 1, 1)
	}
	mut out := []InstancePayload{len: 2}
	n, skipped := prepare(&w, f, 1.0, mut out)
	assert n == 2 && skipped == 1
}

// Skipped without GL: the window and context are needed; load_gl fails without them.
fn test_renderer_new_requires_gl() {
	if gl_ready() {
		eprintln('skipped: GL already loaded')
		return
	}
	Renderer.new(4) or {
		assert err.msg().len > 0
		return
	}
	assert false, 'Renderer.new succeeded without GL'
}

// Hidden 200x150 window (instead of 64x64, because of the system minimum). The center pixel is computed from the dimensions.
fn test_draw_center_pixel_is_red() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or {
		assert false, 'load_gl: ${err}'
		return
	}
	mut r := Renderer.new(16) or {
		assert false, 'Renderer.new: ${err}'
		return
	}
	defer { r.close() }
	cw, ch := w.size()

	mut world, f := open_test_world(4)
	spawn_quad(mut world, f, 0, 0, 50, 1, 0, 0)
	mut buf := r.payload()
	n, _ := prepare(&world, f, 1.0, mut buf)

	clear_color(0, 0, 1, 1)
	assert r.draw_calls() == 0
	r.draw(Camera{ view_h: 100 }, cw, ch, n)
	assert r.draw_calls() == 1
	finish()

	mut px := []u8{len: 4}
	read_pixels(cw / 2, ch / 2, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	assert px[0] >= 254 && px[1] <= 1 && px[2] <= 1
	// Corner: clear color (blue).
	read_pixels(0, 0, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	assert px[0] <= 1 && px[1] <= 1 && px[2] >= 254
}

// Circle: the corner pixel is the clear color (transparent), the center is the sprite color. Needs a hidden window.
fn test_circle_corners_transparent() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or {
		assert false, 'load_gl: ${err}'
		return
	}
	mut r := Renderer.new(16) or {
		assert false, 'Renderer.new: ${err}'
		return
	}
	defer { r.close() }
	cw, ch := w.size()
	mut world, f := open_test_world(4)
	spawn_quad(mut world, f, 0, 0, 80, 1, 0, 0)
	set_sprite_hs(mut world, f, ecs.make_entity(0, 0), 0, 1)
	mut buf := r.payload()
	n, _ := prepare(&world, f, 1.0, mut buf)
	clear_color(0, 0, 1, 1)
	r.draw(Camera{ view_h: 100 }, cw, ch, n)
	finish()
	// Camera view_h 100 m: 1 m = ch/100 pixels; circle radius 40 m, the box corner is outside the circle.
	k := f32(ch) / 100
	half := int(40 * k) - 2
	cx := cw / 2
	cy := ch / 2
	mut px := []u8{len: 4}
	read_pixels(cx, cy, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	assert px[0] >= 254 && px[1] <= 1 && px[2] <= 1
	// Pixel near the box corner (outside the circle): clear color (blue).
	read_pixels(cx + half, cy + half, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	assert px[0] <= 1 && px[1] <= 1 && px[2] >= 254
	// Pixel near the edge inside the circle is filled.
	read_pixels(cx + int(35 * k), cy, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	assert px[0] >= 254 && px[2] <= 1
}
