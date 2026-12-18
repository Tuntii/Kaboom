module editor

import protocol
import ui

// Betik paneli (M6c Görev 5): sol sütunun altında katlanabilir "Betikler" bölümü. Satır: durum noktası, ad, işleyici sayısı,
// yeniden yükle ve kaldır. Seçili betiğin derleme hataları ve son 8 çalışma hatası altta. Tüm metinler sabit tamponlarda
// kurulur: boşta kare tahsis etmez (derleme hatası metni yalnız hata kümesi değişince, çalışma hataları 500 ms yoklamada).
// Dünyaya yazım yalnız script.load / script.reload / script.unload istekleriyle olur.

const sp_max_rows = 24 // shortcut: en çok 24 betik satırı çizilir; fazlası listede görünmez, upgrade: gerekirse büyütülür.
const sp_err_slots = 8
const sp_poll_ms = f64(500)
const sp_tip_cap = 320
const sp_h_min = f32(96)
const sp_h_max = f32(420)
const sp_dot = f32(8)
const sp_ok = u8(0)
const sp_bad = u8(1)
const sp_gone = u8(2)

// Çalışma hatası halkasında bir kayıt (script.errors yanıtından kopyalanır).
struct RtErr {
mut:
	text [status_cap]u8
	len  int
	a    int // konum metninin sonu
	b    int // hata kodunun sonu (kod [a+1, b), ileti [b+1, len))
}

struct ScriptPanel {
mut:
	h        f32  = 272 // panel yüksekliği (ayırıcı değiştirir); plan C11'deki 160'tan sapma: 160'ta çalışma hataları kaydırmanın ardında kalıyordu
	open     bool = true // bölüm açık mı (bir kare geriden)
	n        int
	names    [sp_max_rows][status_cap]u8
	name_len [sp_max_rows]int
	counts   [sp_max_rows][status_cap]u8
	count_n  [sp_max_rows]int
	handlers [sp_max_rows]int
	state    [sp_max_rows]u8
	refus    [sp_max_rows]u8 // protocol.refusal_*: izleyici yeniden yüklemesi bekliyor
	row_r    [sp_max_rows]ui.Rect
	reload_r [sp_max_rows]ui.Rect
	remove_r [sp_max_rows]ui.Rect
	load_r   ui.Rect
	sel      [status_cap]u8
	more     [status_cap]u8 // "+N satır daha" metni
	more_n   int
	errs_top bool // seçim değişti: hata alanı kaydırması başa alınır
	sel_len  int
	// Seçili betiğin derleme hataları.
	ce_sig  u64
	ce_n    int
	ce_more int
	ce_text [sp_err_slots][status_cap]u8
	ce_len  [sp_err_slots]int
	ce_a    [sp_err_slots]int
	ce_b    [sp_err_slots]int
	ce_tip  [sp_err_slots][sp_tip_cap]u8 // ipucu: tam ileti — kod açıklaması
	tip_len [sp_err_slots]int
	ce_doc  [sp_err_slots]int // doc_codes indeksi; -1: açıklama yok
	// schema.script hata açıklamaları: ilk hatada bir kez alınır.
	docs_loaded bool
	doc_codes   []string
	doc_descs   []string
	// Çalışma hataları: 8'lik halka (en eskisi head), 500 ms'de bir script.errors.
	rt_sel     [status_cap]u8 // halkanın ait olduğu betik (seçim değişince sıfırlanır)
	rt_sel_len int
	rt        [sp_err_slots]RtErr
	rt_head   int
	rt_n      int
	polled    bool
	poll_ms   f64
	poll_tick u64
	last_tick u64
	seen      int // last_tick'te zaten alınmış kayıt sayısı (since_tick dahil olduğundan tekrar ayıklanır)
	// Düzen göçü sayacı (layout_generation).
	layout_seen int
}

fn (e &Editor) sp_name(i int) string {
	return unsafe { tos(&e.sp.names[i][0], e.sp.name_len[i]) }
}

fn (e &Editor) sp_sel() string {
	return unsafe { tos(&e.sp.sel[0], e.sp.sel_len) }
}

// Kare başı: düzen göçü sıfırlaması, satır önbelleği, çalışma hatası yoklaması, derleme hatası metinleri.
fn (mut e Editor) sp_frame(mut srv protocol.Server) {
	e.sp_layout_sync(mut srv)
	e.sp_sync(srv)
	e.sp_poll(mut srv)
	e.sp_ce_sync(mut srv)
}

