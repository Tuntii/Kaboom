module ecs

import memory
import math

fn new_world() World {
	reg := core_registry() or { panic('registry basarisiz') }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	return World.new(mut a, &reg, 8) or { panic('World.new none') }
}

fn test_spawn_add_set_get() {
	mut w := new_world()
	e := w.spawn()?
	assert w.add_component(e, transform_id) == .ok
	assert w.add_component(e, transform_id) == .already_has
	assert w.set_field(e, transform_id, 0, u64(math.f32_bits(4.0))) == .ok
	assert math.f32_from_bits(u32(w.get_field(e, transform_id, 0)?)) == 4.0
	assert w.set_field(e, body_id, 0, 0) == .missing_component
	assert w.set_field(e, transform_id, 9, 0) == .unknown_field
	assert w.add_component(e, 7) == .unknown_component
}

fn test_despawn_clears_stores_and_stale_handle() {
	mut w := new_world()
	e := w.spawn()?
	w.add_component(e, transform_id)
	w.add_component(e, body_id)
	assert w.despawn(e)
	assert w.store(transform_id).len() == 0 && w.store(body_id).len() == 0
	assert w.set_field(e, transform_id, 0, 0) == .dead_entity
	assert w.add_component(EntityID(u64(e) | (u64(1) << 50)), transform_id) == .dead_entity
	assert !w.despawn(e)
}

fn test_capacity_full() {
	mut w := new_world()
	for _ in 0 .. 8 {
		w.spawn()?
	}
	assert w.spawn() == none
}

fn test_remove_component_status() {
	mut w := new_world()
	e := w.spawn()?
	assert w.remove_component(e, transform_id) == .missing_component
	assert w.add_component(e, transform_id) == .ok
	assert w.remove_component(e, transform_id) == .ok
	assert !w.has(e, transform_id)
	assert w.remove_component(e, 7) == .unknown_component
	w.despawn(e)
	assert w.remove_component(e, transform_id) == .dead_entity
}

// Yeniden kullanılan slot eski bileşenini ve eski alan değerini görmemeli.
fn test_reused_slot_starts_clean() {
	mut w := new_world()
	e := w.spawn()?
	w.add_component(e, transform_id)
	w.set_field(e, transform_id, 0, u64(math.f32_bits(9.0)))
	w.despawn(e)
	e2 := w.spawn()?
	assert e2.index() == e.index() && e2 != e
	assert !w.has(e, transform_id)
	assert w.get_field(e, transform_id, 0) == none
	assert w.add_component(e2, transform_id) == .ok
	assert w.get_field(e2, transform_id, 0)? == 0
}

fn test_alive_count_and_entities() {
	mut w := new_world()
	e1 := w.spawn()?
	_ := w.spawn()?
	assert w.alive_count() == 2
	w.despawn(e1)
	assert w.alive_count() == 1
	assert w.is_alive(e1) == false
	assert w.entities().alive_count() == 1
	assert w.store_count() == 6
}

// Çalışma zamanı bileşeni için store eklenir; id ve store_count bileşen sayısıyla eşleşir.
fn test_world_add_store() {
	mut reg := core_registry() or { panic('registry basarisiz') }
	reg.define('Health', [default_field('hp', .f32_), default_field('owner', .entity)]) or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	mut w := World.new(mut a, &reg, 8) or { panic('World.new none') }
	assert w.store_count() == 6
	id := w.add_store(mut a, [FieldType.f32_, .entity])!
	assert id == 6 && w.store_count() == reg.count()
	e := w.spawn()?
	assert w.add_component(e, id) == .ok
	assert w.set_field(e, id, 0, u64(0x3f800000)) == .ok
	assert w.get_field(e, id, 0)? == 0x3f800000
	assert w.get_field(e, id, 1)? == u64(null_entity)
}

// Kurulum başarısız olursa parent arena başlangıç imlecine dönmeli.
fn test_new_rewinds_parent_on_failure() {
	reg := core_registry() or { panic('registry basarisiz') }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	// 200 B: EntityAllocator (~136 B) sığar, ilk store sığmaz; hata store aşamasında çıkar.
	mut a := memory.LinearArena.new(region, 200)
	assert World.new(mut a, &reg, 8) == none
	assert a.used() == 0
}

fn migrate_setup() (World, Registry, u16, EntityID, EntityID, EntityID, &u8) {
	mut reg := core_registry() or { panic('registry basarisiz') }
	id := reg.define('Health', [default_field('hp', .f32_), default_field('armor', .i32_)]) or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	mut w := World.new(mut a, &reg, 8) or { panic('World.new none') }
	w.add_store(mut a, [FieldType.f32_, .i32_]) or { panic(err) }
	e0 := w.spawn() or { panic('spawn none') }
	e1 := w.spawn() or { panic('spawn none') }
	e2 := w.spawn() or { panic('spawn none') }
	// e1 bileşensiz kalır; e2 e0'dan önce eklenir (dense sırası ≠ entity sırası).
	assert w.add_component(e2, id) == .ok
	assert w.add_component(e0, id) == .ok
	assert w.set_field(e2, id, 0, u64(math.f32_bits(f32(2.5)))) == .ok
	assert w.set_field(e0, id, 0, u64(math.f32_bits(f32(0.5)))) == .ok
	assert w.set_field(e0, id, 1, u64(7)) == .ok
	assert w.add_component(e0, transform_id) == .ok
	assert w.set_field(e0, transform_id, 0, u64(math.f32_bits(f32(9.0)))) == .ok
	return w, reg, id, e0, e1, e2, region
}

