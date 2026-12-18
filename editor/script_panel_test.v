module editor

import ecs
import os
import protocol
import sim
import time
import ui

// Betik paneli testleri (M6c Görev 5): gerçek Server + Context, sentetik fare kareleri (GL yok).

const sp_good = '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.5\n}\n'
const sp_good2 = '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.75\n}\n'
const sp_typo = '@event on_tick(e) with Body, Sprit {\n e.Sprite.g = 1\n}\n'
const sp_spin = '@event on_tick(e) with Body {\n for true {\n }\n}\n'

fn sp_path(tag string) string {
	return os.join_path(os.temp_dir(), 'vcore_sp_${tag}_${os.getpid()}.vs').replace('\\', '/')
}

fn sp_put(path string, src string) {
	os.write_file(path, src) or { panic(err) }
}

fn sp_load(mut srv protocol.Server, name string, path string) string {
	return srv.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"${name}","path":"${path}"}}') or {
		panic('yanit yok')
	}
}

fn sp_list(mut srv protocol.Server) string {
	// Yanıt istek arenasında yaşar: sonraki istek üzerine yazar, kopyalanır.
	return (srv.handle('{"jsonrpc":"2.0","id":2,"method":"script.list"}') or { panic('yanit yok') }).clone()
}

fn sp_rpc(mut srv protocol.Server, method string, params string) {
	_ = srv.handle('{"jsonrpc":"2.0","id":3,"method":"${method}","params":${params}}') or {
		panic('yanit yok')
	}
}

fn sp_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn sp_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) {
	c.begin(inp, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	c.end()
}

fn sp_mouse(x f32, y f32, down bool, pressed bool, released bool) ui.Input {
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
fn sp_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, r ui.Rect) {
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, false, false, false))
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, true, true, false))
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, false, false, true))
}

fn sp_set_letter(mut e Editor, i int, ch u8) {
	e.hier.letters[i] = ch
}

fn sp_letter(e &Editor, i int) u8 {
	return e.hier.letters[i]
}

fn sp_idle(mut c ui.Context, mut e Editor, mut srv protocol.Server, n int, t0 f64) {
	for k in 0 .. n {
		sp_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: t0 + f64(k) * 16 })
	}
}

fn test_panel_lists_scripts() {
	mut srv := sp_server()
	p := sp_path('list')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_count() == 1
	assert e.script_name(0) == 'rule'
	assert e.script_handlers(0) == 1
	assert e.script_status(0) == 'ok'
	r := e.script_row_rect('rule') or { panic('satır yok') }
	assert r.w > 100 && r.h > 20
	rr := e.script_reload_rect('rule') or { panic('yenile yok') }
	dr := e.script_remove_rect('rule') or { panic('kaldır yok') }
	assert rr.w > 0 && dr.w > 0 && rr.x < dr.x
	// Düğmeler satırın içinde ve satır sol sütunda (x < 240).
	assert rr.x >= r.x && dr.x + dr.w <= r.x + r.w + 0.5
	assert r.x + r.w <= 241
	l := e.script_load_rect() or { panic('yükle yok') }
	assert l.w > 0
}

fn test_reload_button_sends_reload() {
	mut srv := sp_server()
	p := sp_path('reload')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	before := sp_list(mut srv)
	sp_put(p, sp_good2)
	sp_click(mut c, mut e, mut srv, e.script_reload_rect('rule') or { panic('yenile yok') })
	after := sp_list(mut srv)
	assert before != after
	assert e.note_text().contains('yeniden yüklendi'), e.note_text()
	assert e.note_text().contains('rule')
}

fn test_remove_button_unloads() {
	mut srv := sp_server()
	p := sp_path('remove')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert srv.script_count() == 1
	sp_click(mut c, mut e, mut srv, e.script_remove_rect('rule') or { panic('kaldır yok') })
	assert srv.script_count() == 0
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_count() == 0
	assert e.note_text().contains('kaldırıldı')
}

fn test_compile_errors_shown() {
	mut srv := sp_server()
	p := sp_path('cerr')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"rule"}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_status(0) == 'error'
	t := e.script_error_text(0)
	assert t.starts_with(os.file_name(p) + ':1:'), t
	assert t.contains('E_UNKNOWN_COMPONENT'), t
	assert e.script_error_text(1) == ''
	assert e.script_error_hint(0).len > 0
}

