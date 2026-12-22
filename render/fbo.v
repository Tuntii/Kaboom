module render

// Frame buffer (FBO): the screenshot is drawn into this buffer and read back from it, instead of the screen back buffer.
// The color attachment is a single RGBA8 renderbuffer; there is no depth (quad and UI drawing do not use a depth test).
pub struct Fbo {
mut:
	fb u32
	rb u32
	w  int
	h  int
}

// Creates a new FBO. Precondition: gl_ready() is true. On error it releases the resources.
pub fn Fbo.new(w int, h int) !Fbo {
	if !gl_ready() {
		return error('GL not ready: load_gl failed or was not called')
	}
	if w <= 0 || h <= 0 {
		return error('FBO size is zero or negative: ${w}x${h}')
	}
	fb := gen_framebuffer()
	rb := gen_renderbuffer()
	bind_renderbuffer(gl_renderbuffer, rb)
	renderbuffer_storage(gl_renderbuffer, gl_rgba8, w, h)
	bind_renderbuffer(gl_renderbuffer, 0)
	bind_framebuffer(gl_framebuffer, fb)
	framebuffer_renderbuffer(gl_framebuffer, gl_color_attachment0, gl_renderbuffer, rb)
	status := check_framebuffer_status(gl_framebuffer)
	bind_framebuffer(gl_framebuffer, 0)
	if status != gl_framebuffer_complete {
		delete_framebuffer(fb)
		delete_renderbuffer(rb)
		return error('FBO incomplete: status 0x${status:X}')
	}
	return Fbo{
		fb: fb
		rb: rb
		w:  w
		h:  h
	}
}

// Redirects drawing into this FBO. The caller must restore it with unbind_fbo.
pub fn (f &Fbo) bind() {
	// If fb were 0, drawing would silently go to the screen back buffer.
	assert f.fb != 0, 'Fbo.bind: FBO was not sized'
	bind_framebuffer(gl_framebuffer, f.fb)
}

// Captured pixels must be opaque: the FBO is RGBA8 and the screen back buffer has no alpha; edge blending
// can lower alpha below 255. Every alpha byte is set to 255 before it is written to PNG.
pub fn make_opaque(mut px []u8) {
	for i := 3; i < px.len; i += 4 {
		px[i] = 255
	}
}

// Redirects drawing back to the screen back buffer (framebuffer 0).
pub fn unbind_fbo() {
	bind_framebuffer(gl_framebuffer, 0)
}

// Recreates the FBO when the size changes; does nothing at the same size. Creates it lazily on the first call.
pub fn (mut f Fbo) resize(w int, h int) ! {
	if f.fb != 0 && f.w == w && f.h == h {
		return
	}
	next := Fbo.new(w, h)!
	f.close()
	f = next
}

// Frees the resources; can be called again. Must be called while the context is alive.
pub fn (mut f Fbo) close() {
	if f.fb != 0 {
		delete_framebuffer(f.fb)
	}
	if f.rb != 0 {
		delete_renderbuffer(f.rb)
	}
	f.fb = 0
	f.rb = 0
	f.w = 0
	f.h = 0
}