fn test_migrate_keeps_matching_fields() {
	mut w, reg, id, e0, e1, e2, region := migrate_setup()
	defer { memory.release(region) }
	mut nreg := reg.clone()
	nreg.redefine(id, [default_field('hp', .f32_), default_field('shield', .f32_), default_field('armor', .f32_)])!
	r2 := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	defer { memory.release(r2) }
	mut a2 := memory.LinearArena.new(r2, 1 << 20)
	old_rows := [w.store(id).index_at(0), w.store(id).index_at(1)]
	w.migrate_script_stores(&reg, &nreg, mut a2)!
	s := w.store(id)
	assert s.field_count() == 3 && s.len() == 2
	assert s.index_at(0) == old_rows[0] && s.index_at(1) == old_rows[1]
	assert w.has(e0, id) && w.has(e2, id) && !w.has(e1, id)
	assert w.get_field(e0, id, 0)? == u64(math.f32_bits(f32(0.5)))
	assert w.get_field(e2, id, 0)? == u64(math.f32_bits(f32(2.5)))
	assert w.get_field(e0, id, 1)? == 0 // yeni alan
	assert w.get_field(e0, id, 2)? == 0 // tipi değişen alan
	assert w.get_field(e0, transform_id, 0)? == u64(math.f32_bits(f32(9.0)))
}

fn test_migrate_entity_default() {
	mut w, reg, id, e0, _, _, region := migrate_setup()
	defer { memory.release(region) }
	mut nreg := reg.clone()
	nreg.redefine(id, [default_field('hp', .f32_), default_field('owner', .entity)])!
	r2 := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	defer { memory.release(r2) }
	mut a2 := memory.LinearArena.new(r2, 1 << 20)
	w.migrate_script_stores(&reg, &nreg, mut a2)!
	assert w.get_field(e0, id, 1)? == u64(null_entity)
	assert w.get_field(e0, id, 0)? == u64(math.f32_bits(f32(0.5)))
}

// Korunan entity alanı 8 baytıyla kopyalanır; yanına eklenen yeni alan varsayılanında kalır.
fn test_migrate_keeps_entity_reference() {
	mut reg := core_registry() or { panic('registry basarisiz') }
	id := reg.define('Link', [default_field('owner', .entity), default_field('hp', .f32_)]) or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, 1 << 20)
	mut w := World.new(mut a, &reg, 8) or { panic('World.new none') }
	w.add_store(mut a, [FieldType.entity, .f32_]) or { panic(err) }
	e := w.spawn() or { panic('spawn none') }
	target := w.spawn() or { panic('spawn none') }
	assert w.add_component(e, id) == .ok
	assert w.set_field(e, id, 0, u64(target)) == .ok
	mut nreg := reg.clone()
	nreg.redefine(id, [default_field('tag', .i32_), default_field('owner', .entity), default_field('hp', .f32_), default_field('target', .entity)])!
	r2 := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	defer { memory.release(r2) }
	mut a2 := memory.LinearArena.new(r2, 1 << 20)
	w.migrate_script_stores(&reg, &nreg, mut a2)!
	assert w.get_field(e, id, 1)? == u64(target)
	assert w.get_field(e, id, 3)? == u64(null_entity)
	assert w.get_field(e, id, 0)? == 0
}

fn test_clone_copies_all_components() {
	mut reg := core_registry() or { panic('registry basarisiz') }
	reg.define('Chase', [default_field('speed', .f32_), default_field('target', .entity)]) or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	mut w := World.new(mut a, &reg, 8) or { panic('World.new none') }
	cid := w.add_store(mut a, [FieldType.f32_, .entity])!
	other := w.spawn()?
	src := w.spawn()?
	for c in [transform_id, sprite_id, cid] {
		assert w.add_component(src, c) == .ok
	}
	for f in u16(0) .. w.store(transform_id).field_count() {
		assert w.set_field(src, transform_id, f, u64(0x3f800000) + u64(f)) == .ok
	}
	for f in u16(0) .. w.store(sprite_id).field_count() {
		assert w.set_field(src, sprite_id, f, u64(0x40000000) + u64(f)) == .ok
	}
	assert w.set_field(src, cid, 0, u64(0x41200000)) == .ok
	assert w.set_field(src, cid, 1, u64(other)) == .ok
	n := w.entities().alive_count()
	dup := w.clone_entity(src)?
	assert dup != src && w.is_alive(dup) && w.entities().alive_count() == n + 1
	for c in u16(0) .. w.store_count() {
		assert w.has(src, c) == w.has(dup, c)
		if !w.has(src, c) {
			continue
		}
		for f in u16(0) .. w.store(c).field_count() {
			assert w.get_field(dup, c, f)? == w.get_field(src, c, f)?
		}
	}
	// entity alanı olduğu gibi kopyalanır.
	assert w.get_field(dup, cid, 1)? == u64(other)
}

fn test_clone_dead_or_full_changes_nothing() {
	mut w := new_world()
	e := w.spawn()?
	w.add_component(e, transform_id)
	dead := w.spawn()?
	assert w.despawn(dead)
	before := w.snapshot()
	assert w.clone_entity(dead) == none
	assert w.snapshot() == before
	// Kapasite dolu (8).
	for _ in 0 .. 7 {
		w.spawn()?
	}
	assert w.spawn() == none
	full := w.snapshot()
	n := w.entities().alive_count()
	assert w.clone_entity(e) == none
	assert w.entities().alive_count() == n
	assert w.snapshot() == full
}
