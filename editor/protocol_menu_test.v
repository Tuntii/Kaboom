module editor

import ecs
import os
import protocol
import sim
import ui

// Protokol menüsü ve G3 eşitliği testleri (M6c Görev 6): gerçek Server + Context, sentetik fare kareleri (GL yok).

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

// Üzerine gel, bas, bırak (üç kare).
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

// Menüyü açar, öğeyi tıklar; öğe konumları için menü açıkken iki boş kare geçer.
fn pm_pick(mut c ui.Context, mut e Editor, mut srv protocol.Server, item int) {
	pm_idle(mut c, mut e, mut srv, 3, 0)
	btn := e.protocol_menu_rect() or { panic('menü düğmesi yok') }
	pm_click(mut c, mut e, mut srv, btn)
	pm_idle(mut c, mut e, mut srv, 2, 1000)
	r := e.protocol_item_rect(item) or { panic('menü öğesi yok') }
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
	panic('menüde yok: ${method}')
}

fn pm_rpc(mut srv protocol.Server, method string) string {
	return (srv.handle('{"jsonrpc":"2.0","id":9,"method":"${method}"}') or { panic('yanit yok') }).clone()
}

fn test_g3_table_covers_every_command() {
	names := protocol.command_names()
	assert g3_table.len == names.len, '${g3_table.len} satır, ${names.len} komut'
	for n in names {
		mut found := 0
		for g in g3_table {
			if g.method == n {
				found++
				assert g.ui.len > 0
			}
		}
		assert found == 1, '${n}: tabloda ${found} satır'
	}
	for g in g3_table {
		assert g.method in names, '${g.method} protokolde yok'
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
		assert part.contains('Editör karşılığı'), '${n}: docs satırında Editör karşılığı yok'
	}
	// Her komutun docs satırı tablodaki karşılığı aynen taşır (yanlış ya da eski ad yakalanır).
	for g in g3_table {
		i := resp.index('"method":"${g.method}"') or { panic('${g.method} yok') }
		rest := resp[i + 10..]
		part := rest.all_before('"method":"')
		assert part.contains('Editör karşılığı: ' + g.ui), '${g.method}: docs karşılığı "${g.ui}" değil'
	}
}

fn test_path_prompt_captions_per_mode() {
	mut e := Editor.new('')
	for mode, want in {
		'screenshot': 'Ekran görüntüsü yolu (.png)'
		'record':     'Kayıt yolu (.vcrec)'
		'replay':     'Oynatılacak kayıt yolu (.vcrec)'
	} {
		e.file_field = match mode {
			'screenshot' { FileField.screenshot }
			'record' { FileField.record }
			else { FileField.replay }
		}
		assert e.field_caption() == want, '${mode}: ${e.field_caption()}'
	}
	e.file_field = .script_load
	assert e.field_caption() == 'Betik yolu (.vs)'
	e.file_field = .save
	assert e.field_caption() == ''
}

fn pm_spawn_selected(mut e Editor, mut srv protocol.Server) {
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":6}}}}') or {
		panic('yanit yok')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('kimlik yok') }))
}

fn pm_center(c &ui.Context) (f32, f32) {
	r := c.last_rect('scene') or { panic('sahne yok') }
	return r.x + r.w / 2, r.y + r.h / 2
}

// Başvuru kaplaması açıkken üstüne tıklamak seçimi, tekerlek kamerayı değiştirmez; panel sahne içinde kalır.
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
	r := e.reference_rect() or { panic('kaplama yok') }
	sc := c.last_rect('scene') or { panic('sahne yok') }
	assert r.x >= sc.x && r.x + r.w <= sc.x + sc.w + 0.5, 'panel sahneyi aşmamalı: ${r} / ${sc}'
	cx, cy := pm_center(&c)
	assert cx > r.x && cx < r.x + r.w && cy > r.y && cy < r.y + r.h
	has0, sel0 := e.sv.selected()
	assert has0
	vh := e.cam.view_h
	// Boş bir yere (sprite dışı) tıkla: engel yoksa seçim düşerdi.
	pm_click(mut c, mut e, mut srv, ui.Rect{ x: cx + 200, y: cy + 100, w: 2, h: 2 })
	has1, sel1 := e.sv.selected()
	assert has1 && sel1 == sel0, 'kaplama üstündeki tıklama seçimi değiştirmemeli'
	mut w := pm_mouse(cx, cy, false, false, false)
	w.wheel_y = 3
	pm_frame(mut c, mut e, mut srv, w)
	assert e.cam.view_h == vh, 'kaplama üstündeki tekerlek kamerayı değiştirmemeli'
	// Esc yalnız kaplamayı kapatır.
	mut esc := ui.Input{ mouse_x: -1, mouse_y: -1 }
	esc.keys[0] = .escape
	esc.key_count = 1
	pm_frame(mut c, mut e, mut srv, esc)
	assert !e.reference_open()
}

