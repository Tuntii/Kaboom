module protocol

import os
import winfile
import memory
import sim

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

// winfile ile yazar: os.write_file her çağrıda 2 tahsis sızdırır ve ölçümü bozar. Veri geçici dizi (bırakılır).
fn leak_write(path string, src string) {
	data := src.bytes()
	winfile.write_file(path, data) or { panic(err) }
	unsafe { data.free() }
}

// script.reload: düzen göçü ile derleme hatası dönüşümlü 100 kez (bağımlı bir betikle); canlı tahsis sabit kalmalı (meta, eski dizeler, chunk'lar,
// önerilen kayıt ve derleyici ara belleği dahil). Dosya yazımı winfile ile yapılır (os.write_file her çağrıda sızdırır).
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
	leak_write(path, leak_rl_v1)
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"hp","path":"${path}"}}') or {
		panic('yanıt yok')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Health":{"hp":3}}}}') or {
		panic('yanıt yok')
	}
	// Bağımlı okuyucu: her düzen göçünde yeniden derlenip değiştirilir (bu yol da ölçülür).
	_ = s.handle('{"jsonrpc":"2.0","id":4,"method":"script.load","params":{"name":"rd","source":"@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 0\n}\n"}}') or {
		panic('yanıt yok')
	}
	reload_line := '{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"hp"}}'
	srcs := [leak_rl_v2, leak_rl_bad, leak_rl_v1, leak_rl_bad]
	// Isınma: ilk döngülerin bir kerelik tahsisleri (dizi kapasiteleri vb.) ölçümden önce yapılır.
	for i in 0 .. 12 {
		leak_write(path, srcs[i % 4])
		r := s.handle(reload_line) or { panic('yanıt yok') }
		assert r.contains('"result"'), r
	}
	before := memory.heap_live_count()
	for i in 0 .. 100 {
		leak_write(path, srcs[i % 4])
		r := s.handle(reload_line) or { panic('yanıt yok') }
		assert r.contains('"result"'), r
	}
	growth := memory.heap_live_count() - before
	assert s.layout_generation() >= 50
	assert growth <= 16, 'script.reload canli tahsis artisi: ${growth}'
}

fn leak_watch_server(tag string) (Server, string) {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_watch_${tag}_${os.getpid()}.vs').replace('\\', '/')
	leak_write(path, leak_rl_v1)
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"hp","path":"${path}"}}') or {
		panic('yanıt yok')
	}
	return s, path
}

// Değişmeyen dosya: 500 boşta yoklama canlı tahsisi büyütmemeli.
fn test_poll_scripts_idle_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('idle')
	defer {
		s.close()
		os.rm(path) or {}
	}
	mut now := i64(0)
	for _ in 0 .. 10 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	before := memory.heap_live_count()
	for _ in 0 .. 500 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	growth := memory.heap_live_count() - before
	assert growth <= 0, 'bosta yoklama canli tahsis artisi: ${growth}'
}

// Her kaydedişte derleme hatası: 50 deneme (her biri bir yoklama gözlem, biri deneme) 16'dan fazla büyütmemeli.
fn test_poll_scripts_compile_error_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('err')
	defer {
		s.close()
		os.rm(path) or {}
	}
	bad := [leak_rl_bad, leak_rl_bad + '\n']
	mut now := i64(0)
	mut tried := 0
	// Ardışık yazımların boyutu farklıdır: damga her kaydedişte değişir.
	mut before := i64(0)
	for i in 0 .. 60 {
		if i == 10 {
			before = memory.heap_live_count()
			tried = 0
		}
		leak_write(path, bad[i % 2])
		now += 250_000_000
		tried += s.poll_scripts(now)
		now += 250_000_000
		tried += s.poll_scripts(now)
	}
	growth := memory.heap_live_count() - before
	assert tried == 50
	assert growth <= 16, 'hatali kaydetme yoklamasi canli tahsis artisi: ${growth}'
}

fn leak_growth_check(label string, before i64) {
	growth := memory.heap_live_count() - before
	assert growth <= 16, '${label} canli tahsis artisi: ${growth}'
}

// Başarılı yoklama yüklemeleri (meta_path kopyası, kaynak, arena sıfırlama): 60 döngü.
fn test_poll_scripts_successful_reload_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('ok')
	defer {
		s.close()
		os.rm(path) or {}
	}
	srcs := [leak_rl_v1 + '\n', leak_rl_v1]
	mut now := i64(0)
	mut tried := 0
	mut before := i64(0)
	for i in 0 .. 70 {
		if i == 10 {
			before = memory.heap_live_count()
			tried = 0
		}
		leak_write(path, srcs[i % 2])
		now += 250_000_000
		tried += s.poll_scripts(now)
		now += 250_000_000
		tried += s.poll_scripts(now)
	}
	assert tried == 60
	leak_growth_check('basarili yoklama yuklemesi', before)
}