// Düzen göçü sayacı değiştiyse yerleşim önbellekleri sıfırlanır. Kare başında ve panelin kendi göç düğmelerinden hemen sonra
// çağrılır (inspector aynı karede daha sonra çizilir: bayat alan hatası bir kare görünmesin).
fn (mut e Editor) sp_layout_sync(mut srv protocol.Server) {
	lg := srv.layout_generation()
	if lg != e.sp.layout_seen {
		e.sp.layout_seen = lg
		// Göç geçmişi temizler ve alan indekslerini değiştirir: açık sürükleme grubu ve alan hataları geçersiz.
		if e.ins.grouping {
			srv.history_end_group()
			e.ins.grouping = false
		}
		e.ins.reset_layout()
		e.hier.reset_layout(srv.registry())
	}
}

fn (mut e Editor) sp_sync(srv &protocol.Server) {
	n := srv.script_count()
	e.sp.n = if n < sp_max_rows { n } else { sp_max_rows }
	mut found := false
	for i in 0 .. e.sp.n {
		info := srv.script_info_at(i)
		e.sp.name_len[i] = put_str(mut e.sp.names[i], 0, info.name)
		e.sp.handlers[i] = info.handlers
		e.sp.refus[i] = info.refusal
		e.sp.count_n[i] = put_uint(mut e.sp.counts[i], 0, u64(info.handlers))
		e.sp.state[i] = if info.missing {
			sp_gone
		} else if !info.ok {
			sp_bad
		} else {
			sp_ok
		}
		if e.sp_name(i) == e.sp_sel() {
			found = true
		}
	}
	// Seçili betik kalktıysa ya da hiç seçilmediyse ilk betik seçilir.
	if !found {
		e.sp.sel_len = if e.sp.n > 0 { put_str(mut e.sp.sel, 0, e.sp_name(0)) } else { 0 }
	}
	// Çalışma hatası halkası yalnız seçili betiğindir: seçim değişince sıfırlanır ve sunucu halkasından baştan okunur.
	if e.sp_sel() != unsafe { tos(&e.sp.rt_sel[0], e.sp.rt_sel_len) } {
		e.sp.rt_sel_len = put_str(mut e.sp.rt_sel, 0, e.sp_sel())
		e.sp.rt_n = 0
		e.sp.rt_head = 0
		e.sp.last_tick = 0
		e.sp.seen = 0
		e.sp.polled = false
		e.sp.errs_top = true
	}
}

// script.errors yoklaması: 500 ms'de en çok bir kez, betik varken ve tick değişmişken. since_tick dahil olduğundan son tick'in
// zaten alınmış kayıtları (seen) atlanır; info kayıtları sayılır ama gösterilmez.
fn (mut e Editor) sp_poll(mut srv protocol.Server) {
	if e.sp.n == 0 {
		return
	}
	// shortcut: duraklatılmışken tick değişmeden oluşan çalışma hataları tick ilerleyene (ya da seçim değişene) dek görünmez; script.errors her çağrıda dizi ayırdığı için boşta yoklanmaz. upgrade: sunucuda hata sayacı izlenir.
	if e.sp.polled && (srv.tick() == e.sp.poll_tick || e.now_ms - e.sp.poll_ms < sp_poll_ms) {
		return
	}
	e.sp.polled = true
	e.sp.poll_ms = e.now_ms
	e.sp.poll_tick = srv.tick()
	// shortcut: sıfırlama yalnız yoklama anında ve tick geriye gitmişse algılanır; sim.reset sonrası tick, eski tick'e erişene dek halka bayat kalabilir. upgrade: world_generation izlenir.
	if srv.tick() < e.sp.last_tick {
		e.sp.last_tick = 0
		e.sp.seen = 0
		e.sp.rt_n = 0
		e.sp.rt_head = 0
	}
	mut r := ReqBuf{}
	r.begin('script.errors')
	r.param_int('since_tick', int(e.sp.last_tick))
	resp := editor_reply(mut srv, r.end()) or { return }
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	list := res.get('errors') or { return }
	old_tick := e.sp.last_tick
	old_seen := e.sp.seen
	mut idx := 0
	for i in 0 .. list.len() {
		it := list.at(i) or { continue }
		tv := it.get('tick') or { continue }
		tick := u64(tv.f64())
		if tick == old_tick {
			idx++
			if idx <= old_seen {
				continue
			}
			e.sp.seen = idx
		} else if tick > e.sp.last_tick {
			e.sp.last_tick = tick
			e.sp.seen = 1
		} else {
			e.sp.seen++
		}
		kind := if k := it.get('kind') { k.str() } else { '' }
		if kind != 'error' {
			continue
		}
		script := if s := it.get('script') { s.str() } else { '' }
		if script != e.sp_sel() {
			continue
		}
		code := if c := it.get('code') { c.str() } else { '' }
		msg := if m := it.get('message') { m.str() } else { '' }
		line := if l := it.get('line') { int(l.f64()) } else { 0 }
		col := if c := it.get('col') { int(c.f64()) } else { 0 }
		e.sp_rt_push(tick, line, col, code, msg)
	}
}