// Protokol menüsü açıkken (öğesi sahne üstüne düşer) bir öğeye tıklamak seçimi düşürmez.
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
	btn := e.protocol_menu_rect() or { panic('menü düğmesi yok') }
	pm_click(mut c, mut e, mut srv, btn)
	pm_idle(mut c, mut e, mut srv, 2, 1000)
	r := e.protocol_item_rect(0) or { panic('menü öğesi yok') }
	sc := c.last_rect('scene') or { panic('sahne yok') }
	assert r.x + r.w / 2 > sc.x, 'öğe sahne üstünde olmalı (test koşulu)'
	pm_click(mut c, mut e, mut srv, r)
	has, _ := e.sv.selected()
	assert has, 'menü öğesi tıklaması seçimi düşürmemeli'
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
	assert e.note_text().contains('temas'), e.note_text()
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
		panic('yanit yok')
	}
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	assert srv.world().alive_count() == 1, 'onaydan önce sıfırlanmamalı'
	// Vazgeç: şerit kapanır, dünya yerinde.
	c.push_id(1)
	cancel := c.last_rect('Vazgeç') or { panic('Vazgeç yok') }
	c.pop_id()
	pm_click(mut c, mut e, mut srv, cancel)
	pm_idle(mut c, mut e, mut srv, 2, 3000)
	assert e.confirm == .idle
	assert srv.world().alive_count() == 1
	// Tekrar iste, onayla.
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	c.push_id(1)
	ok := c.last_rect('Sıfırla') or { panic('Sıfırla yok') }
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
		panic('yanit yok')
	}
	pm_pick(mut c, mut e, mut srv, pm_item('record.start'))
	assert e.note_text().contains('kayıt'), e.note_text()
	srv.handle('{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":5}}') or { panic('yanit yok') }
	pm_pick(mut c, mut e, mut srv, pm_item('record.stop'))
	assert e.file_field == .record
	e.field.set(p)
	e.field_commit(mut srv)
	assert os.exists(p), 'kayıt yazılmadı: ${e.flash_text()}'
	live := pm_rpc(mut srv, 'sim.state_hash')
	hi := live.index('0x') or { panic('hash yok') }
	hash := live[hi..hi + 18]
	assert e.note_text().contains(hash), '${e.note_text()} / ${hash}'
	pm_pick(mut c, mut e, mut srv, pm_item('replay.run'))
	assert e.file_field == .replay
	e.field.set(p)
	e.field_commit(mut srv)
	assert e.note_text().contains(hash), '${e.note_text()} / ${hash}'
	assert e.note_text().contains('oynat'), e.note_text()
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
	// Test sunucusunda kanca yok: hata görünür, alan açık kalır (süreç düzeyi başarı tests/editor_scenario_test.v'de).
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
	r := e.reference_rect() or { panic('kaplama yok') }
	assert r.w > 300 && r.h > 200
	cl := e.reference_close_rect() or { panic('kapat yok') }
	pm_click(mut c, mut e, mut srv, cl)
	pm_idle(mut c, mut e, mut srv, 2, 5000)
	assert !e.reference_open()
	assert e.reference_rect() == none
}

// Başvuru kaplaması açıkken kısayollar (Delete, F5, F10, F) arkadaki dünyaya işlemez; kapanınca Delete yine çalışır.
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
	assert srv.world().is_alive(id), 'Delete kaplama altında varlığı silmemeli'
	assert srv.paused(), 'F5 kaplama altında oynatmamalı'
	assert srv.tick() == tick, 'F10 kaplama altında adım atmamalı'
	assert e.cam.view_h == vh, 'F kaplama altında kadraj değiştirmemeli'
	// Kaplama kapanınca Delete çalışır.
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

// Sıfırlama sahne yolunu temizler: sonraki Kaydet yol sorar, diskteki sahne boş dünyayla ezilmez.
fn test_reset_clears_scene_path_so_save_asks() {
	mut srv := pm_server()
	p := pm_path('scn')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	os.write_file(p, 'orijinal') or { panic(err) }
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	pm_idle(mut c, mut e, mut srv, 3, 0)
	e.path.set(p)
	e.sync_shown()
	pm_pick(mut c, mut e, mut srv, pm_item('sim.reset'))
	assert e.confirm == .reset
	c.push_id(1)
	ok := c.last_rect('Sıfırla') or { panic('Sıfırla yok') }
	c.pop_id()
	pm_click(mut c, mut e, mut srv, ok)
	pm_idle(mut c, mut e, mut srv, 2, 4000)
	assert e.path.len == 0, 'sıfırlama sahne yolunu temizlemeli'
	e.save_click(mut srv)
	assert e.file_field == .save
	assert os.read_file(p) or { '' } == 'orijinal'
}

// Dar pencerede başvuru kaplaması sahne dikdörtgenini aşmaz; Parametreler sütunu sığmayınca gizlenir.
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
	r := e.reference_rect() or { panic('kaplama yok') }
	sc := c.last_rect('scene') or { panic('sahne yok') }
	assert sc.w < 300, 'test koşulu: dar sahne ${sc.w}'
	assert r.x >= sc.x - 0.5 && r.x + r.w <= sc.x + sc.w + 0.5, 'panel sahneyi aşmamalı: ${r} / ${sc}'
	assert !e.reference_params_shown()
	// Geniş pencerede sütun geri gelir.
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
	assert srv.world().alive_count() == n, 'Ctrl+D kaplama altında çoğaltmamalı'
	mut esc := ui.Input{ mouse_x: -1, mouse_y: -1 }
	esc.keys[0] = .escape
	esc.key_count = 1
	pm_frame(mut c, mut e, mut srv, esc)
	assert !e.reference_open()
	pm_frame(mut c, mut e, mut srv, inp)
	assert srv.world().alive_count() == n + 1
}