// 1017 ile reddedilip her yoklamada yeniden denenen düzen değişikliği: 50 deneme.
fn test_poll_scripts_busy_retry_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('busy')
	defer {
		s.close()
		os.rm(path) or {}
	}
	leak_write(path, leak_rl_v2)
	s.history_begin_group()
	mut now := i64(250_000_000)
	assert s.poll_scripts(now) == 0
	mut before := i64(0)
	for i in 0 .. 60 {
		if i == 10 {
			before = memory.heap_live_count()
		}
		now += 250_000_000
		assert s.poll_scripts(now) == 1
	}
	leak_growth_check('1017 yeniden denemesi', before)
	s.history_end_group()
}

// Dosyayı okumaya karşı kilitler (paylaşım yok): stamp okunur, içerik okunamaz. Dönüş fclose edilecek tutamak.
#include <stdio.h>
#include <share.h>

fn C._wfsopen(&u16, &u16, int) voidptr
fn C.fclose(voidptr) int

fn leak_lock_file(path string) voidptr {
	f := C._wfsopen(path.to_wide(), 'r'.to_wide(), 0x10)
	assert f != unsafe { nil }
	return f
}

// Var olan ama okunamayan dosya (okumaya karşı kilitli): okuma hatası kutusu bırakılır ve yeniden deneme biter.
fn test_poll_scripts_unreadable_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('unread')
	leak_write(path, leak_rl_v1 + "\n")
	lk := leak_lock_file(path)
	defer {
		C.fclose(lk)
		s.close()
		os.rm(path) or {}
	}
	mut now := i64(0)
	for _ in 0 .. 3 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	before := memory.heap_live_count()
	for _ in 0 .. 60 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	leak_growth_check('okunamayan dosya yoklamasi', before)
}

// Bağımlı betik düzen değişimini kaldıramaz: reddedilen yol (dep_errs, set_compile_errors) ile başarılı yol dönüşümlü.
fn test_script_reload_dependent_failure_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap yok; sızıntı testi koşmadı')
		return
	}
	mut s, path := leak_watch_server('dep')
	defer {
		s.close()
		os.rm(path) or {}
	}
	leak_write(path, leak_rl_v2)
	reload_line := '{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"hp"}}'
	r0 := s.handle(reload_line) or { panic('yanıt yok') }
	assert r0.contains('"ok":true'), r0
	_ = s.handle('{"jsonrpc":"2.0","id":4,"method":"script.load","params":{"name":"ar","source":"@event on_tick(e) with Health {\n e.Health.armor = 1\n}\n"}}') or {
		panic('yanıt yok')
	}
	srcs := [leak_rl_v1, leak_rl_v2]
	mut before := i64(0)
	for i in 0 .. 70 {
		if i == 10 {
			before = memory.heap_live_count()
		}
		leak_write(path, srcs[i % 2])
		r := s.handle(reload_line) or { panic('yanıt yok') }
		assert r.contains('"result"'), r
		// v1 armor'u kaldırır: bağımlı betik derlenemez, yeniden yükleme reddedilir; v2 kabul edilir.
		assert r.contains('"ok":false') == (i % 2 == 0), r
	}
	leak_growth_check('bagimli betik reddi', before)
}

// Çalışırken yoklama: her tick'te hata veren betik, 100 script.errors yoklaması canlı tahsisi büyütmez.
fn test_script_errors_polling_does_not_grow_live_heap() {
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
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"spin","source":"@event on_tick(e) with Body {\n for true {\n }\n}\n"}}') or {
		panic('yanıt yok')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Body":{}}}}') or {
		panic('yanıt yok')
	}
	step_line := '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":1}}'
	poll_line := '{"jsonrpc":"2.0","id":4,"method":"script.errors","params":{"since_tick":0}}'
	for _ in 0 .. 20 {
		_ = s.handle(step_line) or { panic('yanıt yok') }
		r := s.handle(poll_line) or { panic('yanıt yok') }
		assert r.contains('E_FUEL'), r
	}
	before := memory.heap_live_count()
	for _ in 0 .. 100 {
		_ = s.handle(step_line) or { panic('yanıt yok') }
		r := s.handle(poll_line) or { panic('yanıt yok') }
		assert r.contains('E_FUEL'), r
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'script.errors yoklaması canlı tahsis artışı: ${growth}'
}
