module editor

import ecs
import os
import protocol
import sim
import ui

// Inspektör testleri: gerçek Server + Context, sentetik fare/klavye kareleri (GL yok).
fn ins_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn ins_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) {
	c.begin(inp, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	c.end()
}

fn ins_hover(x f32, y f32) ui.Input {
	return ui.Input{ mouse_x: x, mouse_y: y }
}

fn ins_down(x f32, y f32, pressed bool) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.down[0] = true
	inp.pressed[0] = pressed
	return inp
}

fn ins_up(x f32, y f32) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.released[0] = true
	return inp
}

fn ins_key(x f32, y f32, k ui.Key) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

fn ins_text(x f32, y f32, s string) ui.Input {
	mut inp := ui.Input{ mouse_x: x, mouse_y: y }
	for i, ch in s {
		inp.chars[i] = u32(ch)
	}
	inp.char_count = s.len
	return inp
}

// Üzerine gel, bas, bırak (üç kare): sayı alanında yazma kipine girer.
fn ins_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, x f32, y f32) {
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x, y, true))
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
}

// Sürükleme: basılı fare x0'dan x1'e iki adımda (eşik aşılır), sonra bırakılır.
fn ins_drag(mut c ui.Context, mut e Editor, mut srv protocol.Server, x0 f32, y f32, x1 f32) {
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y, true))
	mid := x0 + (x1 - x0) / 2
	ins_frame(mut c, mut e, mut srv, ins_down(mid, y, false))
	ins_frame(mut c, mut e, mut srv, ins_down(x1, y, false))
	ins_frame(mut c, mut e, mut srv, ins_up(x1, y))
}

// Transform x/y + Sprite size; Sprite r=0 (aralık [0, 1]). Varlık seçili, iki kare düzen için.
fn ins_setup(mut c ui.Context, mut e Editor, mut srv protocol.Server) u64 {
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":4}}}}') or {
		panic('yanit yok')
	}
	id := u64(protocol.response_entity(resp) or { panic('kimlik yok') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return id
}

fn ins_field_index(srv &protocol.Server, comp u16, field string) u16 {
	cs := srv.registry().component(comp) or { panic('bileşen yok') }
	return cs.field_index(field) or { panic('alan yok: ${field}') }
}

fn ins_field_rect(e &Editor, c &ui.Context, srv &protocol.Server, comp u16, field string) ui.Rect {
	fi := ins_field_index(srv, comp, field)
	return e.inspector_rect(c, hit_field, comp, fi) or { panic('alan kutusu yok: ${field}') }
}

fn ins_field_value(srv &protocol.Server, id u64, comp u16, field string) f32 {
	fi := ins_field_index(srv, comp, field)
	return read_f32(srv.world(), ecs.EntityID(id), comp, fi) or { panic('alan okunamadı') }
}

fn ins_undo_count(srv &protocol.Server) int {
	u, _ := srv.history_lens()
	return u
}

fn test_inspector_shows_components_and_fields() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	ins_setup(mut c, mut e, mut srv)
	for f in ['x', 'y', 'prev_x', 'prev_y'] {
		r := ins_field_rect(&e, &c, &srv, ecs.transform_id, f)
		assert r.h > 0
	}
	for f in ['size', 'r', 'g', 'b'] {
		r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, f)
		assert r.h > 0
	}
	assert e.inspector_rect(&c, hit_section, ecs.transform_id, 0) != none
	assert e.inspector_rect(&c, hit_section, ecs.sprite_id, 0) != none
}

fn test_field_drag_is_one_undo_step() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	undo0 := ins_undo_count(&srv)
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	x := ins_field_value(&srv, id, ecs.transform_id, 'x')
	assert x > 1
	assert ins_undo_count(&srv) == undo0 + 1
	srv.history_undo() or { panic(err) }
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
}

fn test_field_drag_cancel_restores() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x0 := r.x + r.w / 2
	y0 := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y0))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y0, true))
	ins_frame(mut c, mut e, mut srv, ins_down(x0 + 40, y0, false))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') > 1
	// Esc sürüklemeyi basılı fareyle iptal eder (fare bırakılmadan).
	mut esc := ins_down(x0 + 40, y0, false)
	esc.keys[0] = .escape
	esc.key_count = 1
	ins_frame(mut c, mut e, mut srv, esc)
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
	assert !e.ins.grouping
	ins_frame(mut c, mut e, mut srv, ins_up(x0 + 40, y0))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 1
	assert ins_undo_count(&srv) == undo0
	assert !e.ins.grouping
}

fn test_typed_commit_sets_value() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2.5'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 2.5
	assert ins_undo_count(&srv) == undo0 + 1
}