fn (mut e Editor) sp_rt_push(tick u64, line int, col int, code string, msg string) {
	mut slot := (e.sp.rt_head + e.sp.rt_n) % sp_err_slots
	if e.sp.rt_n == sp_err_slots {
		slot = e.sp.rt_head
		e.sp.rt_head = (e.sp.rt_head + 1) % sp_err_slots
	} else {
		e.sp.rt_n++
	}
	mut n := put_str(mut e.sp.rt[slot].text, 0, 't')
	n = put_uint(mut e.sp.rt[slot].text, n, tick)
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_uint(mut e.sp.rt[slot].text, n, u64(line))
	n = put_str(mut e.sp.rt[slot].text, n, ':')
	n = put_uint(mut e.sp.rt[slot].text, n, u64(col))
	e.sp.rt[slot].a = n
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_str(mut e.sp.rt[slot].text, n, code)
	e.sp.rt[slot].b = n
	n = put_str(mut e.sp.rt[slot].text, n, ' ')
	n = put_str(mut e.sp.rt[slot].text, n, msg)
	e.sp.rt[slot].len = n
}

// k. en yeni çalışma hatasının halka slotu (halka yalnız seçili betiğindir); yoksa -1.
fn (e &Editor) sp_rt_nth(k int) int {
	if k < 0 || k >= e.sp.rt_n {
		return -1
	}
	return (e.sp.rt_head + e.sp.rt_n - 1 - k) % sp_err_slots
}

// schema.script'in error_codes tablosu (kod → açıklama): ilk derleme hatasında bir kez; yanıt arenada, dizeler kopyalanır.
fn (mut e Editor) sp_load_docs(mut srv protocol.Server) {
	e.sp.docs_loaded = true
	mut r := ReqBuf{}
	r.begin('schema.script')
	resp := editor_reply(mut srv, r.end()) or { return }
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	list := res.get('error_codes') or { return }
	for i in 0 .. list.len() {
		it := list.at(i) or { continue }
		code := it.get('code') or { continue }
		desc := it.get('desc') or { continue }
		e.sp.doc_codes << code.str().clone()
		e.sp.doc_descs << desc.str().clone()
	}
}

fn (e &Editor) sp_doc_index(code string) int {
	for i in 0 .. e.sp.doc_codes.len {
		if e.sp.doc_codes[i] == code {
			return i
		}
	}
	return -1
}

// Seçili betiğin derleme hatası metinleri: hata kümesi (imza) değişince yeniden kurulur; aksi halde tahsis yok.
fn (mut e Editor) sp_ce_sync(mut srv protocol.Server) {
	if e.sp.sel_len == 0 {
		e.sp.ce_n = 0
		e.sp.ce_more = 0
		e.sp.ce_sig = 0
		return
	}
	sel := e.sp_sel()
	errs := srv.script_compile_errors(sel)
	mut sig := u64(errs.len) * 1000003 + u64(errs.data)
	for i in 0 .. e.sp.sel_len {
		sig = sig * 31 + u64(e.sp.sel[i])
	}
	for i in 0 .. errs.len {
		if i >= sp_err_slots {
			break
		}
		sig = sig * 31 + u64(errs[i].line) * 7 + u64(errs[i].col) + u64(errs[i].message.len) * 13 +
			u64(int(errs[i].code))
	}
	if sig == e.sp.ce_sig {
		return
	}
	e.sp.ce_sig = sig
	e.sp.ce_n = if errs.len < sp_err_slots { errs.len } else { sp_err_slots }
	e.sp.ce_more = errs.len - e.sp.ce_n
	if e.sp.ce_n > 0 && !e.sp.docs_loaded {
		e.sp_load_docs(mut srv)
	}
	for i in 0 .. e.sp.ce_n {
		er := errs[i]
		file := srv.script_compile_error_file(sel, i)
		mut n := put_str(mut e.sp.ce_text[i], 0, label_of(file))
		n = put_str(mut e.sp.ce_text[i], n, ':')
		n = put_uint(mut e.sp.ce_text[i], n, u64(er.line))
		n = put_str(mut e.sp.ce_text[i], n, ':')
		n = put_uint(mut e.sp.ce_text[i], n, u64(er.col))
		e.sp.ce_a[i] = n
		n = put_str(mut e.sp.ce_text[i], n, ' ')
		// name() her çağrıda yeni dize ayırır: kopyalandıktan sonra bırakılır.
		code := er.code.name()
		n = put_str(mut e.sp.ce_text[i], n, code)
		e.sp.ce_doc[i] = e.sp_doc_index(code)
		unsafe { code.free() }
		e.sp.ce_b[i] = n
		n = put_str(mut e.sp.ce_text[i], n, ' ')
		n = put_str(mut e.sp.ce_text[i], n, er.message)
		e.sp.ce_len[i] = n
		// İpucu: tam ileti, varsa kod açıklaması.
		mut t := put_tip(mut e.sp.ce_tip[i], 0, er.message)
		if e.sp.ce_doc[i] >= 0 {
			t = put_tip(mut e.sp.ce_tip[i], t, ' — ')
			t = put_tip(mut e.sp.ce_tip[i], t, e.sp.doc_descs[e.sp.ce_doc[i]])
		}
		e.sp.tip_len[i] = t
	}
}