fn test_runtime_errors_shown() {
	mut srv := sp_server()
	p := sp_path('spin')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_spin)
	sp_load(mut srv, 'spin', p)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Body":{}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":12}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	n := e.script_runtime_count()
	assert n == 8, '${n}'
	assert e.script_runtime_text(0).contains('E_FUEL'), e.script_runtime_text(0)
	assert e.script_runtime_text(8) == ''
	// En yeni üstte: tick'ler azalır.
	t0 := e.script_runtime_text(0).all_before(' ').trim_left('t').int()
	t7 := e.script_runtime_text(7).all_before(' ').trim_left('t').int()
	assert t0 > t7, '${t0} ${t7}'
	// Tick değişmedikçe yoklanmaz; kayıtlar çoğalmaz.
	sp_idle(mut c, mut e, mut srv, 2, 600)
	assert e.script_runtime_count() == 8
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() == t0
	// Yeni tick'ler yoklamayla gelir, ama ilk yoklamadan (0. ms) sonra 500 ms dolmadan değil.
	sp_rpc(mut srv, 'sim.step', '{"n":2}')
	sp_idle(mut c, mut e, mut srv, 1, 100)
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() == t0, 'henüz 500 ms dolmadı'
	sp_idle(mut c, mut e, mut srv, 1, 700)
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() > t0
	assert e.script_runtime_count() == 8
}

fn test_load_via_prompt() {
	mut srv := sp_server()
	p := sp_path('prompt')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	sp_click(mut c, mut e, mut srv, e.script_load_rect() or { panic('yükle yok') })
	assert e.file_field == .script_load
	assert e.field.str() == ''
	e.field.set(p)
	e.field_commit(mut srv)
	assert e.file_field == .idle
	assert srv.script_count() == 1
	stem := os.file_name(p).all_before_last('.')
	assert srv.script_info_at(0).name == stem
	assert e.note_text().contains('yüklendi')
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_name(0) == stem
}

fn test_layout_gen_resets_inspector_errors() {
	mut srv := sp_server()
	p := sp_path('layout')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	e.ins.group_comp = 5
	assert e.ins.errs[0].used
	// Rozet harfleri eski kayıttan.
	sp_set_letter(mut e, 0, `?`)
	gen := srv.layout_generation()
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_rpc(mut srv, 'script.reload', '{"name":"hp"}')
	assert srv.layout_generation() == gen + 1
	sp_idle(mut c, mut e, mut srv, 2, 100)
	for k in 0 .. ins_err_slots {
		assert !e.ins.errs[k].used
	}
	assert e.ins.group_comp == 0
	assert sp_letter(&e, 0) == `T`
	// Aynı sayaçta yeniden sıfırlanmaz.
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.ins.errs[0].used
}

// Çalışma hatası halkası betik başınadır: gürültücü betik seçili olmayanın hatasını silmez.
fn test_runtime_errors_per_selected_script() {
	mut srv := sp_server()
	pa := sp_path('noisy')
	pb := sp_path('quiet')
	defer {
		srv.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	sp_put(pa, sp_spin)
	sp_put(pb, '@event on_tick(e) with Sprite {\n for true {\n }\n}\n')
	sp_load(mut srv, 'noisy', pa)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Body":{}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":12}')
	sp_load(mut srv, 'quiet', pb)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Sprite":{"size":1}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":1}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_selected() == 'noisy'
	assert e.script_runtime_count() == 8
	// quiet seçilir: tek hatası, gürültücünün 13 hatasına rağmen görünür.
	sp_click(mut c, mut e, mut srv, e.script_row_rect('quiet') or { panic('satır yok') })
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_selected() == 'quiet'
	assert e.script_runtime_count() == 1, '${e.script_runtime_count()}'
	assert e.script_runtime_text(0).contains('E_FUEL')
	// Geri dönüş: noisy yeniden dolar.
	sp_click(mut c, mut e, mut srv, e.script_row_rect('noisy') or { panic('satır yok') })
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.script_runtime_count() == 8
}

fn sp_load_inline(mut srv protocol.Server, name string) {
	sp_rpc(mut srv, 'script.load', '{"name":"${name}","source":"@event on_tick(e) with Body {\\n}\\n"}')
}

// Çok betik: satır bloğu kendi kutusunda kaydırılır; son satıra ulaşılır ve tıklanır; hata alanı kalır.
fn test_many_scripts_rows_scroll_and_click() {
	mut srv := sp_server()
	p := sp_path('many')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'bad', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"bad"}')
	for i in 0 .. 11 {
		sp_load_inline(mut srv, 's${i}')
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_selected() == 'bad'
	assert e.script_error_text(0) != '', 'hata alanı satır sayısından bağımsız görünür'
	errs_r := c.last_rect('script_errs') or { panic('hata alanı yok') }
	assert errs_r.h >= 2 * atl.line_height(.caption), 'hata alanı en az iki satır: ${errs_r.h}'
	panel_top := (e.script_load_rect() or { panic('yükle yok') }).y
	panel_bottom := panel_top + e.sp.h
	first := e.script_row_rect('bad') or { panic('satır yok') }
	// Son satır başta panelin dışında (kırpılı); tekerlekle gelir.
	last0 := e.script_row_rect('s10') or { panic('satır yok') }
	assert last0.y + last0.h > panel_bottom
	mut inp := ui.Input{
		mouse_x: first.x + first.w / 2
		mouse_y: first.y + first.h / 2
	}
	inp.wheel_y = -10
	sp_frame(mut c, mut e, mut srv, inp)
	sp_idle(mut c, mut e, mut srv, 2, 100)
	last := e.script_row_rect('s10') or { panic('satır yok') }
	assert last.y + last.h <= panel_bottom + 0.5, '${last.y + last.h} > ${panel_bottom}'
	assert last.y >= panel_top
	sp_click(mut c, mut e, mut srv, last)
	assert e.script_selected() == 's10'
}

