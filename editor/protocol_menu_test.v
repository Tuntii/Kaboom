module editor

import ecs
import os
import protocol
import sim
import ui

// Protocol menu and G3 parity tests (M6c Task 6): real Server + Context, synthetic mouse frames (no GL).

fn pm_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn pm_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) {
	c.begin(inp, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	c.end()
}

fn pm_mouse(x f32, y f32, down bool, pressed bool, released bool) ui.Input {
	mut inp := ui.Input{
		mouse_x: x
		mouse_y: y
	}
	inp.down[0] = down
	inp.pressed[0] = pressed
	inp.released[0] = released
	return inp
}

// Hover, press, release (three frames).
fn pm_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, r ui.Rect) {
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	pm_frame(mut c, mut e, mut srv, pm_mouse(x, y, false, false, false))
	pm_frame(mut c, mut e, mut srv, pm_mouse(x, y, true, true, false))
	pm_frame(mut c, mut e, mut srv, pm_mouse(x, y, false, false, true))
}

fn pm_path(tag string) string {
	return os.join_path(os.temp_dir(), 'vcore_pm_${tag}_${os.getpid()}.vcrec').replace('\\', '/')
}

fn pm_idle(mut c ui.Context, mut e Editor, mut srv protocol.Server, n int, t0 f64) {
	for k in 0 .. n {
		pm_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: t0 + f64(k) * 16 })
	}
}

// Opens the menu and clicks an item; two empty frames pass while the menu is open, for the item positions.
fn pm_pick(mut c ui.Context, mut e Editor, mut srv protocol.Server, item int) {
	pm_idle(mut c, mut e, mut srv, 3, 0)
	btn := e.protocol_menu_rect() or { panic('no menu button') }
	pm_click(mut c, mut e, mut srv, btn)
	pm_idle(mut c, mut e, mut srv, 2, 1000)
	r := e.protocol_item_rect(item) or { panic('no menu item') }
	pm_click(mut c, mut e, mut srv, r)
	pm_idle(mut c, mut e, mut srv, 2, 2000)
}

fn pm_item(method string) int {
	mut k := 0
	for g in g3_table {
		if g.ui.starts_with(proto_prefix) {
			if g.method == method {
				return k
			}
			k++
		}
	}
	panic('not in the menu: ${method}')
}

fn pm_rpc(mut srv protocol.Server, method string) string {
	return (srv.handle('{"jsonrpc":"2.0","id":9,"method":"${method}"}') or { panic('no response') }).clone()
}

fn test_g3_table_covers_every_command() {
	names := protocol.command_names()
	assert g3_table.len == names.len, '${g3_table.len} rows, ${names.len} commands'
	for n in names {
		mut found := 0
		for g in g3_table {
			if g.method == n {
				found++
				assert g.ui.len > 0
			}
		}
		assert found == 1, '${n}: ${found} rows in the table'
	}
	for g in g3_table {
		assert g.method in names, '${g.method} is not in the protocol'
	}
}

fn test_every_doc_names_an_editor_counterpart() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	resp := pm_rpc(mut srv, 'schema.commands')
	parts := resp.split('"method":"')
	assert parts.len == protocol.command_names().len + 1
	for part in parts[1..] {
		n := part.all_before('"')
		assert part.contains('Editor equivalent'), '${n}: no Editor equivalent in the docs row'
	}
	// Each command's docs row carries its table equivalent verbatim (a wrong or old name is caught).
	for g in g3_table {
		i := resp.index('"method":"${g.method}"') or { panic('${g.method} missing') }
		rest := resp[i + 10..]
		part := rest.all_before('"method":"')
		assert part.contains('Editor equivalent: ' + g.ui), '${g.method}: docs equivalent is not "${g.ui}"'
	}
}

fn test_path_prompt_captions_per_mode() {
	mut e := Editor.new('')
	for mode, want in {
		'screenshot': 'Screenshot path (.png)'
		'record':     'Recording path (.vcrec)'
		'replay':     'Recording to play (.vcrec)'
	} {
		e.file_field = match mode {
			'screenshot' { FileField.screenshot }
			'record' { FileField.record }
			else { FileField.replay }
		}
		assert e.field_caption() == want, '${mode}: ${e.field_caption()}'
	}
	e.file_field = .script_load
	assert e.field_caption() == 'Script path (.vs)'
	e.file_field = .save
	assert e.field_caption() == ''
}

fn pm_spawn_selected(mut e Editor, mut srv protocol.Server) {
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":6}}}}') or {
		panic('no response')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('no id') }))
}

fn pm_center(c &ui.Context) (f32, f32) {
	r := c.last_rect('scene') or { panic('no scene') }
	return r.x + r.w / 2, r.y + r.h / 2
}

