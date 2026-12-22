module ecs

fn test_core_registry_layout() {
	r := core_registry()!
	assert r.count() == 6
	t := r.component(transform_id)?
	assert t.name == 'Transform'
	assert t.fields.map(it.name) == ['x', 'y', 'prev_x', 'prev_y']
	assert t.fields[0].typ == .f32_ && t.fields[0].unit == 'm'
	assert t.fields[2].readonly && !t.fields[0].readonly
	b := r.component(body_id)?
	assert b.fields.map(it.name) == ['vx', 'vy']
	assert b.fields[0].unit == 'm/s'
	assert r.find('Body')? == body_id
	assert r.find('Nope') == none
	assert t.field_index('prev_y')? == 3
	sp := r.component(sprite_id)?
	assert sp.name == 'Sprite'
	assert sp.fields.map(it.name) == ['size', 'r', 'g', 'b', 'h', 'shape']
	assert sp.fields[0].min == 0 && sp.fields[0].max == 1000 && sp.fields[0].unit == 'm'
	assert sp.fields[1].max == 1
}

struct Ranged {
pub mut:
	v f32 @[desc: 'range'; max: '5'; min: '-5']
}

fn test_attr_parsing() {
	mut r := Registry{}
	id := r.register[Ranged]()!
	f := r.component(id)?.fields[0]
	assert f.min == -5.0 && f.max == 5.0 && f.desc == 'range'
}

fn test_attr_defaults_are_f32_range() {
	mut r := Registry{}
	id := r.register[Transform]()!
	f := r.component(id)?.fields[0]
	assert f.min == -3.4028234663852886e38 && f.max == 3.4028234663852886e38
}

struct BadType {
pub mut:
	s string
}

fn test_register_rejects() {
	mut r := core_registry()!
	if _ := r.register[Transform]() {
		assert false
	}
	if _ := r.register[BadType]() {
		assert false
	}
}

struct WithEntity {
pub mut:
	target EntityID
}

fn test_entity_alias_maps_to_entity() {
	mut r := Registry{}
	id := r.register[WithEntity]()!
	f := r.component(id)?.fields[0]
	assert f.typ == .entity && f.typ.size() == 8
}

fn test_define_appends_script_component() {
	mut r := core_registry()!
	id := r.define('Health', [default_field('hp', .f32_), default_field('armor', .i32_)])!
	assert id == 6
	assert r.component(6)?.script
	assert !r.component(0)?.script
	assert r.static_count() == 6 && r.count() == 7
}

fn test_define_rejects() {
	mut r := core_registry()!
	one := [default_field('x', .f32_)]
	bad_names := ['', '1x', 'a-b']
	for n in bad_names {
		if _ := r.define(n, one) {
			assert false
		}
	}
	r.define('Dup', one)!
	if _ := r.define('Dup', one) {
		assert false
	}
	if _ := r.define('Empty', []FieldSchema{}) {
		assert false
	}
	mut many := []FieldSchema{}
	for i in 0 .. 17 {
		many << default_field('f${i}', .f32_)
	}
	if _ := r.define('Many', many) {
		assert false
	}
	if _ := r.define('Twin', [default_field('a', .f32_), default_field('a', .i32_)]) {
		assert false
	}
	mut ranged_bool := default_field('b', .bool_)
	ranged_bool.ranged = true
	if _ := r.define('RangedBool', [ranged_bool]) {
		assert false
	}
	mut inverted := default_field('x', .f32_)
	inverted.min = 2
	inverted.max = 1
	if _ := r.define('Inverted', [inverted]) {
		assert false
	}
	// Boundary outside the type range or infinite.
	for typ in [FieldType.f32_, FieldType.i32_] {
		// 1e10 is valid for f32; only values exceeding the f32 range are rejected.
		for bound in [1e39, -1e39, 1e400, -1e400, 1e10, -1e10] {
			if typ == .f32_ && (bound == 1e10 || bound == -1e10) {
				continue
			}
			mut hi := default_field('h', typ)
			hi.max = bound
			hi.ranged = true
			if _ := r.define('BadMax', [hi]) {
				assert false
			}
			mut lo := default_field('l', typ)
			lo.min = bound
			lo.ranged = true
			if _ := r.define('BadMin', [lo]) {
				assert false
			}
		}
	}
	mut edge := default_field('e', .i32_)
	edge.ranged = true
	r.define('I32Edge', [edge])!
	assert r.count() == 8
	for i in 0 .. 56 {
		r.define('C${i}', one)!
	}
	assert r.count() == 64
	if _ := r.define('Over', one) {
		assert false
	}
	assert r.count() == 64
}

