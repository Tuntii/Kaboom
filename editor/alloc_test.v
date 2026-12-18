module editor

import memory
import os
import protocol
import sim
import ecs
import ui

// Boşta (girdi ve istek yok) editör karesi kararlı durumda heap tahsisi yapmaz; -d track_heap ile anlamlıdır.
// Seçili varlık ve görünür gizmo (seçim çerçevesi, üç tutamaç) dahildir.
fn test_idle_frames_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
		panic('yanit yok')
	}
	mut fr := EditorFrame{}
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		fr = e.frame(mut c, mut srv)
		c.end()
	}
	// Seçim: merkeze tıklama (üzerine gel, bas, bırak); sonra boşta kareler.
	r := fr.scene
	sx, sy := e.cam.world_to_screen(r, 0, 0)
	for inp in [ui.Input{ mouse_x: sx, mouse_y: sy }, press_input(sx, sy), release_input(sx, sy)] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.sv.sel != none, 'gizmo testinin önkoşulu: varlık seçili'
	assert e.ins.nhits > 0, 'inspektör testinin önkoşulu: seçili varlığın alanları çizilir'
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

// 1.000 canlı varlıkla boşta kareler (seçili varlık dahil) heap tahsisi yapmaz.
fn test_idle_frames_zero_alloc_1000_entities() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
			panic('yanit yok')
		}
		if i == 500 {
			sel = protocol.response_entity(resp) or { panic('kimlik yok') }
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

// Kaydedilmemiş değişiklik şeridi ve açık yol alanı varken boşta kareler de heap tahsisi yapmaz.
fn test_idle_frames_zero_alloc_with_strip_and_field() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}') or { panic('yanit yok') }
	e.request_close()
	e.show_field(.open)
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.confirm == .close, 'şerit açık olmalı'
	assert e.file_field == .open, 'yol alanı açık olmalı'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Yol doluyken (yuklenmis sahne, ad ve ipucu kopyasi) bosta kareler de heap tahsisi yapmaz.
fn test_idle_frames_zero_alloc_with_path() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
		panic('yanit yok')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('yanit yok') }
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

// Açık "Bileşen ekle" menüsü ve görünür durum çubuğu hatası varken boşta kareler de heap tahsisi yapmaz.
fn test_idle_frames_zero_alloc_with_open_menu_and_error() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
		panic('yanit yok')
	}
	e.sv.sel = protocol.response_entity(resp) or { panic('kimlik yok') }
	for k in 0 .. 3 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	btn := e.add_component_rect(&c) or { panic('ekle dugmesi yok') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	for inp in [ui.Input{ mouse_x: x, mouse_y: y }, press_input(x, y), release_input(x, y), ui.Input{ mouse_x: -1, mouse_y: -1 }, ui.Input{ mouse_x: -1, mouse_y: -1 }] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert c.menu_open(), 'menü açık olmalı'
	e.flash_error('istek başarısız: ', 'örnek hata')
	assert e.flash_text() != '', 'durum çubuğunda hata görünmeli'
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Betik bileşeni (5 alan tipi) seçiliyken boşta kareler de heap tahsisi yapmaz.
fn test_idle_frames_zero_alloc_with_script_component() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
		panic('yanit yok')
	}
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{},"Health":{"hp":75,"armor":3,"alive":true,"target":null,"kind":7}}}}') or {
		panic('yanit yok')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('kimlik yok') }))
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

// İki betik (biri derleme hatalı, biri çalışma hatası veren) yüklüyken boşta kareler (derleme hatası satırları ve ipuçları çizilirken) tahsis etmez.
fn test_idle_frames_zero_alloc_with_scripts() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
		panic('yanit yok')
	}
	srv.handle('{"jsonrpc":"2.0","id":2,"method":"script.load","params":{"name":"good","path":"${pb}"}}') or {
		panic('yanit yok')
	}
	// Derleme hatası: ikinci betiği bozup yeniden yükle (önceki sürüm kalır, hata görünür).
	os.write_file(pb, '@event on_tick(e) with Body, Sprit {\n e.Sprite.g = 0.5\n}\n') or { panic(err) }
	srv.handle('{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"good"}}') or {
		panic('yanit yok')
	}
	srv.handle('{"jsonrpc":"2.0","id":4,"method":"entity.spawn","params":{"components":{"Body":{},"Sprite":{"size":1}}}}') or {
		panic('yanit yok')
	}
	srv.handle('{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":3}}') or { panic('yanit yok') }
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	// İlk kareler: betik listesi, hata metinleri, schema.script açıklamaları ve ilk yoklama ısınır.
	for k in 0 .. 10 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert e.script_count() == 2
	// Derleme hatalı betik seçilir: hata satırları ve ipuçları da çizilir.
	r := e.script_row_rect('good') or { panic('satır yok') }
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
	assert e.script_error_text(0) != '', 'seçili betiğin derleme hatası görünür'
	before := memory.heap_alloc_count()
	// 200 kare * 16 ms = 3,2 sn; tick değişmediği için yoklama yok (yoklamanın sızıntısı protocol/leak_test.v'de ölçülür).
	for k in 200 .. 400 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
}

// Boşta kareler: Protokol menüsü açıkken ve komut başvurusu kaplaması açıkken heap tahsisi yapmaz (veri açılışta bir kez yüklenir).
fn test_idle_frames_zero_alloc_with_protocol_menu_and_reference() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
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
	// Menü kapalı.
	mut before := memory.heap_alloc_count()
	for k in 3 .. 103 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	// Menüyü aç.
	btn := e.protocol_menu_rect() or { panic('menü düğmesi yok') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	for inp in [ui.Input{ mouse_x: x, mouse_y: y }, press_input(x, y), release_input(x, y), idle, idle] {
		c.begin(inp, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert c.menu_open(), 'menü açık olmalı'
	before = memory.heap_alloc_count()
	for k in 200 .. 300 {
		c.begin(ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		e.frame(mut c, mut srv)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	assert c.menu_open(), 'ölçüm boyunca menü açık kalmalı'
	// Komut başvurusunu aç (veri bu tıklamada yüklenir), ısın, sonra ölç.
	last := e.protocol_item_rect(7) or { panic('son öğe yok') }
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
	assert e.reference_open(), 'ölçüm boyunca kaplama açık kalmalı'
}
