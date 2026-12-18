module ecs

import strconv

pub const max_components = 64
pub const max_fields = 16

// Min/max verilmeyen alanlar için f32 aralığı; f32 alanın hiçbir değeri dışarıda kalmaz.
const default_range = 3.4028234663852886e38

// Betik alanları için sayısal kimlik; register[T] bunu .symbol olarak eşler.
pub type Symbol = u32

pub enum FieldType as u8 {
	f32_
	i32_
	bool_
	entity
	symbol
}

pub fn (t FieldType) name() string {
	return match t {
		.f32_ { 'f32' }
		.i32_ { 'i32' }
		.bool_ { 'bool' }
		.entity { 'entity' }
		.symbol { 'symbol' }
	}
}

// Depolamadaki bayt boyu; entity 8 bayt (EntityID u64).
pub fn (t FieldType) size() u32 {
	return match t {
		.f32_, .i32_, .bool_, .symbol { u32(4) }
		.entity { u32(8) }
	}
}

pub struct FieldSchema {
pub mut:
	name     string
	typ      FieldType
	unit     string
	min      f64
	max      f64
	desc     string
	readonly bool
	// min ya da max öznitelikle açıkça verildiyse true: varsayılan ±f32 aralığı değildir.
	ranged bool
}

pub struct ComponentSchema {
pub:
	id     u16
	name   string
	fields []FieldSchema
	// define ile çalışma zamanında eklenen bileşen.
	script bool
}

pub fn (s &ComponentSchema) field_index(name string) ?u16 {
	for i, f in s.fields {
		if f.name == name {
			return u16(i)
		}
	}
	return none
}

// Önce register[T] ile statik bileşenler, sonra define ile betik bileşenleri id alır.
pub struct Registry {
mut:
	comps []ComponentSchema
	// İlk define'da comps.len değeri; statik bileşenler [0, static_n) aralığındadır.
	static_n u16
	defined  bool
}

// Tip başına varsayılan alan: f32 ve i32 tam aralık, diğerleri 0..0 (aralıksız).
pub fn default_field(name string, typ FieldType) FieldSchema {
	return match typ {
		.f32_ { FieldSchema{name: name, typ: typ, min: -default_range, max: default_range} }
		.i32_ { FieldSchema{name: name, typ: typ, min: -2147483648, max: 2147483647} }
		else { FieldSchema{name: name, typ: typ} }
	}
}

pub fn (mut r Registry) register[T]() !u16 {
	if r.defined {
		return error('statik bileşen tanımdan sonra kaydedilemez: ${T.name}')
	}
	if r.comps.len >= max_components {
		return error('bileşen üst sınırı aşıldı: ${max_components}')
	}
	// T.name modül önekiyle gelir (ecs.Transform); önek atılır.
	name := T.name.all_after_last('.')
	if r.find(name) != none {
		return error('bileşen zaten kayıtlı: ${name}')
	}
	mut fields := []FieldSchema{}
	$for f in T.fields {
		mut t := FieldType.f32_
		// EntityID u64 takma adıdır; ayrı bir dal olarak entity tipine eşlenir.
		$if f.typ is f32 {
			t = .f32_
		} $else $if f.typ is i32 {
			t = .i32_
		} $else $if f.typ is bool {
			t = .bool_
		} $else $if f.typ is EntityID {
			t = .entity
		} $else $if f.typ is Symbol {
			t = .symbol
		} $else {
			return error('desteklenmeyen alan tipi: ${name}.${f.name}')
		}
		mut fs := default_field(f.name, t)
		fs.name = f.name
		// Öznitelik biçimi: `unit: 'm'`; tek kelimelik olan `readonly` gibi bayraktır.
		// Bilinmeyen anahtar hata verir: yazım hatası (ör. `unt`) sessizce yutulmaz.
		for attr in f.attrs {
			parts := attr.split_nth(': ', 2)
			if parts.len == 1 {
				if parts[0] == 'readonly' {
					fs.readonly = true
					continue
				}
				return error('bilinmeyen öznitelik: ${name}.${f.name} (${parts[0]})')
			}
			value := parts[1].trim("'")
			match parts[0] {
				'unit' {
					fs.unit = value
				}
				'desc' {
					fs.desc = value
				}
				'min' {
					fs.ranged = true
					fs.min = strconv.atof64(value) or {
						return error('min sayıya çevrilemedi: ${name}.${f.name}')
					}
				}
				'max' {
					fs.ranged = true
					fs.max = strconv.atof64(value) or {
						return error('max sayıya çevrilemedi: ${name}.${f.name}')
					}
				}
				else {
					return error('bilinmeyen öznitelik: ${name}.${f.name} (${parts[0]})')
				}
			}
		}
		fields << fs
	}
	if fields.len > max_fields {
		return error('alan üst sınırı aşıldı: ${name} (${max_fields})')
	}
	id := u16(r.comps.len)
	r.comps << ComponentSchema{
		id:     id
		name:   name
		fields: fields
	}
	return id
}

pub fn (r &Registry) count() u16 {
	return u16(r.comps.len)
}

pub fn (r &Registry) static_count() u16 {
	return if r.defined { r.static_n } else { u16(r.comps.len) }
}

