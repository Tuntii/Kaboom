module render

import ecs
import ui

// Instance record sent to the GPU: 24 bytes. Position and size in meters, rgba in memory in R, G, B, A order; flags bit0 = circle.
pub struct InstancePayload {
pub:
	x     f32
	y     f32
	w     f32
	h     f32
	rgba  u32
	flags u32
}

// Field indices resolved from the registry. The caller gets them once through resolve_quad_fields on ecs.core_registry.
pub struct QuadFields {
pub:
	x      u16
	y      u16
	prev_x u16
	prev_y u16
	size   u16
	r      u16
	g      u16
	b      u16
	h      u16
	shape  u16
}

// Resolves the Transform and Sprite field indices from the registry. Called during setup, outside the tick.
pub fn resolve_quad_fields(reg &ecs.Registry) !QuadFields {
	t := reg.component(ecs.transform_id) or { return error('Transform component is not registered') }
	s := reg.component(ecs.sprite_id) or { return error('Sprite component is not registered') }
	return QuadFields{
		x:      t.field_index('x') or { return error('Transform.x missing') }
		y:      t.field_index('y') or { return error('Transform.y missing') }
		prev_x: t.field_index('prev_x') or { return error('Transform.prev_x missing') }
		prev_y: t.field_index('prev_y') or { return error('Transform.prev_y missing') }
		size:   s.field_index('size') or { return error('Sprite.size missing') }
		r:      s.field_index('r') or { return error('Sprite.r missing') }
		g:      s.field_index('g') or { return error('Sprite.g missing') }
		b:      s.field_index('b') or { return error('Sprite.b missing') }
		h:      s.field_index('h') or { return error('Sprite.h missing') }
		shape:  s.field_index('shape') or { return error('Sprite.shape missing') }
	}
}

// Color component: clamped to [0, 1] and rounded to bytes 0..255.
fn channel_byte(c f32) u32 {
	v := if c < 0 { f32(0) } else if c > 1 { f32(1) } else { c }
	return u32(v * 255 + 0.5)
}

// Walks the Sprite rows; for each one it finds the Transform row and interpolates the position as prev + (x - prev) * alpha.
// out is fixed-length and preallocated; it is not grown. Returns (written, skipped because of capacity).
// Precondition: f must be resolved from w's registry (nil columns are not checked).
pub fn prepare(w &ecs.World, f QuadFields, alpha f32, mut out []InstancePayload) (u32, u32) {
	tf := w.store(ecs.transform_id)
	sp := w.store(ecs.sprite_id)
	tx := tf.column_f32(f.x)
	ty := tf.column_f32(f.y)
	tpx := tf.column_f32(f.prev_x)
	tpy := tf.column_f32(f.prev_y)
	sz := sp.column_f32(f.size)
	sr := sp.column_f32(f.r)
	sg := sp.column_f32(f.g)
	sb := sp.column_f32(f.b)
	sh := sp.column_f32(f.h)
	ss := sp.column_f32(f.shape)
	cap := u32(out.len)
	mut drawn := u32(0)
	mut skipped := u32(0)
	for row in 0 .. sp.len() {
		trow := tf.row_of(sp.index_at(row)) or { continue }
		if drawn >= cap {
			skipped++
			continue
		}
		px := unsafe { tpx[trow] }
		py := unsafe { tpy[trow] }
		qw := unsafe { sz[row] }
		qh := unsafe { sh[row] }
		rgba := channel_byte(unsafe { sr[row] }) | channel_byte(unsafe { sg[row] }) << 8 | channel_byte(unsafe { sb[row] }) << 16 | u32(0xFF) << 24
		out[drawn] = InstancePayload{
			x:     px + (unsafe { tx[trow] } - px) * alpha
			y:     py + (unsafe { ty[trow] } - py) * alpha
			w:     qw
			h:     if qh > 0 { qh } else { qw }
			rgba:  rgba
			flags: if unsafe { ss[row] } >= 0.5 { u32(1) } else { u32(0) }
		}
		drawn++
	}
	return drawn, skipped
}

// Unit quad corners are produced from the vertex ID; there is no vertex buffer.
// Instance: position, width/height, color, flag.
const quad_vs = '#version 330 core
layout(location = 0) in vec2 pos;
layout(location = 1) in vec2 wh;
layout(location = 2) in vec4 color;
layout(location = 3) in uint flags;
uniform vec4 u_view; // (cx, cy, sx, sy)
out vec4 v_color;
out vec2 v_local; // meters, relative to the quad center
flat out vec3 v_shape; // (radius, is circle, 0)
const vec2 corners[6] = vec2[6](vec2(-0.5, -0.5), vec2(0.5, -0.5), vec2(0.5, 0.5),
                                vec2(-0.5, -0.5), vec2(0.5, 0.5), vec2(-0.5, 0.5));
void main() {
    vec2 local = corners[gl_VertexID] * wh;
    vec2 p = (pos + local - u_view.xy) * u_view.zw;
    gl_Position = vec4(p, 0.0, 1.0);
    v_color = color;
    v_local = local;
    v_shape = vec3(0.5 * min(wh.x, wh.y), float(flags & 1u), 0.0);
}
'

// Circle: distance to the center minus the radius (meters), softened by 1 px with fwidth. Rectangle: flat color.
const quad_fs = '#version 330 core
in vec4 v_color;
in vec2 v_local;
flat in vec3 v_shape;
out vec4 frag;
void main() {
    frag = v_color;
    if (v_shape.y > 0.5) {
        float d = length(v_local) - v_shape.x;
        float a = clamp(0.5 - d / max(fwidth(d), 1e-6), 0.0, 1.0);
        if (a <= 0.0) discard;
        frag.a *= a;
    }
}
'

