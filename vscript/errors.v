module vscript

// Sabit liste: dil belgesinde ve schema.script'te aynen yer alır. Sıra değişmez, yalnız sona eklenir.
pub enum ErrCode as u8 {
	e_syntax
	e_bad_token
	e_unknown_component
	e_unknown_field
	e_readonly
	e_unknown_builtin
	e_arity
	e_undeclared
	e_shadow
	e_bad_event
	e_outside_loop
	e_too_many_locals
	e_too_many_consts
	e_too_many_fields
	e_jump_too_far
	e_too_deep
	// Çalışma zamanı (M6a Görev 6)
	e_type
	e_div_zero
	e_missing_component
	e_dead_entity
	e_fuel
	e_queue_full
	e_bad_pc
	// M6b Görev 5
	e_bad_component
	e_component_conflict
	// M6c Görev 2
	e_redefine_after_use
	// Arena Görev 1
	e_unknown_key
	// Arena Görev 2
	e_capacity
}

// Ajana giden ad: E_SYNTAX gibi.
pub fn (c ErrCode) name() string {
	return c.str().to_upper()
}

pub const max_errors = 16

pub struct CompileError {
pub:
	line    u32
	col     u32
	len     u32
	code    ErrCode
	message string
	hint    string // varsa en yakın geçerli ad
}

pub struct CompileResult {
pub:
	chunk  ?Chunk
	errors []CompileError
}

// ---- Derleyici mesaj şablonları (B7) ----
// Derleyicinin ürettiği her mesaj buradaki bir şablondur; {ad} gibi yer tutucular fill() ile
// doldurulur. reference.v hata satırlarını compile_msgs'ten üretir, reference_test.v çağrı
// yerlerinin yalnız bu sabitleri kullandığını denetler.

