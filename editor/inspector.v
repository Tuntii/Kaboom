module editor

import ecs
import math
import protocol
import ui

// Inspektör (M4c Görev 8): seçili varlığın bileşen bölümleri ve f32 alan satırları. Alan değeri her karede dünyadan
// okunur. Sürükleme tek geri alma grubudur (scene_view ile aynı yol); yazılı onay tek component.set'tir. Aralık dışı
// yazılı değer gönderilmez: alt satırda protokol ipucu metni görünür (Sprite.r must be in [0, 1]).

const ins_err_slots = 8
// shortcut: en çok 96 widget kaydı (kare başına); fazlası testte bulunamaz, upgrade: gerekirse büyütülür.
const ins_hit_cap = 96

// Widget türleri (InsHit.kind): test ve tanı için kare kayıtları.
const hit_field = u8(0)
const hit_section = u8(1)
const hit_add = u8(2)
const hit_bool = u8(3) // bool alanı: onay kutusu (val 1 ya da 0)
const hit_text = u8(4) // salt okunur metin alanı (entity, symbol): txt yuvası

const ins_txt_slots = ins_hit_cap
const i32_lo = f64(-2147483648)
const i32_hi = f64(2147483647)

struct InsHit {
	kind  u8
	comp  u16
	field u16
	id    u32
	val   f32 // alan satırında gösterilen değer (sayı alanına verilen, çizimden önce)
	slot  int = -1 // hit_text: Inspector.txt yuvası
}

// Aralık hatası: varlık + bileşen + alan anahtarıyla; metin sabit tampon (tahsissiz).
struct InsErr {
mut:
	used  bool
	id    ecs.EntityID
	comp  u16
	field u16
	text  [status_cap]u8
	len   int
}

struct Inspector {
mut:
	title      [status_cap]u8
	title_len  int
	hits       [ins_hit_cap]InsHit
	nhits      int
	errs       [ins_err_slots]InsErr
	err_next   int
	grouping   bool // sürükleme grubu açık (geri alma grubu, history_begin_group)
	group_id   ecs.EntityID
	group_comp u16
	empty      bool // son karede "Seçim yok" gösterildi (inspector_empty)
	txt        [ins_txt_slots][status_cap]u8 // kare boyunca yaşayan salt okunur alan metinleri
	txt_len    [ins_txt_slots]int
	ntxt       int
}

// Salt okunur alan satırı: metin yuvaya yazılır (tahsissiz), kayıt yuvayı gösterir. Yuva biterse yuvasız kayıt.
fn (mut i Inspector) hit_text_row(comp u16, field u16, id u32, null_text bool, v u64) string {
	// Metin yuvası ve widget kaydı ayrı sınırlıdır: kayıt dolsa da metin çizilir (yuva sayısı kayıt sayısına eşit).
	if i.ntxt >= ins_txt_slots {
		return ''
	}
	s := i.ntxt
	i.ntxt++
	i.txt_len[s] = if null_text { put_str(mut i.txt[s], 0, 'yok') } else { put_uint(mut i.txt[s], 0, v) }
	if i.nhits < ins_hit_cap {
		i.hits[i.nhits] = InsHit{
			kind:  hit_text
			comp:  comp
			field: field
			id:    id
			slot:  s
		}
		i.nhits++
	}
	return unsafe { tos(&i.txt[s][0], i.txt_len[s]) }
}

fn (mut i Inspector) hit(kind u8, comp u16, field u16, id u32, val f32) {
	if i.nhits >= ins_hit_cap {
		return
	}
	i.hits[i.nhits] = InsHit{
		kind:  kind
		comp:  comp
		field: field
		id:    id
		val:   val
	}
	i.nhits++
}

// Bileşen düzeni göçü: alan indeksli hata yuvaları ve açık sürükleme grubunun bileşeni geçersiz (çağıran grubu kapatır).
fn (mut i Inspector) reset_layout() {
	for k in 0 .. ins_err_slots {
		i.errs[k].used = false
	}
	i.err_next = 0
	i.group_comp = 0
}

fn (i &Inspector) err_slot(id ecs.EntityID, comp u16, field u16) int {
	for k in 0 .. ins_err_slots {
		if i.errs[k].used && i.errs[k].id == id && i.errs[k].comp == comp && i.errs[k].field == field {
			return k
		}
	}
	return -1
}

fn (i &Inspector) err_text(id ecs.EntityID, comp u16, field u16) string {
	k := i.err_slot(id, comp, field)
	if k < 0 {
		return ''
	}
	return unsafe { tos(&i.errs[k].text[0], i.errs[k].len) }
}

fn (mut i Inspector) clear_err(id ecs.EntityID, comp u16, field u16) {
	k := i.err_slot(id, comp, field)
	if k >= 0 {
		i.errs[k].used = false
	}
}