// Instance buffer and VAO: all visible entities in a single draw call.
pub struct Renderer {
mut:
	program  u32
	vao      u32
	vbo      u32
	view_loc int
	capacity u32
	data     []InstancePayload
	draws    u64
}

// Offset as voidptr; the GL pointer parameter is a byte offset.
fn offset_ptr(off int) voidptr {
	return unsafe { voidptr(usize(off)) }
}

// GL setup. Outside the tick: compiles the program, allocates the buffer and builds the payload array once.
// If load_gl did not succeed (gl_ready is false), returns an error.
pub fn Renderer.new(capacity u32) !Renderer {
	if !gl_ready() {
		return error('GL not ready: load_gl failed or was not called')
	}
	if capacity == 0 {
		return error('capacity cannot be 0')
	}
	program := compile_program(quad_vs, quad_fs)!
	vao := gen_vertex_array()
	bind_vertex_array(vao)
	vbo := gen_buffer()
	bind_buffer(gl_array_buffer, vbo)
	buffer_data(gl_array_buffer, isize(capacity) * isize(sizeof(InstancePayload)), unsafe { nil }, gl_dynamic_draw)
	stride := int(sizeof(InstancePayload))
	enable_vertex_attrib_array(0)
	vertex_attrib_pointer(0, 2, gl_float, 0, stride, offset_ptr(0))
	vertex_attrib_divisor(0, 1)
	enable_vertex_attrib_array(1)
	vertex_attrib_pointer(1, 2, gl_float, 0, stride, offset_ptr(8))
	vertex_attrib_divisor(1, 1)
	enable_vertex_attrib_array(2)
	vertex_attrib_pointer(2, 4, gl_unsigned_byte, 1, stride, offset_ptr(16))
	vertex_attrib_divisor(2, 1)
	enable_vertex_attrib_array(3)
	vertex_attrib_i_pointer(3, 1, gl_unsigned_int, stride, offset_ptr(20))
	vertex_attrib_divisor(3, 1)
	bind_vertex_array(0)
	bind_buffer(gl_array_buffer, 0)
	view_loc := get_uniform_location(program, c'u_view')
	set_default_clear()
	return Renderer{
		program:  program
		vao:      vao
		vbo:      vbo
		view_loc: view_loc
		capacity: capacity
		data:     []InstancePayload{len: int(capacity)}
	}
}

// The renderer's own fixed array; prepare writes into it.
pub fn (mut r Renderer) payload() []InstancePayload {
	return r.data
}

// A single glBufferSubData and a single glDrawArraysInstanced. If no scale can be produced, only the clear happens.
pub fn (mut r Renderer) draw(cam Camera, width int, height int, n u32) {
	viewport(0, 0, width, height)
	clear(gl_color_buffer_bit)
	sx, sy := cam.scale(width, height) or { return }
	r.draw_instances(cam, sx, sy, n)
}

// Dark gray background: each frame's clear uses this color; the GL default is black.
fn set_default_clear() {
	clear_color(0.08, 0.08, 0.10, 1.0)
}

// Clears only the (x, y, w, h) region with surface_0 and draws; it does not touch anything outside the region.
// x, y have a top-left origin; fb_h is the framebuffer height (y down → fb_h - y - h in GL). The viewport stays on the
// region: the next draw must set its own viewport (Renderer.draw and UiRenderer.draw do).
pub fn (mut r Renderer) draw_viewport(cam Camera, x int, y int, w int, h int, fb_h int, n u32) {
	sx, sy := cam.scale(w, h) or { return }
	gl_y := fb_h - y - h
	viewport(x, gl_y, w, h)
	scissor(x, gl_y, w, h)
	enable(gl_scissor_test)
	c := u32(ui.surface_0)
	clear_color(f32((c >> 24) & 0xFF) / 255, f32((c >> 16) & 0xFF) / 255, f32((c >> 8) & 0xFF) / 255, 1.0)
	clear(gl_color_buffer_bit)
	disable(gl_scissor_test)
	set_default_clear()
	r.draw_instances(cam, sx, sy, n)
}

// Uploads the instance buffer and makes a single instanced draw. The viewport and the clear belong to the caller.
fn (mut r Renderer) draw_instances(cam Camera, sx f32, sy f32, n u32) {
	count := if n > r.capacity { r.capacity } else { n }
	use_program(r.program)
	uniform4f(r.view_loc, cam.cx, cam.cy, sx, sy)
	bind_buffer(gl_array_buffer, r.vbo)
	buffer_sub_data(gl_array_buffer, 0, isize(count) * isize(sizeof(InstancePayload)), r.data.data)
	bind_vertex_array(r.vao)
	enable(gl_blend)
	blend_func(gl_src_alpha, gl_one_minus_src_alpha)
	draw_arrays_instanced(gl_triangles, 0, 6, int(count))
	disable(gl_blend)
	r.draws++
}

// Cumulative count of instanced draw calls.
pub fn (r &Renderer) draw_calls() u64 {
	return r.draws
}

// Frees the resources; can be called again. Must be called while the context is alive.
pub fn (mut r Renderer) close() {
	if r.vbo != 0 {
		delete_buffer(r.vbo)
		r.vbo = 0
	}
	if r.vao != 0 {
		delete_vertex_array(r.vao)
		r.vao = 0
	}
	if r.program != 0 {
		delete_program(r.program)
		r.program = 0
	}
}