// put_str'in ipucu tamponu (sp_tip_cap) için biçimi: sığmayan bayt kesilir, kesim UTF-8 sınırına çekilir.
fn put_tip(mut out [sp_tip_cap]u8, at int, s string) int {
	mut take := s.len
	if at + take > sp_tip_cap {
		take = sp_tip_cap - at
	}
	for take > 0 && take < s.len && (s[take] & 0xC0) == 0x80 {
		take--
	}
	mut n := at
	for i in 0 .. take {
		out[n] = s[i]
		n++
	}
	return n
}

// Test ve tanı kancaları: son karede çizilen dikdörtgenler (bir kare geriden).
pub fn (e &Editor) script_row_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.row_r[i]
		}
	}
	return none
}

pub fn (e &Editor) script_reload_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.reload_r[i]
		}
	}
	return none
}

pub fn (e &Editor) script_remove_rect(name string) ?ui.Rect {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == name {
			return e.sp.remove_r[i]
		}
	}
	return none
}

// "Betik yükle" düğmesi (bölüm başlığının sağında).
pub fn (e &Editor) script_load_rect() ?ui.Rect {
	if e.sp.load_r.w <= 0 {
		return none
	}
	return e.sp.load_r
}

pub fn (e &Editor) script_count() int {
	return e.sp.n
}

pub fn (e &Editor) script_name(i int) string {
	return e.sp_name(i)
}

pub fn (e &Editor) script_handlers(i int) int {
	return e.sp.handlers[i]
}

// "ok", "error" ya da "missing".
pub fn (e &Editor) script_status(i int) string {
	return match e.sp.state[i] {
		sp_bad { 'error' }
		sp_gone { 'missing' }
		else { 'ok' }
	}
}

// İzleyici yeniden yüklemesinin neden beklediği (sabit metin, tahsis yok); bekleyen yoksa boş.
fn sp_refusal_str(r u8) string {
	return match r {
		protocol.refusal_recording { 'Bekliyor: kayıt sürüyor (1008)' }
		protocol.refusal_busy { 'Bekliyor: düzenleme sürüyor (1017)' }
		protocol.refusal_budget { 'Bütçe aşıldı (1015); dosya yeniden kaydedilene dek beklenir' }
		protocol.refusal_unreadable { 'Dosya okunamıyor; yeniden kaydedilene dek beklenir' }
		else { '' }
	}
}

// i. betiğin bekleyen izleyici yeniden yüklemesinin nedeni; yoksa boş.
pub fn (e &Editor) script_refusal_text(i int) string {
	if i < 0 || i >= e.sp.n {
		return ''
	}
	return sp_refusal_str(e.sp.refus[i])
}

// i. derleme hatası satırı ("dosya:satır:sütun KOD ileti"); yoksa boş.
pub fn (e &Editor) script_error_text(i int) string {
	if i < 0 || i >= e.sp.ce_n {
		return ''
	}
	return unsafe { tos(&e.sp.ce_text[i][0], e.sp.ce_len[i]) }
}

// i. derleme hatasının hata kodu açıklaması (ipucu); yoksa boş.
pub fn (e &Editor) script_error_hint(i int) string {
	if i < 0 || i >= e.sp.ce_n || e.sp.ce_doc[i] < 0 {
		return ''
	}
	return e.sp.doc_descs[e.sp.ce_doc[i]]
}