// Aralık hatası: mevcut yuva ya da sıradaki boş (yoksa dönüşlü) yuvaya yazılır.
fn (mut i Inspector) set_range_err(id ecs.EntityID, comp u16, field u16, cname string, f ecs.FieldSchema) {
	mut k := i.err_slot(id, comp, field)
	if k < 0 {
		k = i.err_next
		i.err_next = (i.err_next + 1) % ins_err_slots
	}
	i.errs[k].used = true
	i.errs[k].id = id
	i.errs[k].comp = comp
	i.errs[k].field = field
	mut n := put_str(mut i.errs[k].text, 0, cname)
	n = put_str(mut i.errs[k].text, n, '.')
	n = put_str(mut i.errs[k].text, n, f.name)
	n = put_str(mut i.errs[k].text, n, ' must be in [')
	n = put_bound(mut i.errs[k].text, n, if f.typ == .i32_ && !f.ranged { i32_lo } else { f.min })
	n = put_str(mut i.errs[k].text, n, ', ')
	n = put_bound(mut i.errs[k].text, n, if f.typ == .i32_ && !f.ranged { i32_hi } else { f.max })
	n = put_str(mut i.errs[k].text, n, ']')
	i.errs[k].len = n
}

// Aralık sınırı metni, protocol.range_text ile aynı biçim: tam sayı ondalıksız, değilse kısa ondalık. Tahsissiz.
// shortcut: ondalık sınırlar %.9g ile yazılır; protokolün ${x} biçimiyle her değerde aynı olmayabilir, upgrade: ortak biçimlendirici.
fn put_bound(mut out [status_cap]u8, at int, x f64) int {
	if x == math.floor(x) && math.abs(x) < 1e15 {
		mut n := at
		if x < 0 {
			n = put_str(mut out, n, '-')
		}
		return put_uint(mut out, n, u64(math.abs(x)))
	}
	mut buf := [32]u8{}
	mut blen := 0
	unsafe {
		blen = C.snprintf(&char(&buf[0]), 32, &char('%.9g'.str), x)
	}
	return put_str(mut out, at, unsafe { tos(&buf[0], blen) })
}

// Son karede çizilen bir inspektör widget'ının dikdörtgeni; yoksa none (testler ve tanı için).
pub fn (e &Editor) inspector_rect(c &ui.Context, kind u8, comp u16, field u16) ?ui.Rect {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == kind && h.comp == comp && h.field == field {
			return c.last_rect_id(h.id)
		}
	}
	return none
}

// Alan satırının sayı kutusu (son kare); senaryo girdisi için tıklama hedefi.
pub fn (e &Editor) field_rect(c &ui.Context, comp u16, field u16) ?ui.Rect {
	return e.inspector_rect(c, hit_field, comp, field)
}

// "Bileşen ekle" düğmesinin dikdörtgeni (son kare); bileşen kimliği varlık kimliğiyle kapsamlı olduğundan düz etiketle bulunmaz.
pub fn (e &Editor) add_component_rect(c &ui.Context) ?ui.Rect {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == hit_add {
			return c.last_rect_id(h.id)
		}
	}
	return none
}