fn test_out_of_range_shows_error_and_sends_nothing() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ri := ins_field_index(&srv, ecs.sprite_id, 'r')
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == 'Sprite.r must be in [0, 1]'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	assert ins_undo_count(&srv) == undo0
	// Geçerli bir yazılı değer hatayı temizler.
	// Reddedilen değer düzenlemede kalır; Esc düzenlemeyi bırakır ve hatayı temizler.
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .escape))
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == ''
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	// Geçerli bir yazılı değer hatayı temizler.
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '0.5'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0.5
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == ''
}

fn test_drag_clamps_to_schema_range() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 5000)
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 1
}

fn test_readonly_prev_fields_not_editable() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	before := ins_field_value(&srv, id, ecs.transform_id, 'prev_x')
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'prev_x')
	undo0 := ins_undo_count(&srv)
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	assert ins_field_value(&srv, id, ecs.transform_id, 'prev_x') == before
	assert ins_undo_count(&srv) == undo0
	assert !e.ins.grouping
}

fn test_remove_component_icon() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	h := e.inspector_rect(&c, hit_section, ecs.sprite_id, 0) or { panic('Sprite bölümü yok') }
	// Çöp ikonu başlığın sağ ucunda, row_h karelik düğme.
	x := h.x + h.w - ui.row_h / 2
	y := h.y + h.h / 2
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert !srv.world().has(ecs.EntityID(id), ecs.sprite_id)
	assert srv.world().has(ecs.EntityID(id), ecs.transform_id)
}

fn test_add_component_menu() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	// İlk eksik bileşen (kayıt sırası): menüde ilk öğe.
	reg := srv.registry()
	mut missing := ecs.transform_id
	for comp in u16(0) .. reg.count() {
		if !srv.world().has(ecs.EntityID(id), comp) {
			missing = comp
			break
		}
	}
	assert !srv.world().has(ecs.EntityID(id), missing)
	btn := e.inspector_rect(&c, hit_add, 0, 0) or { panic('ekle düğmesi yok') }
	x := btn.x + btn.w / 2
	y := btn.y + btn.h / 2
	ins_click(mut c, mut e, mut srv, x, y)
	// Menü açık; öğeler bir kare çizilince klavye gezintisi çalışır: aşağı, Enter.
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ins_key(-1, -1, .down))
	ins_frame(mut c, mut e, mut srv, ins_key(-1, -1, .enter))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert srv.world().has(ecs.EntityID(id), missing)
}

fn test_external_change_updates_field_when_not_editing() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	line := '{"jsonrpc":"2.0","id":1,"method":"component.set","params":{"entity":${id},"component":"Transform","field":"x","value":7}}'
	_ = srv.handle(line) or { panic('yanit yok') }
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') == 7
	// Gösterilen değer dünyadan gelir: sürükleme 7'den başlar, 1'den değil.
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	ins_drag(mut c, mut e, mut srv, r.x + r.w / 2, r.y + r.h / 2, r.x + r.w / 2 + 40)
	assert ins_field_value(&srv, id, ecs.transform_id, 'x') > 7
}

// Uzun sürüklemede gösterilen değer (her kare) aralık dışına çıkmaz; dünya değeri de kıstırılır.
fn test_displayed_value_stays_in_range_during_long_drag() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x0 := r.x + r.w / 2
	y := r.y + r.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(x0, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x0, y, true))
	mut x := x0
	for _ in 0 .. 40 {
		x += 15
		ins_frame(mut c, mut e, mut srv, ins_down(x, y, false))
		shown := e.inspector_shown(ecs.sprite_id, ins_field_index(&srv, ecs.sprite_id, 'r')) or { panic('gösterilen değer yok') }
		assert shown >= 0 && shown <= 1, 'gösterilen ${shown}'
		assert ins_field_value(&srv, id, ecs.sprite_id, 'r') <= 1
	}
	assert e.inspector_shown(ecs.sprite_id, ins_field_index(&srv, ecs.sprite_id, 'r')) or { panic('yok') } == 1
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 1
}

// Aralık hatası: alan düzenleme modunda kalır, yazılan metin korunur, hata görünür; Esc düzenlemeyi ve hatayı bırakır.
fn test_rejected_value_stays_in_edit() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id := ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.sprite_id, 'r')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	ri := ins_field_index(&srv, ecs.sprite_id, 'r')
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '2'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	assert c.keyboard_captured(), 'reddedilen değerde alan düzenlemede kalmalı'
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == 'Sprite.r must be in [0, 1]'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .escape))
	assert !c.keyboard_captured(), 'Esc duzenlemeyi birakmali'
	assert e.ins.err_text(ecs.EntityID(id), ecs.sprite_id, ri) == '', 'Esc hatayi temizlemeli'
	assert ins_field_value(&srv, id, ecs.sprite_id, 'r') == 0
}

