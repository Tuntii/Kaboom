module platform

fn test_hidden_window_gets_core_33() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert w.gl_version().starts_with('3.3')
	cw, ch := w.size()
	assert cw > 0 && ch > 0
	assert w.poll()
}

// width/height are client-area sizes; the outer size is computed with AdjustWindowRect.
// A 64 px width is below the system minimum (SM_CXMIN, about 136 px outer), so the window is enlarged;
// that is why the exact size test is done above the minimum.
fn test_size_is_client_area() {
	mut w := Window.new(WindowConfig{ visible: false, width: 200, height: 150 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	// The logical size is scaled by DPI (integer formula: size*dpi/96); size() returns physical pixels.
	d := int(w.dpi_scale() * 96 + 0.5)
	cw, ch := w.size()
	assert cw == 200 * d / 96 && ch == 150 * d / 96
}

// dpi_aware false: width/height are physical pixels directly, independent of DPI.
fn test_size_is_physical_when_not_dpi_aware() {
	mut w := Window.new(WindowConfig{ visible: false, width: 200, height: 150, dpi_aware: false }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	cw, ch := w.size()
	assert cw == 200 && ch == 150
	assert w.dpi_scale() == 1.0
}

fn C.SendMessageW(hwnd voidptr, msg u32, wp usize, lp isize) isize

fn mouse_lp(x int, y int) isize {
	return isize(y) * 65536 + isize(x & 0xFFFF)
}

fn test_mouse_move_and_click() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.SendMessageW(w.hwnd, 0x0200, 0, mouse_lp(10, 20))
	C.SendMessageW(w.hwnd, 0x0201, 0, mouse_lp(10, 20))
	C.SendMessageW(w.hwnd, 0x0202, 0, mouse_lp(10, 20))
	f := w.input()
	assert f.mouse_x == 10
	assert f.pressed[0] && f.released[0]
	assert !f.down[0]
	assert !w.input().pressed[0]
}

fn test_wheel_notches() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.SendMessageW(w.hwnd, 0x020A, usize(120) << 16, 0)
	assert w.input().wheel == 1.0
}

fn test_char_utf16_pair() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.SendMessageW(w.hwnd, 0x0102, 0xD83D, 0)
	C.SendMessageW(w.hwnd, 0x0102, 0xDE00, 0)
	f := w.input()
	assert f.char_count == 1
	assert f.chars[0] == 0x1F600
}

fn test_kill_focus_releases_buttons() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.SendMessageW(w.hwnd, 0x0007, 0, 0)
	C.SendMessageW(w.hwnd, 0x0201, 0, 0)
	C.SendMessageW(w.hwnd, 0x0008, 0, 0)
	f := w.input()
	assert !f.down[0]
	assert f.released[0]
	assert !f.focused
}

fn test_dpi_scale_positive() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert w.dpi_scale() >= 1.0
}

fn test_close_twice_is_safe() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	w.close()
	w.close()
}

// WM_CLOSE does not destroy the window; it only sets the close flag, and poll returns false.
fn test_wm_close_stops_poll() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert wnd_proc(w.hwnd, 0x0010, 0, 0) == 0
	assert !w.poll()
}

fn test_gl_proc_null_for_unknown_name() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert gl_proc(c'vcore_no_such_function') == unsafe { nil }
}

// Repeat (bit 30) is not dropped: it enters the frame list with the repeat flag.
fn test_key_repeat_delivered_with_flag() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.SendMessageW(w.hwnd, 0x0100, 0x08, 0)
	C.SendMessageW(w.hwnd, 0x0100, 0x08, isize(0x40000000))
	f := w.input()
	assert f.vkey_count == 2
	assert f.vkeys[0] == 0x08 && !f.vkey_repeat[0]
	assert f.vkeys[1] == 0x08 && f.vkey_repeat[1]
}

// A held Space flag is refreshed on the key-release message (Space is not held in the test environment: GetKeyState returns 0).
fn test_keyup_refreshes_held_space() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	mut p := C.vcore_in_ptr()
	p.space = 1
	C.SendMessageW(w.hwnd, 0x0101, 0x20, 0)
	assert !w.input().space
}

// On focus loss the held key flags are cleared, since a release event may never arrive.
fn test_kill_focus_clears_held_keys() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	mut p := C.vcore_in_ptr()
	p.space = 1
	p.ctrl = 1
	C.SendMessageW(w.hwnd, 0x0008, 0, 0)
	f := w.input()
	assert !f.space && !f.ctrl
}

// F10 is recorded as a system key and does not go to DefWindowProc; the call returns 0.
fn test_f10_sys_key_consumed_and_recorded() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert C.SendMessageW(w.hwnd, 0x0104, 0x79, 0) == 0
	assert C.SendMessageW(w.hwnd, 0x0105, 0x79, 0) == 0
	f := w.input()
	assert f.vkey_count == 1 && f.vkeys[0] == 0x79
}

// Releasing a lone Alt does not open the menu modal loop.
fn test_bare_alt_sys_keys_consumed() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert C.SendMessageW(w.hwnd, 0x0104, 0x12, 0) == 0
	assert C.SendMessageW(w.hwnd, 0x0105, 0x12, 0) == 0
}

// SC_KEYMENU (0xF100) by itself returns 0; DefWindowProc cannot open the menu loop.
fn test_sc_keymenu_consumed() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	assert C.SendMessageW(w.hwnd, 0x0112, 0xF100, 0) == 0
}

// A minimized window comes back with restore (also for a hidden window).
fn test_restore_leaves_minimized() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.ShowWindow(w.hwnd, 6) // SW_MINIMIZE
	assert w.minimized()
	w.restore()
	assert !w.minimized()
}

// WM_QUIT is separate from the close flag: poll returns false, quit_requested sees it, and clear_close does not clear it.
fn test_wm_quit_is_not_close() {
	mut w := Window.new(WindowConfig{ visible: false, width: 64, height: 64 }) or {
		eprintln('skipped: no GL: ${err}')
		return
	}
	defer { w.close() }
	C.PostQuitMessage(0)
	assert !w.poll()
	assert w.quit_requested()
	w.clear_close()
	assert w.quit_requested()
}