// i. derleme hatasının ipucu metni (tam ileti — kod açıklaması); yoksa boş.
pub fn (e &Editor) script_error_tip(i int) string {
	if i < 0 || i >= e.sp.ce_n {
		return ''
	}
	return unsafe { tos(&e.sp.ce_tip[i][0], e.sp.tip_len[i]) }
}

// Seçili betiğin k. en yeni çalışma hatası satırı; yoksa boş.
pub fn (e &Editor) script_runtime_text(k int) string {
	slot := e.sp_rt_nth(k)
	if slot < 0 {
		return ''
	}
	return unsafe { tos(&e.sp.rt[slot].text[0], e.sp.rt[slot].len) }
}

// Seçili betiğin görünen çalışma hatası sayısı (en çok 8).
pub fn (e &Editor) script_runtime_count() int {
	mut n := 0
	for e.sp_rt_nth(n) >= 0 {
		n++
	}
	return n
}

pub fn (e &Editor) script_selected() string {
	return e.sp_sel()
}

// Düğme sonucunun bildirimi: başarıda "<done><ad>", derleme hatasında ilk hata. Yanıt arenada; metin tampona kopyalanır.
fn (mut e Editor) sp_report(resp string, name string, done string) {
	v := protocol.parse(resp) or { return }
	res := v.get('result') or { return }
	ok := if o := res.get('ok') { o.as_bool() } else { true }
	mut n := 0
	if ok {
		n = put_str(mut e.note, 0, done)
		n = put_str(mut e.note, n, name)
	} else {
		n = put_str(mut e.note, 0, 'derleme hatası: ')
		n = put_str(mut e.note, n, name)
		if errs := res.get('errors') {
			if first := errs.at(0) {
				n = put_str(mut e.note, n, ' ')
				n = put_uint(mut e.note, n, u64(if l := first.get('line') { int(l.f64()) } else { 0 }))
				n = put_str(mut e.note, n, ':')
				n = put_uint(mut e.note, n, u64(if c := first.get('col') { int(c.f64()) } else { 0 }))
				n = put_str(mut e.note, n, ' ')
				n = put_str(mut e.note, n, if m := first.get('message') { m.str() } else { '' })
			}
		}
	}
	e.note_len = n
}

fn (mut e Editor) sp_named(mut srv protocol.Server, method string, name string, what string, done string) {
	mut r := ReqBuf{}
	r.begin(method)
	r.param_str('name', name)
	resp := editor_request(mut e, mut srv, r.end(), what) or { return }
	e.sp_report(resp, name, done)
	e.sp_layout_sync(mut srv)
}

// Yol eşitliği: büyük/küçük harf ve \ / farkı yok sayılır (Windows); tahsis yok.
fn same_path(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		mut x := if a[i] == `\\` { u8(`/`) } else { a[i] }
		mut y := if b[i] == `\\` { u8(`/`) } else { b[i] }
		if x >= `A` && x <= `Z` {
			x += 32
		}
		if y >= `A` && y <= `Z` {
			y += 32
		}
		if x != y {
			return false
		}
	}
	return true
}

// Yol alanında Enter (mod .script_load): betik adı dosya adının uzantısız kısmıdır.
fn (mut e Editor) script_load_commit(mut srv protocol.Server, path string) {
	base := label_of(path)
	mut stem := base
	for i := base.len - 1; i > 0; i-- {
		if base[i] == `.` {
			stem = unsafe { tos(base.str, i) }
			break
		}
	}
	// Aynı adlı başka dosyadan yüklü betik sessizce değiştirilmez (script.load aynı adı yeniden yükleme sayar ve düzeni göçürebilir).
	for i in 0 .. srv.script_count() {
		info := srv.script_info_at(i)
		if info.name == stem && info.path != '' && !same_path(info.path, path) {
			e.flash_error('aynı adlı betik başka yoldan yüklü: ', info.path)
			return
		}
	}
	mut r := ReqBuf{}
	r.begin('script.load')
	r.param_str('name', stem)
	r.param_str('path', path)
	resp := editor_request(mut e, mut srv, r.end(), 'betik yükleme') or { return }
	e.file_field = .idle
	e.sp_report(resp, stem, 'betik yüklendi: ')
	e.sp_layout_sync(mut srv)
}