// With the command reference overlay open, a click on it does not change the selection and the wheel does not change the camera; the panel stays inside the scene.
fn test_reference_overlay_blocks_scene_input() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_pick(mut c, mut e, mut srv, pm_item('schema.commands'))
	assert e.reference_open()
	pm_spawn_selected(mut e, mut srv)
	pm_idle(mut c, mut e, mut srv, 3, 6000)
	r := e.reference_rect() or { panic('no overlay') }
	sc := c.last_rect('scene') or { panic('no scene') }
	assert r.x >= sc.x && r.x + r.w <= sc.x + sc.w + 0.5, 'panel must not overflow the scene: ${r} / ${sc}'
	cx, cy := pm_center(&c)
	assert cx > r.x && cx < r.x + r.w && cy > r.y && cy < r.y + r.h
	has0, sel0 := e.sv.selected()
	assert has0
	vh := e.cam.view_h
	// Click an empty spot (outside sprites): without a blocker the selection would drop.
	pm_click(mut c, mut e, mut srv, ui.Rect{ x: cx + 200, y: cy + 100, w: 2, h: 2 })
	has1, sel1 := e.sv.selected()
	assert has1 && sel1 == sel0, 'a click over the overlay must not change the selection'
	mut w := pm_mouse(cx, cy, false, false, false)
	w.wheel_y = 3
	pm_frame(mut c, mut e, mut srv, w)
	assert e.cam.view_h == vh, 'the wheel over the overlay must not change the camera'
	// Esc closes only the overlay.
	mut esc := ui.Input{ mouse_x: -1, mouse_y: -1 }
	esc.keys[0] = .escape
	esc.key_count = 1
	pm_frame(mut c, mut e, mut srv, esc)
	assert !e.reference_open()
}

// With the Protocol menu open (its item falls over the scene), clicking an item does not drop the selection.
fn test_open_menu_does_not_click_through_to_scene() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_idle(mut c, mut e, mut srv, 3, 0)
	pm_spawn_selected(mut e, mut srv)
	btn := e.protocol_menu_rect() or { panic('no menu button') }
	pm_click(mut c, mut e, mut srv, btn)
	pm_idle(mut c, mut e, mut srv, 2, 1000)
	r := e.protocol_item_rect(0) or { panic('no menu item') }
	sc := c.last_rect('scene') or { panic('no scene') }
	assert r.x + r.w / 2 > sc.x, 'the item must be over the scene (test precondition)'
	pm_click(mut c, mut e, mut srv, r)
	has, _ := e.sv.selected()
	assert has, 'clicking a menu item must not drop the selection'
}

fn test_menu_state_hash_note() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_pick(mut c, mut e, mut srv, pm_item('sim.state_hash'))
	assert e.note_text().contains('0x'), e.note_text()
	pm_pick(mut c, mut e, mut srv, pm_item('sim.physics_stats'))
	assert e.note_text().contains('contact'), e.note_text()
}

fn test_menu_reset_needs_confirm() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{}}}}') or {
		panic('no response')
	}
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	assert srv.world().alive_count() == 1, 'must not reset before confirmation'
	// Cancel: the strip closes, the world stays in place.
	c.push_id(1)
	cancel := c.last_rect('Cancel') or { panic('no Cancel') }
	c.pop_id()
	pm_click(mut c, mut e, mut srv, cancel)
	pm_idle(mut c, mut e, mut srv, 2, 3000)
	assert e.confirm == .idle
	assert srv.world().alive_count() == 1
	// Request again, confirm.
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	c.push_id(1)
	ok := c.last_rect('Reset') or { panic('no Reset') }
	c.pop_id()
	pm_click(mut c, mut e, mut srv, ok)
	pm_idle(mut c, mut e, mut srv, 2, 4000)
	assert e.confirm == .idle
	assert srv.world().alive_count() == 0
}

fn test_menu_record_and_replay() {
	mut srv := pm_server()
	p := pm_path('rec')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{},"Body":{"vx":1}}}}') or {
		panic('no response')
	}
	pm_pick(mut c, mut e, mut srv, pm_item('record.start'))
	assert e.note_text().contains('recording'), e.note_text()
	srv.handle('{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":5}}') or { panic('no response') }
	pm_pick(mut c, mut e, mut srv, pm_item('record.stop'))
	assert e.file_field == .record
	e.field.set(p)
	e.field_commit(mut srv)
	assert os.exists(p), 'recording not written: ${e.flash_text()}'
	live := pm_rpc(mut srv, 'sim.state_hash')
	hi := live.index('0x') or { panic('no hash') }
	hash := live[hi..hi + 18]
	assert e.note_text().contains(hash), '${e.note_text()} / ${hash}'
	pm_pick(mut c, mut e, mut srv, pm_item('replay.run'))
	assert e.file_field == .replay
	e.field.set(p)
	e.field_commit(mut srv)
	assert e.note_text().contains(hash), '${e.note_text()} / ${hash}'
	assert e.note_text().contains('play'), e.note_text()
}

fn test_screenshot_prompt_without_renderer_flashes_error() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_pick(mut c, mut e, mut srv, pm_item('capture.screenshot'))
	assert e.file_field == .screenshot
	e.field.set(pm_path('shot'))
	e.field_commit(mut srv)
	// The test server has no hook: the error is visible and the field stays open (process-level success is in tests/editor_scenario_test.v).
	assert e.flash_text() != ''
	assert e.file_field == .screenshot
}

