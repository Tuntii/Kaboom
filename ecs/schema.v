module ecs

import strconv

pub const max_components = 64
pub const max_fields = 16

// Field range for fields without min/max: the full f32 range; no value of an f32 field is excluded.
const default_range = 3.4028234663852886e38

// Numeric id for script fields; register[T] maps it to .symbol.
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

// Byte size in storage; entity is 8 bytes (EntityID u64).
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
	// True if min or max was given explicitly: it is not the default ±f32 range.
	ranged bool
}

pub struct ComponentSchema {
pub:
	id     u16
	name   string
	fields []FieldSchema
	// Component added at runtime with define.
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

// First the static components with register[T], then the script components get ids with define.
pub struct Registry {
mut:
	comps []ComponentSchema
	// The comps.len value at the first define; static components are in the range [0, static_n).
	static_n u16
	defined  bool
}

// Default field per type: f32 and i32 full range, others 0..0 (no range).
pub fn default_field(name string, typ FieldType) FieldSchema {
	return match typ {
		.f32_ { FieldSchema{name: name, typ: typ, min: -default_range, max: default_range} }
		.i32_ { FieldSchema{name: name, typ: typ, min: -2147483648, max: 2147483647} }
		else { FieldSchema{name: name, typ: typ} }
	}
}

pub fn (mut r Registry) register[T]() !u16 {
	if r.defined {
		return error('static component cannot be registered after a define: ${T.name}')
	}
	if r.comps.len >= max_components {
		return error('component limit exceeded: ${max_components}')
	}
	// T.name comes with the module prefix (ecs.Transform); the prefix is dropped.
	name := T.name.all_after_last('.')
	if r.find(name) != none {
		return error('component already registered: ${name}')
	}
	mut fields := []FieldSchema{}
	$for f in T.fields {
		mut t := FieldType.f32_
		// EntityID is an alias of u64; it maps to the entity type as a separate branch.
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
			return error('unsupported field type: ${name}.${f.name}')
		}
		mut fs := default_field(f.name, t)
		fs.name = f.name
		// Attribute form: `unit: 'm'`; a single-word one like `readonly` is a flag.
		// An unknown key is an error: a typo (e.g. `unt`) is not swallowed silently.
		for attr in f.attrs {
			parts := attr.split_nth(': ', 2)
			if parts.len == 1 {
				if parts[0] == 'readonly' {
					fs.readonly = true
					continue
				}
				return error('unknown attribute: ${name}.${f.name} (${parts[0]})')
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
						return error('min is not a number: ${name}.${f.name}')
					}
				}
				'max' {
					fs.ranged = true
					fs.max = strconv.atof64(value) or {
						return error('max is not a number: ${name}.${f.name}')
					}
				}
				else {
					return error('unknown attribute: ${name}.${f.name} (${parts[0]})')
				}
			}
		}
		fields << fs
	}
	if fields.len > max_fields {
		return error('field limit exceeded: ${name} (${max_fields})')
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

// Defines a component at runtime; on error the registry does not change.
pub fn (mut r Registry) define(name string, fields []FieldSchema) !u16 {
	if r.comps.len >= max_components {
		return error('component limit exceeded: ${max_components}')
	}
	if !is_identifier(name) {
		return error('invalid component name: "${name}"')
	}
	if r.find(name) != none {
		return error('component already registered: ${name}')
	}
	if fields.len == 0 || fields.len > max_fields {
		return error('field count must be 1..${max_fields}: ${name}')
	}
	for i, f in fields {
		if !is_identifier(f.name) {
			return error('invalid field name: ${name}."${f.name}"')
		}
		for g in fields[..i] {
			if g.name == f.name {
				return error('duplicate field name: ${name}.${f.name}')
			}
		}
		if f.ranged && f.typ != .f32_ && f.typ != .i32_ {
			return error('range is only allowed on f32 and i32 fields: ${name}.${f.name}')
		}
		// Bounds must be finite and within the value range of the type (NaN is also rejected): storage must not be truncated.
		lim := if f.typ == .i32_ { 2147483648.0 } else { default_range }
		lo_ok := f.min >= -lim && f.min <= (if f.typ == .i32_ { 2147483647.0 } else { default_range })
		hi_ok := f.max >= -lim && f.max <= (if f.typ == .i32_ { 2147483647.0 } else { default_range })
		if (f.typ == .f32_ || f.typ == .i32_) && !(lo_ok && hi_ok) {
			return error('min/max outside the ${f.typ.name()} range: ${name}.${f.name}')
		}
		if f.min > f.max {
			return error('min is greater than max: ${name}.${f.name}')
		}
	}
	if !r.defined {
		r.static_n = u16(r.comps.len)
		r.defined = true
	}
	id := u16(r.comps.len)
	// Growth does not free the old buffer (V leaks without a GC): it is grown manually.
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

// Redefines the fields of a script component (id and name stay fixed); validation is the same as define, on error the
// registry does not change. Store migration is done with World.migrate_script_stores.
pub fn (mut r Registry) redefine(id u16, fields []FieldSchema) ! {
	if int(id) >= r.comps.len || !r.comps[id].script {
		return error('only a script component can be redefined: ${id}')
	}
	// Define is tried on an empty registry for validation (same rules, one source).
	mut probe := Registry{}
	probe.define(r.comps[id].name, fields)!
	probe.free()
	// Cloned first, then the old array is released: safe even if fields is the old array itself.
	cloned := fields.clone()
	unsafe { r.comps[id].fields.free() }
	r.comps[id] = ComponentSchema{
		id:     id
		name:   r.comps[id].name
		fields: cloned
		script: true
	}
}

// Releases the V heap arrays created by clone or define; a second call is harmless.
pub fn (mut r Registry) free() {
	for i in 0 .. r.comps.len {
		unsafe { r.comps[i].fields.free() }
	}
	unsafe { r.comps.free() }
	r.static_n = 0
	r.defined = false
}

// For rollback only: shrinks the registry back to n components when adding the store right after a define fails.
// If n drops to the static count, the define info is also reset.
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

// A fully independent copy including the fields: a define on the copy does not change the original.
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

// Name, type, order, range, unit, description and read-only; id and script are not compared.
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
