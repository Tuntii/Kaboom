module editor

import memory
import os
import protocol
import sim
import ecs
import ui

// An idle editor frame (no input, no request) makes no heap allocation in steady state; only meaningful with -d track_heap.
// Includes the selected entity and the visible gizmo (selection frame, three handles).
fn test_idle_frames_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	mut fr := EditorFrame{}
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		fr = e.frame(mut c, mut srv)
		c.end()
	}
	// Selection: click the center (hover, press, release); then idle frames.
	r := fr.scene
	sx, sy := e.cam.world_to_screen(r, 0, 0)
	for inp in [ui.Input{ mouse_x: sx, mouse_y: sy }, press_input(sx, sy), release_input(sx, sy)] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.sv.sel != none, 'gizmo test precondition: entity selected'
	assert e.ins.nhits > 0, 'inspector test precondition: the selected entity fields are drawn'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

fn press_input(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.down[0] = true
	inp.pressed[0] = true
	return inp
}

fn release_input(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.released[0] = true
	return inp
}

// Idle frames with 1,000 live entities (including the selected one) make no heap allocation.
fn test_idle_frames_zero_alloc_1000_entities() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 2048, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	mut sel := ecs.EntityID(0)
	for i in 0 .. 1000 {
		resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":${i % 40},"y":0},"Sprite":{"size":1}}}}') or {
			panic('no response')
		}
		if i == 500 {
			sel = protocol.response_entity(resp) or { panic('no id') }
		}
	}
	e.sv.sel = sel
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames also make no heap allocation while the unsaved-changes strip and an open path field are shown.
fn test_idle_frames_zero_alloc_with_strip_and_field() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}') or { panic('no response') }
	e.request_close()
	e.show_field(.open)
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.confirm == .close, 'strip must be open'
	assert e.file_field == .open, 'path field must be open'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames also make no heap allocation while the path is filled (loaded scene, name and hint copies).
fn test_idle_frames_zero_alloc_with_path() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c11_alloc_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut writer := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new(path)
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.load_error() == '', 'load error: ${e.load_error()}'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames also make no heap allocation while the "Add component" menu is open and a status bar error is visible.
fn test_idle_frames_zero_alloc_with_open_menu_and_error() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":4}}}}') or {
		panic('no response')
	}
	e.sv.sel = protocol.response_entity(resp) or { panic('no id') }
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	btn := e.add_component_rect(&c) or { panic('no add button') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	for inp in [ui.Input{ mouse_x: x, mouse_y: y }, press_input(x, y), release_input(x, y), ui.Input{ mouse_x: -1, mouse_y: -1 }, ui.Input{ mouse_x: -1, mouse_y: -1 }] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert c.menu_open(), 'menu must be open'
	e.flash_error('request failed: ', 'sample error')
	assert e.flash_text() != '', 'error must be visible in the status bar'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames also make no heap allocation while the script component (5 field types) is selected.
fn test_idle_frames_zero_alloc_with_script_component() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"},{"name":"target","type":"entity"},{"name":"kind","type":"symbol"}]}}') or {
		panic('no response')
	}
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{},"Health":{"hp":75,"armor":3,"alive":true,"target":null,"kind":7}}}}') or {
		panic('no response')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('no id') }))
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames make no allocation while two scripts are loaded (one with a compile error, one with a runtime error), drawing the compile error lines and hints.
fn test_idle_frames_zero_alloc_with_scripts() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	pa := os.join_path(os.temp_dir(), 'vcore_alloc_a_${os.getpid()}.vs').replace('\\', '/')
	pb := os.join_path(os.temp_dir(), 'vcore_alloc_b_${os.getpid()}.vs').replace('\\', '/')
	defer {
		srv.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	os.write_file(pa, '@event on_tick(e) with Body {\n for true {\n }\n}\n') or { panic(err) }
	os.write_file(pb, '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.5\n}\n') or { panic(err) }
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"spin","path":"${pa}"}}') or {
		panic('no response')
	}
	srv.handle('{"jsonrpc":"2.0","id":2,"method":"script.load","params":{"name":"good","path":"${pb}"}}') or {
		panic('no response')
	}
	// Compile error: break the second script and reload it (the previous version stays, the error is visible).
	os.write_file(pb, '@event on_tick(e) with Body, Sprit {\n e.Sprite.g = 0.5\n}\n') or { panic(err) }
	srv.handle('{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"good"}}') or {
		panic('no response')
	}
	srv.handle('{"jsonrpc":"2.0","id":4,"method":"entity.spawn","params":{"components":{"Body":{},"Sprite":{"size":1}}}}') or {
		panic('no response')
	}
	srv.handle('{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":3}}') or { panic('no response') }
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	// First frames warm up: the script list, error texts, schema.script descriptions and the first poll.
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.script_count() == 2
	// Select the script with the compile error: its error lines and hints are drawn too.
	r := e.script_row_rect('good') or { panic('no row') }
	for inp in [ui.Input{ mouse_x: r.x + r.w / 2, mouse_y: r.y + r.h / 2 }, press_input(r.x + r.w / 2, r.y + r.h / 2), release_input(r.x + r.w / 2, r.y + r.h / 2)] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	for k in 0 .. 4 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(100 + k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.script_selected() == 'good'
	assert e.script_error_text(0) != '', 'the selected script compile error must be visible'
	before := memory.heap_alloc_count()
	// 200 frames * 16 ms = 3.2 s; the tick does not change, so there is no poll (the poll leak is measured in protocol/leak_test.v).
	for k in 200 .. 400 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Idle frames make no heap allocation while the Protocol menu and the command reference overlay are open (data loads on first open).
fn test_idle_frames_zero_alloc_with_protocol_menu_and_reference() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	idle := ui.Input{
		mouse_x: -1
		mouse_y: -1
	}
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	// Menu closed.
	mut before := memory.heap_alloc_count()
	for k in 3 .. 103 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	// Open the menu.
	btn := e.protocol_menu_rect() or { panic('no menu button') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	for inp in [ui.Input{ mouse_x: x, mouse_y: y }, press_input(x, y), release_input(x, y), idle, idle] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert c.menu_open(), 'menu must be open'
	before = memory.heap_alloc_count()
	for k in 200 .. 300 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	assert c.menu_open(), 'menu must stay open during the measurement'
	// Open the command reference (data loads on this click), warm up, then measure.
	last := e.protocol_item_rect(7) or { panic('no last item') }
	lx := last.x + last.w / 2
	ly := last.y + last.h / 2
	for inp in [ui.Input{ mouse_x: lx, mouse_y: ly }, press_input(lx, ly), release_input(lx, ly), idle, idle, idle] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.reference_open()
	assert e.reference_count() > 0
	before = memory.heap_alloc_count()
	for k in 400 .. 500 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	assert e.reference_open(), 'overlay must stay open during the measurement'
}