fn test_command_reference_overlay_lists_methods() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	assert !e.reference_open()
	pm_pick(mut c, mut e, mut srv, pm_item('schema.commands'))
	assert e.reference_open()
	names := protocol.command_names()
	assert e.reference_count() == names.len
	for i, n in names {
		assert e.reference_method(i) == n
	}
	r := e.reference_rect() or { panic('no overlay') }
	assert r.w > 300 && r.h > 200
	cl := e.reference_close_rect() or { panic('no close button') }
	pm_click(mut c, mut e, mut srv, cl)
	pm_idle(mut c, mut e, mut srv, 2, 5000)
	assert !e.reference_open()
	assert e.reference_rect() == none
}

// While the reference overlay is open, shortcuts (Delete, F5, F10, F) do not act on the world behind it; Delete works again after it closes.
fn test_reference_overlay_blocks_shortcuts() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_pick(mut c, mut e, mut srv, pm_item('schema.commands'))
	assert e.reference_open()
	pm_spawn_selected(mut e, mut srv)
	pm_idle(mut c, mut e, mut srv, 3, 6000)
	has, id := e.sv.selected()
	assert has
	assert srv.paused()
	tick := srv.tick()
	vh := e.cam.view_h
	for k in [ui.Key.delete, .f5, .f10, .f] {
		mut inp := ui.Input{ mouse_x: -1, mouse_y: -1 }
		inp.keys[0] = k
		inp.key_count = 1
		pm_frame(mut c, mut e, mut srv, inp)
	}
	assert srv.world().is_alive(id), 'Delete must not delete the entity under the overlay'
	assert srv.paused(), 'F5 must not play under the overlay'
	assert srv.tick() == tick, 'F10 must not step under the overlay'
	assert e.cam.view_h == vh, 'F must not change the framing under the overlay'
	// Delete works again after the overlay closes.
	mut esc := ui.Input{ mouse_x: -1, mouse_y: -1 }
	esc.keys[0] = .escape
	esc.key_count = 1
	pm_frame(mut c, mut e, mut srv, esc)
	assert !e.reference_open()
	mut del := ui.Input{ mouse_x: -1, mouse_y: -1 }
	del.keys[0] = .delete
	del.key_count = 1
	pm_frame(mut c, mut e, mut srv, del)
	assert !srv.world().is_alive(id)
}

// Reset clears the scene path: the next Save asks for a path, and the scene on disk is not overwritten by the empty world.
fn test_reset_clears_scene_path_so_save_asks() {
	mut srv := pm_server()
	p := pm_path('scn')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	os.write_file(p, 'original') or { panic(err) }
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_idle(mut c, mut e, mut srv, 3, 0)
	e.path.set(p)
	e.sync_shown()
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	c.push_id(1)
	ok := c.last_rect('Reset') or { panic('no Reset') }
	c.pop_id()
	pm_click(mut c, mut e, mut srv, ok)
	pm_idle(mut c, mut e, mut srv, 2, 4000)
	assert e.path.len == 0, 'reset must clear the scene path'
	e.save_click(mut srv)
	assert e.file_field == .save
	assert os.read_file(p) or { '' } == 'original'
}

// In a narrow window the reference overlay does not exceed the scene rectangle; the Parameters column is hidden when it does not fit.
fn test_reference_overlay_narrow_window() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 800, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	e.pm_open_reference(mut srv)
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: 100 + f64(k) * 16 }, 800, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	r := e.reference_rect() or { panic('no overlay') }
	sc := c.last_rect('scene') or { panic('no scene') }
	assert sc.w < 300, 'test precondition: narrow scene ${sc.w}'
	assert r.x >= sc.x - 0.5 && r.x + r.w <= sc.x + sc.w + 0.5, 'panel must not overflow the scene: ${r} / ${sc}'
	assert !e.reference_params_shown()
	// In a wide window the column returns.
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: 200 + f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.reference_params_shown()
}

fn test_ctrl_d_blocked_under_reference_overlay() {
	mut srv := pm_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_pick(mut c, mut e, mut srv, pm_item('schema.commands'))
	assert e.reference_open()
	pm_spawn_selected(mut e, mut srv)
	pm_idle(mut c, mut e, mut srv, 3, 6000)
	n := srv.world().alive_count()
	mut inp := ui.Input{ mouse_x: -1, mouse_y: -1, ctrl: true }
	inp.keys[0] = .d
	inp.key_count = 1
	pm_frame(mut c, mut e, mut srv, inp)
	assert srv.world().alive_count() == n, 'Ctrl+D must not duplicate under the overlay'
	mut esc := ui.Input{ mouse_x: -1, mouse_y: -1 }
	esc.keys[0] = .escape
	esc.key_count = 1
	pm_frame(mut c, mut e, mut srv, esc)
	assert !e.reference_open()
	pm_frame(mut c, mut e, mut srv, inp)
	assert srv.world().alive_count() == n + 1
}