// Çok uzun dosya adı hata satırı tamponunu doldurur: bölümler geçersiz olsa da kare çizilir ve metin korunur.
fn test_long_file_label_does_not_break_error_row() {
	mut srv := sp_server()
	long := 'a'.repeat(150)
	p := os.join_path(os.temp_dir(), '${long}_${os.getpid()}.vs').replace('\\', '/')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'lng', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"lng"}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	t := e.script_error_text(0)
	assert t.starts_with('aaaa'), t
	assert t.len > 100
	assert e.sp.ce_b[0] <= t.len
	// Kare sağlam: düğüm sayısı makul, çökme yok.
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert c.node_count() > 10
}

// Paneldeki "yükle" aynı dosya adlı başka yoldan bir betiği sessizce değiştirmez: hata görünür, hiçbir şey gönderilmez.
fn test_load_same_stem_other_path_refused() {
	mut srv := sp_server()
	da := os.join_path(os.temp_dir(), 'vcore_sp_dira_${os.getpid()}').replace('\\', '/')
	db := os.join_path(os.temp_dir(), 'vcore_sp_dirb_${os.getpid()}').replace('\\', '/')
	os.mkdir_all(da) or { panic(err) }
	os.mkdir_all(db) or { panic(err) }
	pa := da + '/health.vs'
	pb := db + '/health.vs'
	defer {
		srv.close()
		os.rmdir_all(da) or {}
		os.rmdir_all(db) or {}
	}
	sp_put(pa, sp_good)
	sp_put(pb, sp_good2)
	sp_load(mut srv, 'health', pa)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	before := sp_list(mut srv)
	e.show_field(.script_load)
	e.field.set(pb)
	e.field_commit(mut srv)
	assert sp_list(mut srv) == before, 'betik değişmemeli'
	assert srv.script_info_at(0).path == pa
	assert e.flash_text().contains('health.vs'), e.flash_text()
	assert e.flash_text().contains('dirb') == false && e.flash_text().contains('dira'), e.flash_text()
	// Aynı dosya (ters eğik çizgi / büyük harf farkıyla) yine yeniden yükleme sayılır.
	e.flash_len = 0
	sp_put(pa, sp_good2)
	e.field.set(pa.replace('/', '\\'))
	e.field_commit(mut srv)
	assert e.flash_text() == '', e.flash_text()
	assert sp_list(mut srv) != before
}

// Paneldeki yeniden yükleme düğmesi düzeni göçürünce inspector alan hataları aynı karede sıfırlanır (bir kare bayat kalmaz).
fn test_panel_reload_resets_inspector_errors_same_frame() {
	mut srv := sp_server()
	p := sp_path('m7')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	assert e.ins.errs[0].used
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	gen := srv.layout_generation()
	sp_click(mut c, mut e, mut srv, e.script_reload_rect('hp') or { panic('yenile yok') })
	assert srv.layout_generation() == gen + 1
	assert !e.ins.errs[0].used, 'göçten sonraki aynı karede sıfırlanmalı'
}

// İzleyicinin reddedilen yeniden yüklemesi (kayıt sürüyor) satırda görünür; kayıt bitince silinir.
fn test_watcher_refusal_shown_in_panel() {
	mut srv := sp_server()
	p := sp_path('refuse')
	rec := sp_path('refuse_out')
	defer {
		srv.close()
		os.rm(p) or {}
		os.rm(rec) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_refusal_text(0) == ''
	sp_rpc(mut srv, 'record.start', '{}')
	time.sleep(30 * time.millisecond)
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	assert srv.poll_scripts(250_000_000) == 0
	assert srv.poll_scripts(500_000_000) == 1
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_refusal_text(0).contains('kayıt'), e.script_refusal_text(0)
	assert e.script_status(0) == 'ok'
	sp_rpc(mut srv, 'record.stop', '{"path":"${rec}"}')
	assert srv.poll_scripts(750_000_000) == 1
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.script_refusal_text(0) == ''
}