// Yatay ayırıcı: yukarı sürükleme paneli büyütür.
fn (mut e Editor) sp_splitter(mut c ui.Context) {
	id := c.id('split_s')
	it := c.interact(id, false)
	if it.dragging {
		e.sp.h -= it.drag_dy
	}
	if e.sp.h < sp_h_min {
		e.sp.h = sp_h_min
	}
	if e.sp.h > sp_h_max {
		e.sp.h = sp_h_max
	}
	t := c.hover_t(id, it.hovered || it.dragging)
	c.open('split_s', ui.Box{
		dir:        .column
		width:      ui.grow()
		height:     ui.fixed(ui.splitter_w)
		align_main: .center
	})
	c.open('split_s_line', ui.Box{
		width:  ui.grow()
		height: ui.fixed(1)
		bg:     ui.mix(ui.border, ui.accent, t)
	})
	c.close()
	c.close()
}

// Satır sonundaki kare ikon düğmesi (row_h); tıklandıysa true ve çizilen dikdörtgen.
fn (mut e Editor) sp_icon_btn(mut c ui.Context, label string, icon ui.Icon, tip string) (bool, ui.Rect) {
	id := c.id(label)
	it := c.interact(id, true)
	t := c.hover_t(id, it.hovered)
	c.open(label, ui.Box{
		width:       ui.fixed(ui.row_h)
		height:      ui.fixed(ui.row_h)
		align_main:  .center
		align_cross: .center
		bg:          ui.mix(ui.surface_hover.with_alpha(0), ui.surface_hover, t)
		radius:      ui.radius_control
	})
	c.icon(icon, ui.text_secondary)
	c.close()
	c.tooltip(tip)
	return it.clicked, c.prev_rect(id) or { ui.Rect{} }
}

fn (mut e Editor) sp_row(mut c ui.Context, mut srv protocol.Server, i int) {
	name := e.sp_name(i)
	c.push_id(i)
	rid := c.id('srow')
	it := c.interact(rid, true)
	t := c.hover_t(rid, it.hovered)
	state := e.sp.state[i]
	waiting := state != sp_gone && e.sp.refus[i] != protocol.refusal_none
	cnt := if state == sp_gone {
		'dosya yok'
	} else if waiting {
		'bekliyor'
	} else {
		unsafe { tos(&e.sp.counts[i][0], e.sp.count_n[i]) }
	}
	// Ad için kalan genişlik: önceki karedeki satır eksi dolgu, nokta, sayı, iki düğme ve aralıklar.
	row_w := (c.prev_rect(rid) or { ui.Rect{ w: f32(1e9) } }).w
	name_room := row_w - ui.space_3 - ui.space_1 - sp_dot - c.atlas().measure(cnt, .caption) - 2 * ui.row_h - 5 * ui.space_1
	c.open('srow', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.row_h)
		padding:     ui.Pad{
			l: ui.space_3
			r: ui.space_1
		}
		gap:         ui.space_1
		align_cross: .center
		bg:          if name == e.sp_sel() {
			ui.selection_bg
		} else {
			ui.mix(ui.surface_hover.with_alpha(0), ui.surface_hover, t)
		}
	})
	c.open('dot', ui.Box{
		width:  ui.fixed(sp_dot)
		height: ui.fixed(sp_dot)
		radius: sp_dot / 2
		bg:     match state {
			sp_bad { ui.danger }
			sp_gone { ui.warning }
			else { ui.success }
		}
	})
	c.close()
	c.text_trunc(name, .body, ui.text_primary, name_room)
	c.spacer()
	c.open('count', ui.Box{
		width:  ui.fit()
		height: ui.fit()
	})
	c.text(cnt, .caption, if state == sp_gone || waiting { ui.warning } else { ui.text_muted })
	c.close()
	c.tooltip(if state == sp_gone {
		'dosya bulunamadı; betik yüklü kalır'
	} else if waiting {
		sp_refusal_str(e.sp.refus[i])
	} else {
		'işleyici sayısı'
	})
	reload, rr := e.sp_icon_btn(mut c, 'reload', .refresh, 'Yeniden yükle')
	remove, dr := e.sp_icon_btn(mut c, 'remove', .trash, 'Kaldır (geri alınamaz)')
	c.close()
	e.sp.row_r[i] = c.prev_rect(rid) or { ui.Rect{} }
	e.sp.reload_r[i] = rr
	e.sp.remove_r[i] = dr
	c.pop_id()
	if reload {
		e.sp_named(mut srv, 'script.reload', name, 'yeniden yükleme', 'betik yeniden yüklendi: ')
	} else if remove {
		e.sp_named(mut srv, 'script.unload', name, 'kaldırma', 'betik kaldırıldı: ')
	} else if it.clicked {
		e.sp.sel_len = put_str(mut e.sp.sel, 0, name)
	}
}

