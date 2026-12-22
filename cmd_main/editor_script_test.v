module main

import editor
import protocol
import sim
import ui

// When the scenario ends, the run loop returns to real input: running() is true only while waits and steps are in progress.
// dirty_strip: two clicks (6 frames) + 2 wait frames = 8 input calls; then running() is false.
fn test_editor_script_hands_back_input_after_steps() {
	mut s := editor_script_from(EditorOpts{ dirty_strip: true })
	assert s.running(), 'scenario should be running at the start'
	assert s.frames_needed() == 10, 'frame count: ${s.frames_needed()}'
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := editor.Editor.new('')
	mut calls := 0
	for s.running() {
		_ = s.input(&c, &e, &srv, editor.EditorFrame{}, 0)
		calls++
		assert calls <= 20, 'scenario in an infinite loop'
	}
	assert calls == 8, 'call count ${calls}'
	assert !s.running(), 'running is false when done'
	// After it is done, the scenario produces no input (the caller uses real window input).
	inp := s.input(&c, &e, &srv, editor.EditorFrame{}, 0)
	assert inp.mouse_x == -1 && inp.mouse_y == -1 && inp.down[0] == false
}

// Without the flag the scenario never runs: real input is used from the start.
fn test_editor_script_inactive_without_flags() {
	s := editor_script_from(EditorOpts{})
	assert !s.active()
	assert !s.running()
}

// Dropdown menu scenario: the settle step waits by elapsed time for the menu animation, then the scenario ends.
fn test_editor_script_menu_settles_by_time() {
	mut s := editor_script_from(EditorOpts{ open_menu: true })
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":2}}}}') or {
		panic('no response')
	}
	assert protocol.response_ok(resp)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := editor.Editor.new('')
	mut t := f64(0)
	mut calls := 0
	for s.running() {
		_ = s.input(&c, &e, &srv, editor.EditorFrame{}, t)
		t += 10
		calls++
		assert calls <= 200, 'scenario in an infinite loop'
	}
	assert t >= script_menu_settle_ms, 'settle must last at least ${script_menu_settle_ms} ms: ${t}'
}
