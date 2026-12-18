module protocol

import os
import memory
import sim
import vscript

// Yanıtlar istek arenasında üretilir ve test tarafından serbest bırakılmaz. İstek satırları sabit
// literaldir, böylece döngünün kendisi V heap'inde iz bırakmaz; ölçülen artış protokolün kendisine aittir.
fn test_requests_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	spawn_line := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}'
	_ = s.handle(spawn_line) or { panic('yanıt yok') }
	get_line := '{"jsonrpc":"2.0","id":2,"method":"entity.get","params":{"entity":0}}'
	set_line := '{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":1}}'
	step_line := '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":1}}'
	schema_line := '{"jsonrpc":"2.0","id":5,"method":"schema.components"}'
	// Isınma: ilk isteklerin bir kerelik tahsisleri (sayaç kayıtları vb.) ölçümden önce yapılır.
	for _ in 0 .. 10 {
		_ = s.handle(get_line) or { panic('yanıt yok') }
		_ = s.handle(set_line) or { panic('yanıt yok') }
		_ = s.handle(step_line) or { panic('yanıt yok') }
		_ = s.handle(schema_line) or { panic('yanıt yok') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(get_line) or { panic('yanıt yok') }
		_ = s.handle(set_line) or { panic('yanıt yok') }
		_ = s.handle(step_line) or { panic('yanıt yok') }
		_ = s.handle(schema_line) or { panic('yanıt yok') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'canli tahsis artisi: ${growth}'
}

// Geri alma, yineleme, kaydetme ve yükleme de istek başına V heap tahsisi bırakmamalı: M4c Ctrl+Z/Ctrl+S'i saatlerce çağıracak.
fn test_history_and_scene_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	// JSON metninde ters eğik çizgi kaçışı geçersizdir: yol ileri eğik çizgiyle yazılır (Windows).
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_test.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('yanıt yok') }
	set_line := '{"jsonrpc":"2.0","id":2,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":3}}'
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	save_line := '{"jsonrpc":"2.0","id":5,"method":"scene.save","params":{"path":"${path}"}}'
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	// Kaydedilecek sahne dosyası: yükleme, dosyadaki varlıkları yeniden kurar.
	first_save := s.handle(save_line) or { panic('yanıt yok') }
	// Ölçüm başarılı yolu kapsamalı: hata yanıtı (ör. geçersiz JSON yolu) ölçümü yanlış kılar.
	assert first_save.contains('"result"'), 'scene.save başarısız: ${first_save}'
	// Isınma: ilk isteklerin bir kerelik tahsisleri ölçümden önce yapılır.
	for _ in 0 .. 10 {
		_ = s.handle(set_line) or { panic('yanıt yok') }
		_ = s.handle(undo_line) or { panic('yanıt yok') }
		_ = s.handle(redo_line) or { panic('yanıt yok') }
		_ = s.handle(save_line) or { panic('yanıt yok') }
		_ = s.handle(load_line) or { panic('yanıt yok') }
	}
	before_hist := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(set_line) or { panic('yanıt yok') }
		_ = s.handle(undo_line) or { panic('yanıt yok') }
		_ = s.handle(redo_line) or { panic('yanıt yok') }
	}
	growth_hist := memory.heap_live_count() - before_hist
	assert growth_hist <= 16, 'undo/redo canli tahsis artisi: ${growth_hist}'
	before_save := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(save_line) or { panic('yanıt yok') }
	}
	growth_save := memory.heap_live_count() - before_save
	assert growth_save <= 16, 'scene.save canli tahsis artisi: ${growth_save}'
	before_load := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(load_line) or { panic('yanıt yok') }
	}
	growth_load := memory.heap_live_count() - before_load
	assert growth_load <= 16, 'scene.load canli tahsis artisi: ${growth_load}'
}

