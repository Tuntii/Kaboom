module protocol

import math
import strings
import ecs
import os
import winfile

// strtof std sınıfıdır, V sarmalayıcısı yoktur.
fn C.strtof(s &char, endp voidptr) f32
fn C.strtod(s &char, endp voidptr) f64

// En kısa geri-dönüşlü f32 metni (testler ve kısa kullanım için; yeni string ayırır).
pub fn f32_text(v f32) string {
	mut b := strings.new_builder(16)
	defer {
		unsafe { b.free() }
	}
	write_f32_text(mut b, v)
	return b.str()
}

// f32_text'in tampona yazan hali: tick dışı döngüde (scene_text) V heap tahsisi yapmaz.
// Kural: |v| < 1e7 ve tamsayı ise tam sayı olarak (100, 9999999);
// aksi halde p = 1..9 için %.*g denenir ve strtof ile bit-eşit geri okunan ilk p kullanılır
// (1/3 → 0.33333334, 1e7 → 1e+07). Sonsuz ve NaN JSON'da olmadığı için metin olarak döner (inf, -inf, nan).
fn write_f32_text(mut b strings.Builder, v f32) {
	x := f64(v)
	if v != v {
		b.write_string('nan')
		return
	}
	if x > max_f32 {
		b.write_string('inf')
		return
	}
	if x < -max_f32 {
		b.write_string('-inf')
		return
	}
	if math.f32_bits(v) == 0x80000000 {
		b.write_string('-0')
		return
	}
	// Tamsayılar sabit noktada yazılır: %g 100'ü "1e+02" diye yazar, bu da bir tamsayı için okunaksızdır.
	if x == math.floor(x) && math.abs(x) < 1e7 {
		b.write_decimal(i64(x))
		return
	}
	mut buf := [32]u8{}
	for p in 1 .. 10 {
		unsafe {
			C.snprintf(&char(&buf[0]), 32, &char('%.*g'.str), p, x)
		}
		// strtof yuvarlamayı IEEE ile yapar: bit-eşit geri okunan ilk p en kısa metindir.
		if math.f32_bits(C.strtof(&char(&buf[0]), unsafe { nil })) == math.f32_bits(v) {
			unsafe { b.write_ptr(&u8(&buf[0]), int(C.strlen(&char(&buf[0])))) }
			return
		}
	}
	// Dokuz basamak her f32'yi geri döndürür; buraya gelinmez.
	b.write_string('${x}')
}

// Bileşen ve alan adları tanımlayıcıdır: JSON'a kaçışsız yazılır.
fn scene_ident(name string) bool {
	if name.len == 0 {
		return false
	}
	for c in name {
		if !(c.is_letter() || c.is_digit() || c == `_`) {
			return false
		}
	}
	return true
}

// Anahtar yazar: "name": (kaçışsız; ad tanımlayıcıdır).
fn write_scene_key(mut b strings.Builder, name string) {
	b.write_u8(`"`)
	b.write_string(name)
	b.write_string('":')
}

// Şema sınırı (min/max) için en kısa geri-dönüşlü f64 metni; tampon ayırmaz.
fn write_f64_text(mut b strings.Builder, x f64) {
	if x == math.floor(x) && math.abs(x) < 1e15 && math.f64_bits(x) != 0x8000000000000000 {
		b.write_decimal(i64(x))
		return
	}
	mut buf := [32]u8{}
	for p in 1 .. 18 {
		unsafe {
			C.snprintf(&char(&buf[0]), 32, &char('%.*g'.str), p, x)
		}
		if p == 17 || C.strtod(&char(&buf[0]), unsafe { nil }) == x {
			break
		}
	}
	unsafe { b.write_ptr(&u8(&buf[0]), int(C.strlen(&char(&buf[0])))) }
}

// Serbest metin (unit, desc) JSON dizesi olarak: tırnak, ters bölü ve denetim karakterleri kaçışlanır.
fn write_scene_string(mut b strings.Builder, s string) {
	b.write_u8(`"`)
	for c in s {
		match c {
			`"` { b.write_string('\\"') }
			`\\` { b.write_string('\\\\') }
			`\n` { b.write_string('\\n') }
			`\r` { b.write_string('\\r') }
			`\t` { b.write_string('\\t') }
			else {
				if c < 0x20 {
					b.write_string('\\u00')
					b.write_u8(`0` + (c >> 4))
					b.write_u8(if c & 15 < 10 { `0` + (c & 15) } else { `a` + (c & 15) - 10 })
				} else {
					b.write_u8(c)
				}
			}
		}
	}
	b.write_u8(`"`)
}

