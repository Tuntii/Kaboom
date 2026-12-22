module editor

import os
import ui
import ecs
import protocol
import sim

// Each test sets up its own Server and Context (helpers are in this file: one compile per file).
fn edt_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

// One synthetic frame: the layout is built, the editor draws, the layout is kept as the previous frame.
fn edt_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) EditorFrame {
	c.begin(inp, 1440, 900, 1.0)
	fr := e.frame(mut c, mut srv)
	c.end()
	return fr
}

// Click a button: hover, press, release (three frames). The position is read from the previous frame's layout.
fn edt_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, label string) {
	r := c.last_rect(label) or { panic('no button: ${label}') }
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: x, mouse_y: y })
	mut down := ui.Input{ mouse_x: x, mouse_y: y }
	down.down[0] = true
	down.pressed[0] = true
	edt_frame(mut c, mut e, mut srv, down)
	mut up := ui.Input{ mouse_x: x, mouse_y: y }
	up.released[0] = true
	edt_frame(mut c, mut e, mut srv, up)
}

fn edt_key(k ui.Key) ui.Input {
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1 }
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

fn test_play_pause_step_send_protocol() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert srv.paused(), 'the editor sends sim.pause on open'
	edt_click(mut c, mut e, mut srv, 'Play')
	assert !srv.paused(), 'play sends sim.resume'
	edt_click(mut c, mut e, mut srv, 'Step')
	assert srv.tick() == 1, 'step sends sim.step n=1'
	edt_click(mut c, mut e, mut srv, 'Pause')
	assert srv.paused(), 'pause sends sim.pause'
}

fn test_shortcuts_ignored_when_keyboard_captured() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	// Check: with no field present, F5 plays.
	edt_frame(mut c, mut e, mut srv, edt_key(.f5))
	assert !srv.paused(), 'F5 plays when no field exists'
	// A text field gets focus; the field is drawn every frame (at the top of the layout, before the editor layout).
	mut buf := ui.TextBuf{}
	c.begin(ui.Input{ mouse_x: -1, mouse_y: -1 }, 1440, 900, 1.0)
	c.text_field('name', mut buf, 200)
	e.frame(mut c, mut srv)
	c.end()
	r := c.last_rect('name') or { panic('no field') }
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	mut hover := ui.Input{ mouse_x: x, mouse_y: y }
	mut press := ui.Input{ mouse_x: x, mouse_y: y }
	press.down[0] = true
	press.pressed[0] = true
	mut release := ui.Input{ mouse_x: x, mouse_y: y }
	release.released[0] = true
	for inp in [hover, press, release] {
		c.begin(inp, 1440, 900, 1.0)
		c.text_field('name', mut buf, 200)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert c.keyboard_captured(), 'keyboard is captured when the field has focus'
	// While captured, F5 is ignored: the pause state does not change.
	before := srv.paused()
	c.begin(edt_key(.f5), 1440, 900, 1.0)
	c.text_field('name', mut buf, 200)
	e.frame(mut c, mut srv)
	c.end()
	assert srv.paused() == before, 'F5 must not work while the keyboard is captured'
}

fn test_status_bar_counts() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}') or { panic('no response') }
	srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}') or { panic('no response') }
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	s := e.status_text()
	assert s.contains('2 entities'), 'status: ${s}'
	assert s.contains('tick 0 '), 'status: ${s}'
	assert s.contains('paused'), 'status: ${s}'
}

// The fps measured from frame time (EMA) is shown as an integer: a 20 ms frame interval gives 50 fps.
fn test_fps_measured_from_frame_times() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	for k in 0 .. 6 {
		edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 20 })
	}
	assert e.status_text().contains('50 fps'), 'status: ${e.status_text()}'
}

// Layout: the scene area is a non-zero rectangle; camera at 0,0 and view height 40.
fn test_frame_reports_scene_rect_and_camera() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert fr.scene.w > 0 && fr.scene.h > 0, 'scene area: ${fr.scene}'
	assert fr.cam_cx == 0 && fr.cam_cy == 0 && fr.cam_view_h == 40
}

// Request builder: text values are escaped in JSON, numbers are written signed, an overflowing line returns empty.
fn test_req_buf_escapes_and_bounds() {
	mut r := ReqBuf{}
	r.begin('scene.load')
	r.param_str('path', 'C:\\a"b')
	r.param_int('n', -12)
	assert r.end() == '{"jsonrpc":"2.0","id":1,"method":"scene.load","params":{"path":"C:\\\\a\\"b","n":-12}}'

	mut long := ReqBuf{}
	long.begin('scene.load')
	long.param_str('path', 'a'.repeat(1100))
	assert long.end() == ''
}