// Transform+Body spawn'ının geri al/yinele döngüsü: her adım bir blok dizisi kopyalar, bu dizilerin sızmaması gerekir.
fn test_spawn_undo_redo_cycles_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('yanit yok') }
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	for _ in 0 .. 10 {
		_ = s.handle(undo_line) or { panic('yanit yok') }
		_ = s.handle(redo_line) or { panic('yanit yok') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(undo_line) or { panic('yanit yok') }
		_ = s.handle(redo_line) or { panic('yanit yok') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'spawn geri al/yinele canli tahsis artisi: ${growth}'
}

// Tek editör grubunda üç silme: geri alma üç blok ve üç eşleşme üretir; dizi kapasiteleri sızıntıyı önler.
fn test_editor_group_undo_redo_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	for i in 0 .. 3 {
		_ = s.handle('{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('yanit yok') }
	}
	s.history_begin_group()
	for i in 0 .. 3 {
		_ = s.handle_from('{"jsonrpc":"2.0","id":${i + 10},"method":"entity.despawn","params":{"entity":${i}}}', .editor) or { panic('yanit yok') }
	}
	s.history_end_group()
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	for _ in 0 .. 10 {
		_ = s.handle(undo_line) or { panic('yanit yok') }
		_ = s.handle(redo_line) or { panic('yanit yok') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(undo_line) or { panic('yanit yok') }
		_ = s.handle(redo_line) or { panic('yanit yok') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'editor grubu geri al/yinele canli tahsis artisi: ${growth}'
}

// v2 .vscene (betik bileşeni şeması) tekrar tekrar yüklenince canlı tahsis büyümemeli: geçici kayıt her yüklemede bırakılır.
fn test_v2_scene_load_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v2_test.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"}]}}') or {
		panic('yanıt yok')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Health":{"hp":3,"armor":-2,"alive":true}}}}') or {
		panic('yanıt yok')
	}
	save_line := '{"jsonrpc":"2.0","id":5,"method":"scene.save","params":{"path":"${path}"}}'
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	saved := s.handle(save_line) or { panic('yanıt yok') }
	assert saved.contains('"result"'), 'scene.save başarısız: ${saved}'
	for _ in 0 .. 10 {
		_ = s.handle(save_line) or { panic('yanıt yok') }
		_ = s.handle(load_line) or { panic('yanıt yok') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(save_line) or { panic('yanıt yok') }
		r := s.handle(load_line) or { panic('yanıt yok') }
		assert r.contains('"result"')
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'v2 scene.save/load canli tahsis artisi: ${growth}'
}

// Yeni bileşen tanımlayıp varlık değerinde başarısız olan v2 dosyası: geçici kayıt ve V heap dizeleri her seferinde bırakılmalı.
fn test_v2_failed_load_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v2_fail.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	os.write_file(path, '{"format":"vscene","version":2,"capacity":64,"components":[{"name":"X","fields":[{"name":"a","type":"i32","unit":"u","desc":"d"},{"name":"b","type":"f32","min":0,"max":1}]}],"entities":[{"components":{"X":{"a":"x"}}}]}') or {
		panic(err)
	}
	v1_path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v1_fail.vscene').replace('\\', '/')
	defer {
		os.rm(v1_path) or {}
	}
	os.write_file(v1_path, '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":"a"}}}]}') or {
		panic(err)
	}
	// Hata yolunun kendi tahsisleri (IError kutulama, ${} ipuçları) v1 hatasında da vardır: v2 şema yolu bunun üstüne ekleme yapmamalı.
	growth_v1 := failed_load_growth(mut s, v1_path)
	growth_v2 := failed_load_growth(mut s, path)
	assert s.registry().count() == 6
	assert growth_v2 <= growth_v1 + 16, 'basarisiz v2 scene.load canli tahsis artisi: ${growth_v2} (v1 hatasi: ${growth_v1})'
}

fn failed_load_growth(mut s Server, path string) i64 {
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	for _ in 0 .. 10 {
		r := s.handle(load_line) or { panic('yanıt yok') }
		assert r.contains('"error"'), r
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(load_line) or { panic('yanıt yok') }
	}
	return i64(memory.heap_live_count()) - i64(before)
}

const leak_rl_v1 = "@component Health { hp f32 @[min: 0, max: 100] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"
const leak_rl_v2 = "@component Health { hp f32 @[min: 0, max: 100]\n armor i32 @[unit: 'ar'] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"
const leak_rl_bad = '@event on_tick(e) with Nope {\n}\n'

// script.reload: düzen göçü ile derleme hatası dönüşümlü 30 kez; sunucu tarafı (meta, eski dizeler, chunk'lar, proposed kayıt)
// sızmamalı. Derleyicinin kendi tahsisleri (aynı kaynakların çıplak vscript.compile döngüsü) taban çizgisidir.
fn test_script_reload_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_reload_${os.getpid()}.vs').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	os.write_file(path, leak_rl_v1) or { panic(err) }
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"hp","path":"${path}"}}') or {
		panic('yanıt yok')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Health":{"hp":3}}}}') or {
		panic('yanıt yok')
	}
	reload_line := '{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"hp"}}'
	srcs := [leak_rl_v2, leak_rl_bad, leak_rl_v1, leak_rl_bad]
	// Isınma ve tabanın kayıt ölçümü: aynı yazma + derleme, sunucusuz.
	reg := s.registry()
	for i in 0 .. 4 {
		os.write_file(path, srcs[i]) or { panic(err) }
		r := s.handle(reload_line) or { panic('yanıt yok') }
		assert r.contains('"result"'), r
	}
	before_base := memory.heap_live_count()
	for i in 0 .. 30 {
		os.write_file(path, srcs[i % 4]) or { panic(err) }
		_ = vscript.compile_with('hp', srcs[i % 4], reg, vscript.CompileOpts{ redefine: true })
	}
	base := memory.heap_live_count() - before_base
	before := memory.heap_live_count()
	for i in 0 .. 30 {
		os.write_file(path, srcs[i % 4]) or { panic(err) }
		r := s.handle(reload_line) or { panic('yanıt yok') }
		assert r.contains('"result"'), r
	}
	growth := memory.heap_live_count() - before
	assert s.layout_generation() >= 15
	assert growth <= base, 'script.reload canli tahsis artisi: ${growth} (tabanda ${base})'
}