// E_SYNTAX
const msg_expect = '{ne} bekleniyor, {bulunan} bulundu'
const msg_expr_expected = 'ifade bekleniyor, {bulunan} bulundu'
const msg_stmt_end = 'deyim sonu bekleniyor, {bulunan} bulundu'
const msg_bad_number = 'geçersiz sayı {bulunan}'
const msg_unknown_block = 'bilinmeyen blok {ad}; yalnız @event ve @component var'
const msg_top_level = 'üst düzeyde yalnız @event ve @component bloğu olabilir'
const msg_empty_script = 'betik boş: en az bir @event ya da @component bekleniyor'
const msg_expr_stmt = 'ifade deyim olarak kullanılamaz; atama ya da yerleşik çağrı bekleniyor'
// E_BAD_TOKEN
const msg_bad_char = "beklenmeyen karakter '{karakter}'"
const msg_string_unsupported = 'string desteklenmiyor'
const msg_unclosed_comment = 'kapanmamış blok yorumu'
const msg_non_ascii = 'ASCII olmayan karakter'
const msg_bad_token = 'geçersiz token'
const msg_unclosed_string = 'kapanmamış string'
// E_BAD_COMPONENT
const msg_bad_field_type = "bilinmeyen alan tipi '{ad}'; geçerli tipler: f32, i32, bool, entity, symbol"
const msg_dup_field = "'{bileşen}.{alan}' alanı zaten tanımlı"
const msg_too_many_comp_fields = "'{bileşen}' bileşeni en çok 16 alan taşıyabilir"
const msg_no_fields = "'{bileşen}' bileşeni en az bir alan içermeli"
const msg_unknown_attr = "bilinmeyen öznitelik '{ad}'; geçerliler: min, max, unit, desc, readonly"
const msg_range_type = "aralık yalnız f32 ve i32 alanda olabilir: '{alan}'"
const msg_range_order = "'{alan}' alanında min, max değerinden büyük"
const msg_bad_component = 'geçersiz bileşen tanımı: {neden}'
// E_COMPONENT_CONFLICT
const msg_component_conflict = "'{ad}' bileşeni zaten tanımlı ve düzeni farklı; çekirdek bileşen değişmez, betik bileşeninin düzeni yalnız betik yeniden yüklenirken değişir; düzeni eşleyin ya da yeni ad seçin"
// E_REDEFINE_AFTER_USE
const msg_redefine_after_use = 'bileşen yeniden tanımlanmadan önce kullanıldı; @component bloğunu kullanımlardan önceye taşı'
// E_UNKNOWN_KEY
const msg_unknown_key = "bilinmeyen tuş '{ad}'; geçerliler: left, right, up, down, action, restart"
// E_TYPE (derleme zamanı)
const msg_key_literal = "key() argümanı tek tırnaklı tuş adı olmalı, örneğin key('left')"
// anlam hataları
const msg_unknown_component = "bilinmeyen bileşen '{ad}'"
const msg_unknown_field = "'{bileşen}' bileşeninde '{alan}' alanı yok"
const msg_readonly = "'{bileşen}.{alan}' salt okunur"
const msg_unknown_builtin = "bilinmeyen yerleşik '{ad}'"
const msg_arity = '{ad} {beklenen} argüman alır, {verilen} verildi'
const msg_undeclared = "'{ad}' tanımlı değil"
const msg_undeclared_assign = "'{ad}' tanımlı değil; ilk atama için ':=' kullanın"
const msg_shadow = "'{ad}' zaten tanımlı; başka ad seçin ya da '=' kullanın"
const msg_unknown_event = "bilinmeyen olay '{ad}'"
const msg_event_params = '{olay} {beklenen} parametre alır, {verilen} verildi'
const msg_dup_with = "'{ad}' bileşeni 'with' listesinde zaten var"
const msg_outside_loop = '{anahtar} döngü dışında'
const msg_too_many_locals = 'kayıtçı sınırı aşıldı (256); yerelleri ya da iç içe ifadeleri azaltın'
const msg_too_many_consts = 'sabit tablosu sınırı aşıldı (65536)'
const msg_too_many_fields = 'alan tablosu sınırı aşıldı (256 farklı alan)'
const msg_jump_too_far = 'atlama çok uzun (en çok 32768 buyruk); bloğu küçültün'
const msg_loop_too_long = 'döngü gövdesi çok uzun (en çok 32767 buyruk)'
const msg_block_too_deep = 'blok iç içeliği sınırı aşıldı ({sinir})'
const msg_expr_too_deep = 'ifade iç içeliği sınırı aşıldı ({sinir})'

// ---- Çalışma zamanı mesajları ----
// Yer tutucusuz sabitler (tick yolu tahsis yapmaz); vm.v err_message ve reference.v ErrDoc.template kullanır.
const msg_rt_type = 'işlenen tipi uygun değil'
const msg_rt_div_zero = 'sıfıra bölme'
const msg_rt_missing_component = 'varlıkta bileşen yok'
const msg_rt_dead_entity = 'varlık canlı değil'
const msg_rt_fuel = 'buyruk bütçesi bitti'
const msg_rt_queue_full = 'komut kuyruğu dolu'
const msg_rt_bad_pc = 'buyruk sayacı kodun dışında (bozuk chunk)'
const msg_rt_capacity = 'dünya kapasitesi dolu'

struct MsgTmpl {
	code ErrCode
	tmpl string
}