// Inspektör sürüklemesi ortasında ajan yüklemesi: alan grubu düşer, yeni dünyaya yazılmaz (kendi yardımcılarıyla).
fn ins_scene_file(tag string) string {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_${tag}_${os.getpid()}.vscene'
	mut writer := ins_server()
	writer.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":5},"Sprite":{"size":4}}}}') or {
		panic('yanit yok')
	}
	writer.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}') or { panic('yanit yok') }
	writer.close()
	return path
}

fn test_agent_load_during_inspector_drag_drops_drag() {
	path := ins_scene_file('inspector')
	defer {
		os.rm(path) or {}
	}
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_ = ins_setup(mut c, mut e, mut srv)
	r := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'x')
	px := r.x + r.w / 2
	py := r.y + r.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(px, py))
	ins_frame(mut c, mut e, mut srv, ins_down(px, py, true))
	ins_frame(mut c, mut e, mut srv, ins_down(px + 30, py, false))
	assert e.ins.grouping, 'alan surukleme grubu acik olmali'
	resp := srv.handle('{"jsonrpc":"2.0","id":3,"method":"scene.load","params":{"path":"${path}"}}') or {
		panic('yanit yok')
	}
	assert protocol.response_ok(resp), resp
	ins_frame(mut c, mut e, mut srv, ins_down(px + 50, py, false))
	assert !e.ins.grouping && e.sv.mode == .idle, 'yukleme sonrasi grup kapanmali'
	sp := srv.world().store(ecs.sprite_id)
	assert sp.len() > 0, 'yeni dunyada sprite olmali'
	id := srv.world().entities().handle_at(sp.index_at(0)) or { panic('kimlik yok') }
	x0 := ins_field_value(&srv, u64(id), ecs.transform_id, 'x')
	undo0 := ins_undo_count(&srv)
	ins_frame(mut c, mut e, mut srv, ins_down(px + 80, py, false))
	ins_frame(mut c, mut e, mut srv, ins_up(px + 80, py))
	assert ins_field_value(&srv, u64(id), ecs.transform_id, 'x') == x0, 'yeni dunya alani degismemeli'
	assert ins_undo_count(&srv) == undo0, 'ek geri alma adimi olusmamali'
	assert !e.note_text().contains('geri alma'), 'sahte bildirim: ${e.note_text()}'
}

// Health: beş alan tipinin hepsi; hp 0..100.
const ins_health_def = '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"},{"name":"target","type":"entity"},{"name":"kind","type":"symbol"}]}}'

// Health tanımlar, tüm alanlı bir varlık doğurur ve seçer; (kimlik, Health bileşen kimliği).
fn ins_health_setup(mut c ui.Context, mut e Editor, mut srv protocol.Server) (u64, u16) {
	srv.handle(ins_health_def) or { panic('yanit yok') }
	comp := srv.registry().find('Health') or { panic('Health yok') }
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Sprite":{"size":4},"Health":{"hp":75,"armor":3,"alive":true,"target":null,"kind":7}}}}') or {
		panic('yanit yok')
	}
	id := u64(protocol.response_entity(resp) or { panic('kimlik yok') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	return id, comp
}

fn ins_get_health(mut srv protocol.Server, id u64, field string) string {
	resp := srv.handle('{"jsonrpc":"2.0","id":9,"method":"entity.get","params":{"entity":${id}}}') or {
		panic('yanit yok')
	}
	i := resp.index('"${field}":') or { panic('alan yok: ${resp}') }
	rest := resp[i + field.len + 3..]
	return rest.all_before(',').all_before('}')
}

fn test_inspector_shows_all_field_types() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_, comp := ins_health_setup(mut c, mut e, mut srv)
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'hp')) or { -1 } == 75
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'armor')) or { -1 } == 3
	assert e.inspector_shown(comp, ins_field_index(&srv, comp, 'alive')) or { -1 } == 1
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'target')) or { '' } == 'yok'
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'kind')) or { '' } == '7'
	assert e.inspector_rect(&c, hit_bool, comp, ins_field_index(&srv, comp, 'alive')) or { ui.Rect{} }.h > 0
}

fn test_inspector_edits_i32_and_bool() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id, comp := ins_health_setup(mut c, mut e, mut srv)
	// armor: 12 yazılır, Enter.
	r := ins_field_rect(&e, &c, &srv, comp, 'armor')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '12'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	assert ins_get_health(mut srv, id, 'armor') == '12'
	assert ins_undo_count(&srv) == undo0 + 1
	// alive: tıklama false yapar; tek geri alma adımı.
	b := e.inspector_rect(&c, hit_bool, comp, ins_field_index(&srv, comp, 'alive')) or { panic('kutu yok') }
	ins_click(mut c, mut e, mut srv, b.x + 4, b.y + b.h / 2)
	assert ins_get_health(mut srv, id, 'alive') == 'false'
	assert ins_undo_count(&srv) == undo0 + 2
	srv.history_undo() or { panic(err) }
	assert ins_get_health(mut srv, id, 'alive') == 'true'
}

