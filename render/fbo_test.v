module render

import platform
import ui

// FBO tests: hidden window; the test is skipped if there is no GL (same pattern as ui_renderer_test.v).
// Each _test.v file is compiled separately, so the helper is defined again here.
fn fbo_open_gl_window() ?platform.Window {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return none
	}
	load_gl() or {
		w.close()
		assert false, 'load_gl: ${err}'
		return none
	}
	return w
}

// Clears the screen back buffer (framebuffer 0) to blue: a wrong binding to the FBO shows up here.
fn fbo_sentinel() {
	unbind_fbo()
	clear_color(0, 0, 1, 1)
	clear(gl_color_buffer_bit)
	finish()
}

// Returns the single pixel (x, y) that was read, with a top-left origin; GL flips y.
fn fbo_read_px(x int, y int, gh int) (u8, u8, u8) {
	mut px := []u8{len: 4}
	read_pixels(x, gh - 1 - y, 1, 1, gl_rgba, gl_unsigned_byte, px.data)
	return px[0], px[1], px[2]
}

fn test_fbo_complete_and_reads_clear_color() {
	mut w := fbo_open_gl_window() or { return }
	defer { w.close() }
	_, ch := w.size()
	mut f := Fbo.new(64, 48) or {
		assert false, 'Fbo.new: ${err}'
		return
	}
	defer { f.close() }
	fbo_sentinel()
	f.bind()
	viewport(0, 0, 64, 48)
	clear_color(1, 0, 0, 1)
	clear(gl_color_buffer_bit)
	finish()
	fr, fg, fb := fbo_read_px(63, 47, 48)
	assert fr >= 254 && fg <= 1 && fb <= 1, 'FBO is not red: ${fr} ${fg} ${fb}'
	// The binding must really have redirected to the FBO: the back buffer must stay blue.
	unbind_fbo()
	br, bg, bb := fbo_read_px(0, 0, ch)
	assert br <= 1 && bg <= 1 && bb >= 254, 'back buffer changed (bind no-op?): ${br} ${bg} ${bb}'
}

fn test_fbo_rejects_empty_size() {
	mut w := fbo_open_gl_window() or { return }
	defer { w.close() }
	if f := Fbo.new(0, 8) {
		mut g := f
		g.close()
		assert false, 'zero-size FBO was accepted'
	}
}

fn test_fbo_resize() {
	mut w := fbo_open_gl_window() or { return }
	defer { w.close() }
	_, ch := w.size()
	mut f := Fbo{}
	f.resize(64, 48) or {
		assert false, 'resize 64x48: ${err}'
		return
	}
	assert f.w == 64 && f.h == 48
	first := f.fb
	// The same size does not recreate it.
	f.resize(64, 48) or { assert false, 'resize to the same size: ${err}' }
	assert f.fb == first
	f.resize(32, 32) or {
		assert false, 'resize 32x32: ${err}'
		return
	}
	assert f.w == 32 && f.h == 32
	fbo_sentinel()
	f.bind()
	viewport(0, 0, 32, 32)
	clear_color(0, 1, 0, 1)
	clear(gl_color_buffer_bit)
	finish()
	fr, fg, fb := fbo_read_px(31, 31, 32)
	assert fr <= 1 && fg >= 254 && fb <= 1, 'resized FBO is not green: ${fr} ${fg} ${fb}'
	unbind_fbo()
	br, bg, bb := fbo_read_px(0, 0, ch)
	assert br <= 1 && bg <= 1 && bb >= 254, 'back buffer changed (bind no-op?): ${br} ${bg} ${bb}'
	f.close()
	assert f.fb == 0 && f.w == 0
}

// A semi-transparent edge leaves alpha < 255 in the FBO; after make_opaque every alpha must be 255.
fn test_fbo_capture_is_opaque_after_make_opaque() {
	mut w := fbo_open_gl_window() or { return }
	defer { w.close() }
	mut f := Fbo.new(64, 48) or {
		assert false, 'Fbo.new: ${err}'
		return
	}
	defer { f.close() }
	f.bind()
	viewport(0, 0, 64, 48)
	clear_color(0, 0, 0, 1)
	clear(gl_color_buffer_bit)
	mut r := UiRenderer.new(4) or {
		assert false, 'UiRenderer.new: ${err}'
		return
	}
	defer { r.close() }
	mut list := ui.DrawList.new(4)
	list.push(ui_cmd_full(0, 0, 64, 48, 0x00FF0080))
	r.draw(&list, 64, 48)
	finish()
	mut px := []u8{len: 64 * 48 * 4}
	read_pixels(0, 0, 64, 48, gl_rgba, gl_unsigned_byte, px.data)
	unbind_fbo()
	mut below := false
	for i := 3; i < px.len; i += 4 {
		if px[i] < 255 {
			below = true
		}
	}
	assert below, 'semi-transparent draw did not lower the alpha; the test is meaningless'
	make_opaque(mut px)
	for i := 3; i < px.len; i += 4 {
		assert px[i] == 255, 'alpha is not 255: ${px[i]} (pixel ${i / 4})'
	}
}

fn test_make_opaque_sets_alpha_only() {
	mut px := [u8(1), 2, 3, 0, 4, 5, 6, 128]
	make_opaque(mut px)
	assert px == [u8(1), 2, 3, 255, 4, 5, 6, 255]
}

// Full-frame command (for UiRenderer); the color is rgba.
fn ui_cmd_full(x f32, y f32, w f32, h f32, color u32) ui.DrawCmd {
	return ui.DrawCmd{
		x:     x
		y:     y
		w:     w
		h:     h
		cx1:   w
		cy1:   h
		color: color
	}
}