const compile_msgs = [
	MsgTmpl{.e_syntax, msg_expect},
	MsgTmpl{.e_syntax, msg_expr_expected},
	MsgTmpl{.e_syntax, msg_stmt_end},
	MsgTmpl{.e_syntax, msg_bad_number},
	MsgTmpl{.e_syntax, msg_unknown_block},
	MsgTmpl{.e_syntax, msg_top_level},
	MsgTmpl{.e_syntax, msg_empty_script},
	MsgTmpl{.e_syntax, msg_expr_stmt},
	MsgTmpl{.e_bad_token, msg_bad_char},
	MsgTmpl{.e_bad_token, msg_string_unsupported},
	MsgTmpl{.e_bad_token, msg_unclosed_comment},
	MsgTmpl{.e_bad_token, msg_non_ascii},
	MsgTmpl{.e_bad_token, msg_bad_token},
	MsgTmpl{.e_bad_token, msg_unclosed_string},
	MsgTmpl{.e_bad_component, msg_bad_field_type},
	MsgTmpl{.e_bad_component, msg_dup_field},
	MsgTmpl{.e_bad_component, msg_too_many_comp_fields},
	MsgTmpl{.e_bad_component, msg_no_fields},
	MsgTmpl{.e_bad_component, msg_unknown_attr},
	MsgTmpl{.e_bad_component, msg_range_type},
	MsgTmpl{.e_bad_component, msg_range_order},
	MsgTmpl{.e_bad_component, msg_bad_component},
	MsgTmpl{.e_component_conflict, msg_component_conflict},
	MsgTmpl{.e_redefine_after_use, msg_redefine_after_use},
	MsgTmpl{.e_unknown_key, msg_unknown_key},
	MsgTmpl{.e_type, msg_key_literal},
	MsgTmpl{.e_unknown_component, msg_unknown_component},
	MsgTmpl{.e_unknown_field, msg_unknown_field},
	MsgTmpl{.e_readonly, msg_readonly},
	MsgTmpl{.e_unknown_builtin, msg_unknown_builtin},
	MsgTmpl{.e_arity, msg_arity},
	MsgTmpl{.e_undeclared, msg_undeclared},
	MsgTmpl{.e_undeclared, msg_undeclared_assign},
	MsgTmpl{.e_shadow, msg_shadow},
	MsgTmpl{.e_bad_event, msg_unknown_event},
	MsgTmpl{.e_bad_event, msg_event_params},
	MsgTmpl{.e_bad_event, msg_dup_with},
	MsgTmpl{.e_outside_loop, msg_outside_loop},
	MsgTmpl{.e_too_many_locals, msg_too_many_locals},
	MsgTmpl{.e_too_many_consts, msg_too_many_consts},
	MsgTmpl{.e_too_many_fields, msg_too_many_fields},
	MsgTmpl{.e_jump_too_far, msg_jump_too_far},
	MsgTmpl{.e_jump_too_far, msg_loop_too_long},
	MsgTmpl{.e_too_deep, msg_block_too_deep},
	MsgTmpl{.e_too_deep, msg_expr_too_deep},
]

// fill('{a} ve {b}', 'a', '1', 'b', '2') = '1 ve 2'; kv anahtar/değer çiftleridir.
// Tek yer tutucuyu değiştirir; cur ara sonuçsa (şablonun kendisi değilse) bırakılır. Sonuç her zaman yeni V heap dizesidir.
fn subst(tmpl string, cur string, k string, v string) string {
	key := '{${k}}'
	n := cur.replace(key, v)
	unsafe { key.free() }
	if cur.str != tmpl.str {
		unsafe { cur.free() }
	}
	return n
}

// Derleyici sabit parametreli sürümleri kullanır: değişken sayılı fill her çağrıda argüman dizisi ayırıp sızdırırdı.
fn fill1(tmpl string, k1 string, v1 string) string {
	return subst(tmpl, tmpl, k1, v1)
}

fn fill2(tmpl string, k1 string, v1 string, k2 string, v2 string) string {
	return subst(tmpl, subst(tmpl, tmpl, k1, v1), k2, v2)
}

fn fill3(tmpl string, k1 string, v1 string, k2 string, v2 string, k3 string, v3 string) string {
	return subst(tmpl, subst(tmpl, subst(tmpl, tmpl, k1, v1), k2, v2), k3, v3)
}

fn fill(tmpl string, kv ...string) string {
	mut s := tmpl
	for i := 0; i + 1 < kv.len; i += 2 {
		s = subst(tmpl, s, kv[i], kv[i + 1])
	}
	// Hiç yer tutucu yoksa şablon aynen dönerdi: tüketici dönen dizeyi bırakabilsin diye kopyalanır.
	return if s.str == tmpl.str { s.clone() } else { s }
}