// Seçili varlığın inspektörü: başlık #index, bileşen bölümleri, altta "Bileşen ekle". Seçim yoksa sönük metin.
pub fn (mut e Editor) inspector(mut c ui.Context, mut srv protocol.Server) {
	w := srv.world()
	reg := srv.registry()
	has, id := e.sv.selected()
	alive := has && w.is_alive(id)
	e.ins.nhits = 0
	e.ins.ntxt = 0
	// Sürükleme grubu açıkken seçim değişti ya da bileşen dışarıdan kaldırıldı: grup kapanır (geri alma kilitlenmez).
	if e.ins.grouping && (!alive || id != e.ins.group_id || !w.has(id, e.ins.group_comp)) {
		srv.history_end_group()
		e.ins.grouping = false
	}
	e.ins.empty = !alive
	if !alive {
		c.text('Inspector', .title, ui.text_primary)
		c.text('Seçim yok', .body, ui.text_muted)
		return
	}
	mut n := put_str(mut e.ins.title, 0, '#')
	n = put_uint(mut e.ins.title, n, u64(id.index()))
	e.ins.title_len = n
	c.text(unsafe { tos(&e.ins.title[0], e.ins.title_len) }, .title, ui.text_primary)
	c.push_id(int(id.index()))
	for comp in u16(0) .. reg.count() {
		if !w.has(id, comp) {
			continue
		}
		cs := reg.component(comp) or { continue }
		c.push_id(int(comp))
		e.ins.hit(hit_section, comp, 0, c.id(cs.name), 0)
		res := c.section_ex(cs.name, cs.name, ui.SectionOpts{
			trailing_icon: ui.Icon.trash
			trailing_tip:  'Bileşeni çıkar'
		})
		if res.trailing_clicked {
			e.comp_request(mut srv, 'component.remove', id, cs.name)
		} else if res.open {
			for fi, f in cs.fields {
				match f.typ {
					.f32_, .i32_ { e.field_row(mut c, mut srv, w, id, comp, cs.name, u16(fi), f) }
					.bool_ { e.bool_row(mut c, mut srv, w, id, comp, cs.name, u16(fi), f) }
					.entity, .symbol { e.text_row(mut c, w, id, comp, u16(fi), f) }
				}
			}
		}
		c.pop_id()
	}
	c.open('add_row', ui.Box{
		width:   ui.grow()
		height:  ui.fit()
		padding: ui.pad_xy(0, ui.space_2)
	})
	e.ins.hit(hit_add, 0, 0, c.id('add_component'), 0)
	if c.menu_button_ex('add_component', 'Bileşen ekle', ui.grow(), ui.Icon.plus) {
		for comp in u16(0) .. reg.count() {
			if w.has(id, comp) {
				continue
			}
			cs := reg.component(comp) or { continue }
			if c.menu_item(cs.name) {
				e.comp_request(mut srv, 'component.add', id, cs.name)
			}
		}
		c.menu_end()
	}
	c.close()
	c.open('fill_v', ui.Box{
		width:  ui.grow()
		height: ui.grow()
	})
	c.close()
	c.pop_id()
}

// Bir alan satırı: sayı alanı, sürükleme grubu, yazılı onay ve aralık denetimi.
fn (mut e Editor) field_row(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema) {
	is_int := f.typ == .i32_
	cur := if is_int {
		bits := w.get_field(id, comp, fi) or { return }
		f32(i32(u32(bits)))
	} else {
		read_f32(w, id, comp, fi) or { return }
	}
	mut v := cur
	c.property_row_begin(f.name)
	// Aralıklı alan: yazılı değer [min, max] dışındaysa reddedilir (alan düzenlemede kalır).
	lo := if f.ranged { f32(f.min) } else if is_int { f32(i32_lo) } else { f32(0) }
	hi := if f.ranged { f32(f.max) } else if is_int { f32(i32_hi) } else { f32(0) }
	// shortcut: i32 de f32 sayı alanıyla düzenlenir; f32 yalnız 2^24'e kadar tam sayı tutar, daha büyük değerler
	// yuvarlanır. upgrade: gerçek tamsayı widget'ı (ui'ya i64 alanı) 2^24 üstü değerler gerekince.
	res := c.number_field_ex(f.name, mut &v, ui.NumberFieldOpts{
		unit:     f.unit
		decimals: if is_int { 0 } else { 2 }
		step:     if is_int {
			f32(1)
		} else if f.unit == 'm' {
			f32(0.1)
		} else {
			f32(0.01)
		}
		readonly:   f.readonly
		error:      if f.readonly { '' } else { e.ins.err_text(id, comp, fi) }
		drag_clamp: f.ranged
		drag_min:   f32(f.min)
		drag_max:   f32(f.max)
		min:        lo
		max:        hi
		reject:     f.ranged || is_int
	})
	c.property_row_end()
	e.ins.hit(hit_field, comp, fi, c.id(f.name), v)
	if res.rejected {
		e.ins.set_range_err(id, comp, fi, cname, f)
	} else if res.escaped {
		e.ins.clear_err(id, comp, fi)
	}
	if res.drag_started {
		srv.history_begin_group()
		e.ins.grouping = true
		e.ins.group_id = id
		e.ins.group_comp = comp
		e.note_len = 0
	}
	if res.drag_cancelled {
		e.cancel_drag(mut srv, id, cname, f, v)
	} else if res.changed || res.committed {
		e.commit_field(mut srv, id, comp, cname, fi, f, cur, v)
	}
	if res.drag_ended && e.ins.grouping {
		srv.history_end_group()
		e.ins.grouping = false
	}
}

// Yazım: sürüklemede değer kenara kıstırılır (yazılı değer widget'ta reddedilir, buraya aralık dışı gelmez).
// Başarılı yazımda alanın hatası temizlenir.
fn (mut e Editor) commit_field(mut srv protocol.Server, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema, cur f32, v f32) {
	mut out := v
	if f.ranged {
		lo := f32(f.min)
		hi := f32(f.max)
		if out < lo || out > hi {
			out = if out < lo { lo } else { hi }
		}
	}
	if f.typ == .i32_ {
		out = f32(math.round(out)) // en yakın tamsayı
	}
	if out != cur {
		e.field_request(mut srv, id, cname, f, out)
	}
	e.ins.clear_err(id, comp, fi)
}