// Betik bileşeni şeması (v2 "components"): yalnız script bileşenler, id sırasıyla.
fn write_scene_schema(mut b strings.Builder, reg &ecs.Registry) {
	b.write_string(',"components":[')
	for id in reg.static_count() .. reg.count() {
		schema := reg.component(id) or { continue }
		assert scene_ident(schema.name)
		if id > reg.static_count() {
			b.write_u8(`,`)
		}
		b.write_string('{"name":"')
		b.write_string(schema.name)
		b.write_string('","fields":[')
		for fi, f in schema.fields {
			assert scene_ident(f.name)
			if fi > 0 {
				b.write_u8(`,`)
			}
			b.write_string('{"name":"')
			b.write_string(f.name)
			b.write_string('","type":"')
			b.write_string(f.typ.name())
			b.write_u8(`"`)
			if f.ranged {
				b.write_string(',"min":')
				write_f64_text(mut b, f.min)
				b.write_string(',"max":')
				write_f64_text(mut b, f.max)
			}
			if f.unit.len > 0 {
				b.write_string(',"unit":')
				write_scene_string(mut b, f.unit)
			}
			if f.desc.len > 0 {
				b.write_string(',"desc":')
				write_scene_string(mut b, f.desc)
			}
			if f.readonly {
				b.write_string(',"readonly":true')
			}
			b.write_u8(`}`)
		}
		b.write_string(']}')
	}
	b.write_u8(`]`)
}

// e'nin dosyadaki sırası: kendisinden önceki canlı varlıkların sayısı (shortcut: O(n) tarama; çok başvurulu büyük sahnede indeks tablosuna geçilir).
fn scene_ordinal(alloc &ecs.EntityAllocator, e ecs.EntityID) int {
	mut k := 0
	for i in u32(0) .. e.index() {
		if _ := alloc.handle_at(i) {
			k++
		}
	}
	return k
}

// .vscene metni: canlı varlıklar index sırasıyla, bileşenler kayıt sırasıyla, alanlar şema sırasıyla.
// readonly alanlar (prev_*) yazılmaz: sistem her kare yeniden hesaplar. Yalnız f32 alanlar yazılır (entity.get ile aynı).
pub fn scene_text(w &ecs.World, reg &ecs.Registry) string {
	mut b := strings.new_builder(256)
	// Tampon str() sonrası da ayrılmış kalır: serbest bırakılır (str kopya döndürür).
	defer {
		unsafe { b.free() }
	}
	alloc := w.entities()
	// Betik bileşeni yoksa v1 (bayt bayt eskisi gibi); varsa v2 ve şema bölümü.
	has_script := reg.static_count() < reg.count()
	b.write_string(if has_script { '{"format":"vscene","version":2,"capacity":' } else { '{"format":"vscene","version":1,"capacity":' })
	b.write_decimal(i64(w.capacity()))
	if has_script {
		write_scene_schema(mut b, reg)
	}
	b.write_string(',"entities":[')
	b.write_u8(`\n`)
	mut first := true
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		if !first {
			b.write_string(',\n')
		}
		first = false
		b.write_string('{"components":{')
		mut first_comp := true
		for id in u16(0) .. reg.count() {
			if !w.has(e, id) {
				continue
			}
			// Kayıt id'leri 0..count arasındadır: eksik bileşen ya da değer bir iç hatadır, sessizce atlanmaz.
			schema := reg.component(id) or {
				assert false, 'registry has no component ${id} (entity ${u64(e)})'
				return ''
			}
			assert scene_ident(schema.name)
			if !first_comp {
				b.write_u8(`,`)
			}
			first_comp = false
			write_scene_key(mut b, schema.name)
			b.write_u8(`{`)
			mut first_field := true
			for fi, f in schema.fields {
				if f.readonly {
					continue
				}
				assert scene_ident(f.name)
				bits := w.get_field(e, id, u16(fi)) or {
					assert false, 'entity ${u64(e)} has no value for ${schema.name}.${f.name}'
					return ''
				}
				if !first_field {
					b.write_u8(`,`)
				}
				first_field = false
				write_scene_key(mut b, f.name)
				match f.typ {
					.f32_ {
						val := math.f32_from_bits(u32(bits))
						// Sonsuz ve NaN JSON sayısı değildir: tırnaklı metin olarak yazılır.
						quote := math.is_nan(f64(val)) || math.is_inf(f64(val), 0)
						if quote {
							b.write_u8(`"`)
						}
						write_f32_text(mut b, val)
						if quote {
							b.write_u8(`"`)
						}
					}
					.i32_ { b.write_decimal(i64(i32(u32(bits)))) }
					.bool_ { b.write_string(if u32(bits) != 0 { 'true' } else { 'false' }) }
					.entity {
						// Dosyada varlık sırası: canlı olmayan başvuru null olur (yükleme dünyayı baştan kurar).
						ref := ecs.EntityID(bits)
						if bits == u64(ecs.null_entity) || !alloc.is_alive(ref) {
							b.write_string('null')
						} else {
							b.write_decimal(i64(scene_ordinal(alloc, ref)))
						}
					}
					.symbol { b.write_decimal(i64(u32(bits))) }
				}
			}
			b.write_u8(`}`)
		}
		b.write_string('}}')
	}
	if !first {
		b.write_u8(`\n`)
	}
	b.write_string(']}\n')
	return b.str()
}