// Salt okunur entity/symbol satırı, salt okunur sayı alanıyla aynı kutu: control_h yüksekliğinde.
fn test_text_rows_are_boxed_like_readonly_fields() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	_, comp := ins_health_setup(mut c, mut e, mut srv)
	t := e.inspector_rect(&c, hit_text, comp, ins_field_index(&srv, comp, 'target')) or { panic('kutu yok') }
	k := e.inspector_rect(&c, hit_text, comp, ins_field_index(&srv, comp, 'kind')) or { panic('kutu yok') }
	px := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'prev_x')
	py := ins_field_rect(&e, &c, &srv, ecs.transform_id, 'prev_y')
	assert k.y - t.y == py.y - px.y // aynı satır ritmi
	assert t.h == ui.control_h && k.h == ui.control_h
	assert t.x == px.x && t.w == px.w
}

// 16 entity alanlı bileşen + Health'in entity/symbol alanları: 16'dan fazla metin satırı da gösterilir.
fn test_many_text_fields_all_shown() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	mut fields := []string{}
	for i in 0 .. 16 {
		fields << '{"name":"e${i}","type":"entity"}'
	}
	srv.handle('{"jsonrpc":"2.0","id":3,"method":"component.define","params":{"name":"Many","fields":[${fields.join(',')}]}}') or {
		panic('yanit yok')
	}
	srv.handle(ins_health_def) or { panic('yanit yok') }
	many := srv.registry().find('Many') or { panic('Many yok') }
	comp := srv.registry().find('Health') or { panic('Health yok') }
	mut ents := []string{}
	for i in 0 .. 16 {
		ents << '"e${i}":null'
	}
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Many":{${ents.join(',')}},"Health":{"kind":9}}}}') or {
		panic('yanit yok')
	}
	e.sv.sel = ecs.EntityID(u64(protocol.response_entity(resp) or { panic('kimlik yok') }))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	for i in 0 .. 16 {
		assert e.inspector_text(many, u16(i)) or { 'EKSIK' } == 'yok', 'e${i}'
	}
	msg := e.inspector_text(comp, ins_field_index(&srv, comp, 'target')) or { 'EKSIK' }
	assert msg == 'yok', msg // belirtilmeyen entity alanı null
	assert e.inspector_text(comp, ins_field_index(&srv, comp, 'kind')) or { 'EKSIK' } == '9'
}

// Aralıksız i32: i32 dışı yazılı değer sessizce kıstırılmaz; ranged alan gibi reddedilir, istek gitmez.
fn test_unranged_i32_out_of_range_rejected() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	id, comp := ins_health_setup(mut c, mut e, mut srv)
	fi := ins_field_index(&srv, comp, 'armor')
	r := ins_field_rect(&e, &c, &srv, comp, 'armor')
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	undo0 := ins_undo_count(&srv)
	ins_click(mut c, mut e, mut srv, x, y)
	ins_frame(mut c, mut e, mut srv, ins_text(x, y, '3000000000'))
	ins_frame(mut c, mut e, mut srv, ins_key(x, y, .enter))
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	assert ins_get_health(mut srv, id, 'armor') == '3'
	assert ins_undo_count(&srv) == undo0
	msg := e.ins.err_text(ecs.EntityID(id), comp, fi)
	assert msg == 'Health.armor must be in [-2147483648, 2147483647]', msg
}

// Salt okunur bool: tıklama değeri değiştirmez, istek göndermez, kutu bir kare bile dönmez.
fn test_readonly_bool_ignores_clicks() {
	mut srv := ins_server()
	defer {
		srv.close()
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Lock","fields":[{"name":"locked","type":"bool","readonly":true}]}}') or {
		panic('yanit yok')
	}
	comp := srv.registry().find('Lock') or { panic('Lock yok') }
	resp := srv.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Lock":{}}}}') or {
		panic('yanit yok')
	}
	id := u64(protocol.response_entity(resp) or { panic('kimlik yok') })
	e.sv.sel = ecs.EntityID(id)
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	ins_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1 })
	b := e.inspector_rect(&c, hit_bool, comp, 0) or { panic('kutu yok') }
	undo0 := ins_undo_count(&srv)
	x := b.x + 4
	y := b.y + b.h / 2
	ins_frame(mut c, mut e, mut srv, ins_hover(x, y))
	ins_frame(mut c, mut e, mut srv, ins_down(x, y, true))
	assert e.inspector_shown(comp, 0) or { -1 } == 0
	ins_frame(mut c, mut e, mut srv, ins_up(x, y))
	assert e.inspector_shown(comp, 0) or { -1 } == 0
	assert (srv.world().get_field(ecs.EntityID(id), comp, 0) or { 99 }) == 0
	assert ins_undo_count(&srv) == undo0
}