// Sol sütunun altındaki Betikler bölümü (hiyerarşinin altında).
fn (mut e Editor) script_panel(mut c ui.Context, mut srv protocol.Server) {
	if e.sp.open {
		e.sp_splitter(mut c)
	}
	c.open('scripts', ui.Box{
		dir:    .column
		width:  ui.grow()
		height: ui.fixed(if e.sp.open { e.sp.h } else { ui.row_h })
		clip:   true
	})
	c.open('script_head', ui.Box{
		width:   ui.grow()
		height:  ui.fit()
		padding: ui.Pad{
			l: ui.space_2
			r: ui.space_1
		}
	})
	c.push_id(1)
	tid := c.id('trail')
	c.pop_id()
	res := c.section_ex('script_sec', 'Betikler', ui.SectionOpts{
		trailing_icon: ui.Icon.plus
		trailing_tip:  'Betik yükle'
	})
	e.sp.load_r = c.prev_rect(tid) or { ui.Rect{} }
	c.close()
	e.sp.open = res.open
	if res.trailing_clicked {
		e.show_field(.script_load)
	}
	if !res.open {
		c.close()
		return
	}
	// Hata satırları için kalan genişlik (önceki kare): hata kutusu eksi yan dolgular.
	room := (c.prev_rect(c.id('script_rows')) or { ui.Rect{ w: f32(1e9) } }).w - 2 * ui.space_3
	// Betik satırları kendi kutusunda: sığmazsa kaydırılır, hata alanına en az başlık + bir satır + alt bilgi ve iç boşluk (sp_lines'ın pad_v'si) kalır.
	lh := c.atlas().line_height(.caption)
	has_errs := e.sp.ce_n > 0 || e.script_runtime_count() > 0 || e.sp_sel_refusal() != protocol.refusal_none
	rows_cap := e.sp.h - ui.row_h - (if has_errs { 3 * lh + 2 * ui.space_1 + ui.space_2 + 1 } else { f32(0) })
	rows_h := f32(e.sp.n) * ui.row_h
	rows_over := rows_h > rows_cap
	c.open('script_rows', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   if rows_over { ui.fixed(rows_cap) } else { ui.fit() }
		scroll_y: true
	})
	if e.sp.n == 0 {
		c.open('script_none', ui.Box{
			width:   ui.grow()
			height:  ui.fit()
			padding: ui.pad_xy(ui.space_3, ui.space_1)
		})
		c.text('Betik yok', .caption, ui.text_muted)
		c.close()
	}
	for i in 0 .. e.sp.n {
		e.sp_row(mut c, mut srv, i)
	}
	c.close()
	e.sp_lines(mut c, room, if rows_over { rows_cap } else { rows_h })
	c.close()
}

fn (e &Editor) sp_sel_index() int {
	for i in 0 .. e.sp.n {
		if e.sp_name(i) == e.sp_sel() {
			return i
		}
	}
	return -1
}

fn (e &Editor) sp_sel_refusal() u8 {
	i := e.sp_sel_index()
	return if i >= 0 { e.sp.refus[i] } else { protocol.refusal_none }
}

// Reddedilmiş yeniden yükleme: derleme hataları var ama betik hâlâ işleyicilerle (önceki sürüm) çalışıyor.
fn (e &Editor) sp_rejected() bool {
	i := e.sp_sel_index()
	return i >= 0 && e.sp.ce_n > 0 && e.sp.handlers[i] > 0
}

// Hata satırı: konum (ikincil renk), kod (vurgu rengi), ileti (ikincil, kısaltılır). seg: konum sonu a, kod sonu b.
fn (mut e Editor) sp_err_row(mut c ui.Context, text string, a int, b int, accent ui.Color, room f32) {
	c.open('erow', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fit()
		gap:         ui.space_1
		align_cross: .center
	})
	// Çok uzun dosya adı ya da kod tamponu doldurduysa bölümler geçersizdir: satır tek parça gösterilir.
	if a < 0 || b <= a || b >= text.len {
		c.text_trunc(text, .caption, ui.text_secondary, room)
		c.close()
		return
	}
	// Dilim değil görünüm: text[..a] her karede yeni dize ayırırdı.
	loc := unsafe { tos(text.str, a) }
	code := unsafe { tos(text.str + a + 1, b - a - 1) }
	msg := unsafe { tos(text.str + b + 1, text.len - b - 1) }
	c.text(loc, .caption, ui.text_secondary)
	c.text(code, .caption, accent)
	left := room - c.atlas().measure(loc, .caption) - c.atlas().measure(code, .caption) - 2 * ui.space_1
	c.text_trunc(msg, .caption, ui.text_secondary, if left > 24 { left } else { 24 })
	c.close()
}