fn test_register_after_define_fails() {
	mut r := core_registry()!
	r.define('Health', [default_field('hp', .f32_)])!
	if _ := r.register[Ranged]() {
		assert false
	}
	assert r.count() == 7
}

fn test_default_ranges() {
	f := default_field('x', .f32_)
	assert f.min == -3.4028234663852886e38 && f.max == 3.4028234663852886e38 && !f.ranged
	i := default_field('x', .i32_)
	assert i.min == -2147483648 && i.max == 2147483647 && !i.ranged
	for t in [FieldType.bool_, .entity, .symbol] {
		d := default_field('x', t)
		assert d.min == 0 && d.max == 0 && !d.ranged
	}
}

struct WithSymbol {
pub mut:
	kind Symbol
}

fn test_symbol_registers() {
	mut r := Registry{}
	id := r.register[WithSymbol]()!
	assert r.component(id)?.fields[0].typ == .symbol
}

fn test_clone_is_independent() {
	mut r := core_registry()!
	mut c := r.clone()
	c.define('Health', [default_field('hp', .f32_)])!
	assert r.count() == 6 && r.static_count() == 6
	assert c.count() == 7 && c.static_count() == 6
	r.define('Other', [default_field('hp', .f32_)])!
	assert r.count() == 7 && r.component(6)?.name == 'Other'
}

fn test_same_layout() {
	a := ComponentSchema{
		id:     1
		name:   'Health'
		fields: [default_field('hp', .f32_)]
	}
	assert same_layout(a, ComponentSchema{ id: 9, name: 'Health', fields: [default_field('hp', .f32_)], script: true })
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Other', fields: [default_field('hp', .f32_)] })
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [default_field('hpx', .f32_)] })
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [default_field('hp', .i32_)] })
	mut u := default_field('hp', .f32_)
	u.unit = 'kg'
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [u] })
	mut d := default_field('hp', .f32_)
	d.desc = 'x'
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [d] })
	mut ro := default_field('hp', .f32_)
	ro.readonly = true
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [ro] })
	mut rg := default_field('hp', .f32_)
	rg.min = 0
	assert !same_layout(a, ComponentSchema{ id: 1, name: 'Health', fields: [rg] })
	assert same_layout(a, a)
}

fn test_field_type_sizes() {
	assert FieldType.f32_.size() == 4
	assert FieldType.i32_.size() == 4
	assert FieldType.bool_.size() == 4
	assert FieldType.entity.size() == 8
	assert FieldType.symbol.size() == 4
	assert FieldType.entity.name() == 'entity'
}

struct BadAttrKey {
pub mut:
	speed f32 @[unt: 'm']
}

// An unknown attribute key is not silently dropped: the error must name the key and the field.
fn test_unknown_attr_key_fails_fast() {
	mut r := Registry{}
	r.register[BadAttrKey]() or {
		assert err.msg().contains('unt')
		assert err.msg().contains('speed')
		return
	}
	assert false
}

fn test_redefine_replaces_fields() {
	mut r := core_registry()!
	id := r.define('Health', [default_field('hp', .f32_), default_field('armor', .i32_)])!
	r.redefine(id, [default_field('hp', .f32_), default_field('shield', .f32_)])!
	c := r.component(id)?
	assert c.id == id && c.name == 'Health' && c.script
	assert c.fields.len == 2 && c.fields[1].name == 'shield'
	// Static component cannot be changed.
	if _ := r.redefine(transform_id, [default_field('x', .f32_)]) {
		assert false
	}
	// An invalid field name does not change the schema.
	if _ := r.redefine(id, [default_field('1bad', .f32_)]) {
		assert false
	}
	c2 := r.component(id)?
	assert c2.fields.len == 2 && c2.fields[1].name == 'shield'
	// Unknown id.
	if _ := r.redefine(60, [default_field('x', .f32_)]) {
		assert false
	}
}
