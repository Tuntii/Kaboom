module render

import platform

const vs_ok = '#version 330 core
layout(location = 0) in vec2 pos;
void main() { gl_Position = vec4(pos, 0.0, 1.0); }
'

const fs_ok = '#version 330 core
out vec4 color;
void main() { color = vec4(1.0); }
'

// x is undefined; the compiler reports an error.
const fs_bad = '#version 330 core
out vec4 color;
void main() { x = 1; }
'

fn test_load_gl_ok() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or { assert false, 'load_gl: ${err}' }
}

fn test_compile_valid_program() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or { assert false, 'load_gl: ${err}' }
	prog := compile_program(vs_ok, fs_ok) or {
		assert false, 'valid shader was rejected: ${err}'
		return
	}
	assert prog > 0
	delete_program(prog)
}

// The error message carries the GL info log; the trailing newline and NUL must be trimmed.
fn test_compile_broken_fragment_reports_log() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or { assert false, 'load_gl: ${err}' }
	_ = compile_program(vs_ok, fs_bad) or {
		msg := err.msg()
		assert msg.len > 0
		assert !msg.ends_with('\n')
		assert !msg.contains('\x00')
		return
	}
	assert false, 'broken fragment shader was accepted'
}

// There is no context without a window; wglGetProcAddress returns NULL and the ready flag stays down.
fn test_gl_not_ready_without_context() {
	load_gl() or {
		assert !gl_ready()
		assert err.msg().contains('glCreateShader')
		assert err.msg().contains('glDrawArraysInstanced')
		return
	}
	assert false, 'load_gl succeeded without a context'
}

fn test_gl_ready_after_load() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or { assert false, 'load_gl: ${err}' }
	assert gl_ready()
}

// Error path: two fake names are listed in one error, the ready flag goes down and the slots are reset.
fn test_load_names_reports_all_missing_and_clears() {
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	load_gl() or { assert false, 'load_gl: ${err}' }
	load_names(['glNope1', 'glCreateShader', 'glNope2']) or {
		assert err.msg().contains('glNope1')
		assert err.msg().contains('glNope2')
		assert !err.msg().contains('glCreateShader')
		assert !gl_ready()
		// Reload so the later tests run with the loaded state.
		load_gl() or { assert false, 'reloading load_gl: ${err}' }
		return
	}
	assert false, 'fake names were accepted'
}