// Seçili betiğin hata alanı: "Derleme hataları" (ipucu: tam ileti — kod açıklaması), reddedilmiş yeniden yükleme notu,
// "Çalışma hataları" (en yeni üstte). Sığmayan satırlar kaydırılır; altta "+N satır daha" yazar.
fn (mut e Editor) sp_lines(mut c ui.Context, room f32, rows_used f32) {
	rt_n := e.script_runtime_count()
	wait := e.sp_sel_refusal()
	if e.sp.ce_n == 0 && rt_n == 0 && wait == protocol.refusal_none {
		return
	}
	rejected := e.sp_rejected()
	mut total := 0
	if wait != protocol.refusal_none {
		total++
	}
	if e.sp.ce_n > 0 {
		total += 1 + e.sp.ce_n
		if e.sp.ce_more > 0 {
			total++
		}
		if rejected {
			total++
		}
	}
	if rt_n > 0 {
		total += 1 + rt_n
	}
	// Kaç satır sığar: panel yüksekliği eksi başlık ve betik satırları (kareden bağımsız hesap, titreşmez). Sığmazsa kutu
	// tam satır sayısına sabitlenir (yarım satır kesilmez) ve altına "+N satır daha" eklenir.
	lh := c.atlas().line_height(.caption)
	pad_v := ui.space_1 + ui.space_2
	avail := e.sp.h - ui.row_h - rows_used
	over := f32(total) * lh + pad_v > avail
	mut vis := total
	if over {
		vis = int((avail - lh - ui.space_1 - pad_v) / lh)
		if vis < 1 {
			vis = 1
		}
	}
	hidden := total - vis
	if e.sp.errs_top {
		c.scroll_to('script_errs', 0)
		e.sp.errs_top = false
	}
	c.open('script_errs', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   if over { ui.fixed(f32(vis) * lh + ui.space_1) } else { ui.fit() }
		padding:  ui.Pad{
			l: ui.space_3
			t: ui.space_1
			r: ui.space_3
			b: if over { f32(0) } else { ui.space_2 }
		}
		clip:     true
		scroll_y: true
	})
	if wait != protocol.refusal_none {
		c.text_trunc(sp_refusal_str(wait), .caption, ui.warning, room)
	}
	if e.sp.ce_n > 0 {
		c.text('Derleme hataları', .caption, ui.text_muted)
		for i in 0 .. e.sp.ce_n {
			c.push_id(i)
			text := e.script_error_text(i)
			e.sp_err_row(mut c, text, e.sp.ce_a[i], e.sp.ce_b[i], ui.danger, room)
			tip := e.script_error_tip(i)
			if tip.len > 0 {
				c.tooltip(tip)
			}
			c.pop_id()
		}
		if e.sp.ce_more > 0 {
			c.text('+ daha fazla hata', .caption, ui.text_muted)
		}
		if rejected {
			c.text_trunc('Reddedildi; önceki sürüm çalışıyor', .caption, ui.text_muted, room)
		}
	}
	if rt_n > 0 {
		c.text('Çalışma hataları', .caption, ui.text_muted)
		for k in 0 .. rt_n {
			c.push_id(100 + k)
			slot := e.sp_rt_nth(k)
			text := unsafe { tos(&e.sp.rt[slot].text[0], e.sp.rt[slot].len) }
			e.sp_err_row(mut c, text, e.sp.rt[slot].a, e.sp.rt[slot].b, ui.warning, room)
			c.pop_id()
		}
	}
	c.close()
	if over {
		c.open('script_more', ui.Box{
			width:   ui.grow()
			height:  ui.fit()
			padding: ui.Pad{
				l: ui.space_3
				b: ui.space_1
			}
		})
		// Alt bilgi kaydırma konumunu izler: yalnız şu an görünen aralığın altında kalan satırlar sayılır.
		mut below := hidden - int(c.scroll_offset('script_errs') / lh + 0.5)
		if below < 0 {
			below = 0
		}
		e.sp.more_n = 0
		if below > 0 {
			mut n := put_uint(mut e.sp.more, 0, u64(below))
			n = put_str(mut e.sp.more, n, ' satır daha (kaydır)')
			e.sp.more_n = n
		}
		c.text(unsafe { tos(&e.sp.more[0], e.sp.more_n) }, .caption, ui.text_muted)
		c.close()
	}
}