// INT_MIN: the negative sign is written without overflow.
fn test_req_buf_int_min() {
	mut r := ReqBuf{}
	r.begin('sim.step')
	r.param_int('n', -2147483648)
	assert r.end() == '{"jsonrpc":"2.0","id":1,"method":"sim.step","params":{"n":-2147483648}}'
}

// A scene file that exists but cannot be loaded: the load error is shown on the first frame and the path is cleared, so
// the file is not overwritten.
// For a missing file see test_missing_scene_starts_empty_with_path (final_fix_test.v).
fn test_invalid_scene_file_shows_load_error() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_bad_${os.getpid()}.vscene'
	os.write_file(path, 'this is not a scene') or { panic(err) }
	defer {
		os.rm(path) or {}
	}
	mut e := Editor.new(path)
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.load_error().contains('could not load scene'), 'error: ${e.load_error()}'
	assert e.file_label() == 'New scene', 'file name must be cleared: ${e.file_label()}'
}

// Valid scene: no load error, and the world is built from the entities in the scene.
fn test_valid_scene_loads_without_error() {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c5_ok_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut writer := edt_server()
	call_spawn := writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}') or { panic('no response') }
	assert call_spawn.contains('"entity"')
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()

	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new(path)
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.load_error() == '', 'there must be no error: ${e.load_error()}'
	assert srv.world().alive_count() == 1
}

// f32 text: %.9g; whole numbers have no decimal point; decimals and one third read back bit-exact (9 digits); a
// non-finite value builds no request.
fn test_req_buf_f32_and_entity_text() {
	mut r := ReqBuf{}
	r.begin('component.set')
	r.param_entity('entity', ecs.make_entity(7, 2))
	r.param_f32('a', 100)
	r.param_f32('b', 0.1)
	r.param_f32('c', f32(1) / f32(3))
	r.param_f32('d', -2.5)
	assert r.end() == '{"jsonrpc":"2.0","id":1,"method":"component.set","params":{"entity":8589934599,"a":100,"b":0.1,"c":0.33333334,"d":-2.5}}'
	assert f32(0.33333334) == f32(1) / f32(3), 'short text reads back the f32 value'
	// Same format as the protocol's f32_text (same values, same text).
	for v in [f32(0.1), f32(1) / f32(3), f32(12345.678), f32(1e-7), f32(-2.5), f32(3e38), f32(100), f32(-7), f32(0)] {
		mut q := ReqBuf{}
		q.begin('component.set')
		q.param_f32('v', v)
		assert q.end().contains('"v":${protocol.f32_text(v)}}'), 'format: ${protocol.f32_text(v)}'
	}

	mut bad := ReqBuf{}
	bad.begin('component.set')
	zero := f32(0)
	bad.param_f32('v', zero / zero)
	assert bad.end() == '', 'NaN builds no request'
}

// The status text cut is at a UTF-8 code point boundary: a multi-byte letter is not split in the middle.
fn test_put_str_respects_utf8_boundary() {
	mut buf := [status_cap]u8{}
	s := 'a'.repeat(159) + 'ş' // ş is two bytes: 159 + 2 = 161 > 160
	n := put_str(mut buf, 0, s)
	assert n == 159, 'the boundary must step back: ${n}'
	assert buf[158] == `a`
}

// The toolbar shows only the file name (the path is in the hint); the separator can be / or \.
fn test_toolbar_shows_basename() {
	assert Editor.new('a/b/c.vscene').file_label() == 'c.vscene'
	assert Editor.new('a\\b\\c.vscene').file_label() == 'c.vscene'
	assert Editor.new('c.vscene').file_label() == 'c.vscene'
	assert Editor.new('').file_label() == 'New scene'
}