// bool alanı: onay kutusu; tıklama tek component.set (tek geri alma adımı).
fn (mut e Editor) bool_row(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema) {
	bits := w.get_field(id, comp, fi) or { return }
	mut v := bits != 0
	c.property_row_begin(f.name)
	c.push_id(int(fi))
	e.ins.hit(hit_bool, comp, fi, c.id(''), if v { f32(1) } else { f32(0) })
	// Etiket sütunda zaten yazılı; kutunun kendi etiketi boş.
	changed := c.checkbox_ex('', mut &v, !f.readonly)
	c.pop_id()
	c.property_row_end()
	if changed && !f.readonly {
		mut r := ReqBuf{}
		r.begin('component.set')
		r.param_entity('entity', id)
		r.param_str('component', cname)
		r.param_str('field', f.name)
		r.param_bool('value', v)
		_ = editor_request(mut e, mut srv, r.end(), 'istek')
	}
}

// entity ve symbol alanları: salt okunur metin (entity: yok ya da sayı; symbol: sayı).
fn (mut e Editor) text_row(mut c ui.Context, w &ecs.World, id ecs.EntityID, comp u16, fi u16, f ecs.FieldSchema) {
	bits := w.get_field(id, comp, fi) or { return }
	c.property_row_begin(f.name)
	c.push_id(int(fi))
	s := e.ins.hit_text_row(comp, fi, c.id('v'), f.typ == .entity && bits == u64(ecs.null_entity), bits)
	// Salt okunur sayı alanıyla aynı kutu (yükseklik, dolgu, kenarlık, sönük metin).
	c.open('v', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.control_h)
		padding:     ui.pad_xy(ui.space_2, 0)
		gap:         ui.space_2
		align_cross: .center
		bg:          ui.surface_2
		border:      ui.border_strong
		border_w:    1
		radius:      ui.radius_control
		clip:        true
	})
	c.text(s, .mono, ui.text_muted)
	c.close()
	c.pop_id()
	c.property_row_end()
}

// Sürükleme iptali (Esc): grup geri alınır, yığına girmez. Taşmada değer başlangıca yazılır ve grup normal kapanır.
// v, iptal anındaki başlangıç değeridir (sayı alanı Esc'te onu döndürür).
fn (mut e Editor) cancel_drag(mut srv protocol.Server, id ecs.EntityID, cname string, f ecs.FieldSchema, v f32) {
	if !e.ins.grouping {
		return
	}
	e.ins.grouping = false
	srv.history_cancel_group() or {
		e.field_request(mut srv, id, cname, f, v)
		srv.history_end_group()
		e.set_note('geri alma geçmişi doldu; değer geri yüklendi')
	}
}

// component.set (tek alan) editör kaynağıyla.
fn (mut e Editor) field_request(mut srv protocol.Server, id ecs.EntityID, cname string, f ecs.FieldSchema, v f32) {
	mut r := ReqBuf{}
	r.begin('component.set')
	r.param_entity('entity', id)
	r.param_str('component', cname)
	r.param_str('field', f.name)
	if f.typ == .i32_ {
		x := math.round(f64(v))
		r.param_int('value', int(if x < i32_lo { i32_lo } else if x > i32_hi { i32_hi } else { x }))
	} else {
		r.param_f32('value', v)
	}
	_ = editor_request(mut e, mut srv, r.end(), 'istek')
}

// component.add / component.remove (bileşen adıyla, değersiz).
fn (mut e Editor) comp_request(mut srv protocol.Server, method string, id ecs.EntityID, cname string) {
	mut r := ReqBuf{}
	r.begin(method)
	r.param_entity('entity', id)
	r.param_str('component', cname)
	_ = editor_request(mut e, mut srv, r.end(), 'istek')
}

// Son karede inspektör "Seçim yok" gösterdi mi (okuma; testler için).
pub fn (e &Editor) inspector_empty() bool {
	return e.ins.empty
}

// Son karede bir alan satırında gösterilen değer (sayı alanının çizdiği değerle aynı; bool için 1 ya da 0); yoksa none
// (testler için).
pub fn (e &Editor) inspector_shown(comp u16, field u16) ?f32 {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if (h.kind == hit_field || h.kind == hit_bool) && h.comp == comp && h.field == field {
			return h.val
		}
	}
	return none
}

// Son karede salt okunur (entity, symbol) alan satırının metni; yoksa none (testler için).
pub fn (e &Editor) inspector_text(comp u16, field u16) ?string {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == hit_text && h.comp == comp && h.field == field {
			return unsafe { tos(&e.ins.txt[h.slot][0], e.ins.txt_len[h.slot]).clone() }
		}
	}
	return none
}