// C:x, C:..\x ve çıplak C: (sürücünün geçerli dizinine göre çözülür).
fn is_drive_relative(path string) bool {
	return path.len >= 2 && path[1] == `:` && (path.len == 2 || (path[2] != `/` && path[2] != `\\`))
}

// Windows ayrılmış aygıt adı: ilk '.' öncesi gövde (sondaki boşluk ve noktalar atılmış), büyük/küçük harf duyarsız.
fn is_reserved_device(comp string) bool {
	stem := comp.all_before('.').trim_right(' .').to_upper()
	if stem in ['CON', 'PRN', 'AUX', 'NUL'] {
		return true
	}
	return stem.len == 4 && (stem.starts_with('COM') || stem.starts_with('LPT')) && stem[3] >= `1` && stem[3] <= `9`
}

// path, root dizininin içinde mi; içindeyse dosya çağrısına verilecek normal mutlak yolu döner (denetlenen yol = açılan yol).
// İkisi de mutlak ve normal (.. çözülmüş), Windows'ta büyük/küçük harf duyarsız. Önek hilesine karşı bileşen sınırı
// denetlenir: kök C:\a, C:\ab\x yolunu kabul etmez. Sürücüye göreli yol (C:x, C:..\x) reddedilir: sürücünün geçerli
// dizinine göre çözülür, denetim bunu göremez. Sembolik bağlar ve birleşim noktaları çözülmez.
fn resolve_in_root(root string, path string) ?string {
	if is_drive_relative(path) {
		return none
	}
	$if windows {
		// İlk iki karakterden sonra ':' alternatif veri akışıdır (a.txt:s); ayrılmış aygıt adları dosya değildir.
		if path.len > 2 && path[2..].contains(':') {
			return none
		}
		for comp in path.replace('\\', '/').split('/') {
			if is_reserved_device(comp) {
				return none
			}
		}
	}
	abs := os.abs_path(path)
	mut r := os.abs_path(root).replace('\\', '/')
	mut p := abs.replace('\\', '/')
	$if windows {
		r = r.to_lower()
		p = p.to_lower()
	}
	if !r.ends_with('/') {
		r += '/'
	}
	if p + '/' == r || p.starts_with(r) {
		return abs
	}
	return none
}

// Dosyayı okur ve UTF-8 BOM'unu atar; CRLF satır sonları cJSON için boşluktur.
fn load_scene_text(path string) !string {
	raw := winfile.read_file(path)!
	defer {
		unsafe { raw.free() }
	}
	mut from := 0
	if raw.len >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF {
		from = 3
	}
	return raw[from..].bytestr()
}

// Atomik yazım: önce <path>.tmp (yazılamazsa winfile tmp'yi siler), sonra yerine taşınır.
// Taşıma başarısızsa tmp silinir; var olan path bu noktaya kadar dokunulmaz.
fn save_scene_atomic(path string, text string) ! {
	tmp := path + '.tmp'
	defer {
		unsafe { tmp.free() }
	}
	data := text.bytes()
	defer {
		unsafe { data.free() }
	}
	winfile.write_file(tmp, data)!
	winfile.replace_file(tmp, path)!
}