// When a scene loads, the camera frames all sprites with a 15% margin (one edge touches the boundary).
fn test_frame_all_on_load() {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c11_frame_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut writer := edt_server()
	for line in edt_sprite_lines() {
		writer.handle(line) or { panic('no response') }
	}
	writer.handle('{"jsonrpc":"2.0","id":9,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()

	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new(path)
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.load_error() == '', 'there must be no error: ${e.load_error()}'
	assert e.cam.view_h < cam_view_h, 'camera must zoom in: ${e.cam.view_h}'
	r := fr.scene
	// Sprite screen boxes: world center ± size/2, with the camera scale.
	k := e.cam.px_per_unit(r)
	mut x0 := f32(1e9)
	mut y0 := f32(1e9)
	mut x1 := f32(-1e9)
	mut y1 := f32(-1e9)
	boxes := [[f32(-9), f32(-4), f32(3)], [f32(6), f32(5), f32(2)], [f32(0), f32(0), f32(1)]]
	for s in boxes {
		sx, sy := e.cam.world_to_screen(r, s[0], s[1])
		h := s[2] * k / 2
		x0 = if sx - h < x0 { sx - h } else { x0 }
		x1 = if sx + h > x1 { sx + h } else { x1 }
		y0 = if sy - h < y0 { sy - h } else { y0 }
		y1 = if sy + h > y1 { sy + h } else { y1 }
	}
	m := f32(0.15)
	assert x0 >= r.x + m * r.w - 1e-2 && x1 <= r.x + r.w - m * r.w + 1e-2, 'horizontal overflow: ${x0}..${x1} scene ${r}'
	assert y0 >= r.y + m * r.h - 1e-2 && y1 <= r.y + r.h - m * r.h + 1e-2, 'vertical overflow: ${y0}..${y1} scene ${r}'
	touch := [x0 - (r.x + m * r.w), r.x + r.w - m * r.w - x1, y0 - (r.y + m * r.h), r.y + r.h - m * r.h - y1]
	mut best := f32(1e9)
	for t in touch {
		if t < best {
			best = t
		}
	}
	assert best < 1.5, 'at least one edge must sit at the 15% boundary: ${touch}'
}

// F: frames the selection (all of them if nothing is selected).
fn test_f_frames_selection() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	for line in edt_sprite_lines() {
		srv.handle(line) or { panic('no response') }
	}
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	// No selection: the center of all sprites (-10.5..7, -5.5..6).
	edt_frame(mut c, mut e, mut srv, edt_key(.f))
	assert edt_close(e.cam.cx, -1.75) && edt_close(e.cam.cy, 0.25), 'all must be framed: ${e.cam.cx},${e.cam.cy}'
	// Selection present: only that sprite (center -9,-4; size 3).
	first := srv.world().store(ecs.sprite_id).index_at(0)
	e.sv.sel = srv.world().entities().handle_at(first)
	edt_frame(mut c, mut e, mut srv, edt_key(.f))
	assert edt_close(e.cam.cx, -9) && edt_close(e.cam.cy, -4), 'selected must be framed: ${e.cam.cx},${e.cam.cy}'
	assert e.cam.view_h < 6, 'camera must zoom in on the selected sprite: ${e.cam.view_h}'
}

fn edt_close(a f32, b f32) bool {
	d := if a > b { a - b } else { b - a }
	return d < 1e-3
}

// Three sprites (Transform + Sprite): (-9,-4,3), (6,5,2), (0,0,1).
fn edt_sprite_lines() []string {
	return [
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":-9,"y":-4},"Sprite":{"size":3}}}}',
		'{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":6,"y":5},"Sprite":{"size":2}}}}',
		'{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":1}}}}',
	]
}

// Long name: the name box is drawn at most ui.file_name_max_w wide (end cut with …).
fn test_toolbar_truncates_long_name() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	long := 'a'.repeat(160) + '.vscene'
	mut e := Editor.new('docs/' + long)
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	r := c.last_rect('file_name') or { panic('no name box') }
	assert r.w <= ui.file_name_max_w + 1e-3, 'name box width: ${r.w}'
	assert r.w > 0
}

// Agent scene.load (not the editor's own load): the next editor frame frames all sprites.
fn test_agent_load_frames_all() {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c11_agent_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut writer := edt_server()
	for line in edt_sprite_lines() {
		writer.handle(line) or { panic('no response') }
	}
	writer.handle('{"jsonrpc":"2.0","id":9,"method":"scene.save","params":{"path":"${path}"}}') or { panic('no response') }
	writer.close()

	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.cam.view_h == cam_view_h, 'camera must not change before the load'
	srv.handle('{"jsonrpc":"2.0","id":10,"method":"scene.load","params":{"path":"${path}"}}') or { panic('no response') }
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	fr := edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.cam.view_h < cam_view_h, 'agent load should zoom the camera: ${e.cam.view_h}'
	assert edt_close(fr.cam_cx, -1.75) && edt_close(fr.cam_cy, 0.25), 'agent load should frame all sprites: ${fr.cam_cx},${fr.cam_cy}'
}

// Path copy: name and hint are refreshed on every path change; the copy and the path match on every frame.
fn test_name_copy_tracks_path_changes() {
	mut srv := edt_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	e.path.set('a/b.vscene')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.shown_str() == 'a/b.vscene'
	e.path.set('c/d.vscene')
	edt_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert e.shown_str() == 'c/d.vscene', 'copy should refresh: ${e.shown_str()}'
	assert label_of(e.shown_str()) == 'd.vscene'
}