// Çalışma zamanında bileşen tanımlar; hata olursa kayıt değişmez.
pub fn (mut r Registry) define(name string, fields []FieldSchema) !u16 {
	if r.comps.len >= max_components {
		return error('bileşen üst sınırı aşıldı: ${max_components}')
	}
	if !is_identifier(name) {
		return error('geçersiz bileşen adı: "${name}"')
	}
	if r.find(name) != none {
		return error('bileşen zaten kayıtlı: ${name}')
	}
	if fields.len == 0 || fields.len > max_fields {
		return error('alan sayısı 1..${max_fields} olmalı: ${name}')
	}
	for i, f in fields {
		if !is_identifier(f.name) {
			return error('geçersiz alan adı: ${name}."${f.name}"')
		}
		for g in fields[..i] {
			if g.name == f.name {
				return error('alan adı tekrarlı: ${name}.${f.name}')
			}
		}
		if f.ranged && f.typ != .f32_ && f.typ != .i32_ {
			return error('aralık yalnız f32 ve i32 alanda olabilir: ${name}.${f.name}')
		}
		// Sınırlar tipin değer aralığında ve sonlu olmalı (NaN de elenir): depolama kesilmesin.
		lim := if f.typ == .i32_ { 2147483648.0 } else { default_range }
		lo_ok := f.min >= -lim && f.min <= (if f.typ == .i32_ { 2147483647.0 } else { default_range })
		hi_ok := f.max >= -lim && f.max <= (if f.typ == .i32_ { 2147483647.0 } else { default_range })
		if (f.typ == .f32_ || f.typ == .i32_) && !(lo_ok && hi_ok) {
			return error('min/max ${f.typ.name()} aralığı dışında: ${name}.${f.name}')
		}
		if f.min > f.max {
			return error('min max değerinden büyük: ${name}.${f.name}')
		}
	}
	if !r.defined {
		r.static_n = u16(r.comps.len)
		r.defined = true
	}
	id := u16(r.comps.len)
	// Büyüme eski tamponu bırakmaz (V, GC'siz sızdırır): elle büyütülür.
	if r.comps.len == r.comps.cap {
		mut bigger := []ComponentSchema{cap: r.comps.cap * 2 + 4}
		bigger << r.comps
		unsafe { r.comps.free() }
		r.comps = bigger
	}
	r.comps << ComponentSchema{
		id:     id
		name:   name
		fields: fields.clone()
		script: true
	}
	return id
}

// Betik bileşeninin alanlarını yeniden tanımlar (id ve ad sabit); doğrulama define ile aynıdır, hata olursa kayıt
// değişmez. Depo göçü World.migrate_script_stores ile yapılır.
pub fn (mut r Registry) redefine(id u16, fields []FieldSchema) ! {
	if int(id) >= r.comps.len || !r.comps[id].script {
		return error('yalnız betik bileşeni yeniden tanımlanabilir: ${id}')
	}
	// Doğrulama için boş bir kayıtta define denenir (aynı kurallar, tek kaynak).
	mut probe := Registry{}
	probe.define(r.comps[id].name, fields)!
	probe.free()
	// Önce klonlanır, sonra eski dizi bırakılır: fields eski diziyle aynı olsa da güvenli.
	cloned := fields.clone()
	unsafe { r.comps[id].fields.free() }
	r.comps[id] = ComponentSchema{
		id:     id
		name:   r.comps[id].name
		fields: cloned
		script: true
	}
}

// clone'un ya da define'ların V heap'teki dizilerini bırakır; ikinci çağrı zararsızdır.
pub fn (mut r Registry) free() {
	for i in 0 .. r.comps.len {
		unsafe { r.comps[i].fields.free() }
	}
	unsafe { r.comps.free() }
	r.static_n = 0
	r.defined = false
}

// Yalnız geri alma içindir: define'ın hemen ardından başarısız olan depo ekleme sonrası kaydı n bileşene indirir.
// n statik sayıya düşerse define bilgisi de sıfırlanır.
pub fn (mut r Registry) truncate(n u16) {
	if int(n) >= r.comps.len {
		return
	}
	for i in int(n) .. r.comps.len {
		unsafe { r.comps[i].fields.free() }
	}
	r.comps.trim(int(n))
	if r.defined && n <= r.static_n {
		r.defined = false
		r.static_n = 0
	}
}

// Alanlar dahil tam bağımsız kopya: kopyaya yapılan tanım orijinali değiştirmez.
pub fn (r &Registry) clone() Registry {
	mut out := Registry{
		comps:    []ComponentSchema{cap: r.comps.len}
		static_n: r.static_n
		defined:  r.defined
	}
	for c in r.comps {
		out.comps << ComponentSchema{
			id:     c.id
			name:   c.name
			fields: c.fields.clone()
			script: c.script
		}
	}
	return out
}

// Ad, tip, sıra, aralık, birim, açıklama ve salt okunurluk; id ve script karşılaştırılmaz.
pub fn same_layout(a ComponentSchema, b ComponentSchema) bool {
	if a.name != b.name || a.fields.len != b.fields.len {
		return false
	}
	for i, fa in a.fields {
		fb := b.fields[i]
		if fa.name != fb.name || fa.typ != fb.typ || fa.min != fb.min || fa.max != fb.max || fa.unit != fb.unit || fa.desc != fb.desc || fa.readonly != fb.readonly || fa.ranged != fb.ranged {
			return false
		}
	}
	return true
}

fn is_identifier(s string) bool {
	if s.len == 0 {
		return false
	}
	for i, c in s {
		ok := (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || c == `_` || (i > 0 && c >= `0` && c <= `9`)
		if !ok {
			return false
		}
	}
	return true
}

pub fn (r &Registry) component(id u16) ?ComponentSchema {
	if int(id) >= r.comps.len {
		return none
	}
	return r.comps[id]
}

pub fn (r &Registry) find(name string) ?u16 {
	for c in r.comps {
		if c.name == name {
			return c.id
		}
	}
	return none
}
