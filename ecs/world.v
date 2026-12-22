module ecs

import memory

// The result of a world mutation and query. The protocol reports these values to the agent as they are; order and
// values are fixed.
pub enum Status as u8 {
	ok
	dead_entity
	unknown_component
	unknown_field
	already_has
	missing_component
	capacity_full
	invalid_command
}

// The entity allocator and one store for each component. Stores are opened at setup; they do not grow on the tick path.
pub struct World {
mut:
	alloc  EntityAllocator
	stores []ComponentStore
}

// Opens a store for each registered component; the store id equals the component id. On error the parent is rolled
// back.
pub fn World.new(mut parent memory.LinearArena, reg &Registry, capacity u32) ?World {
	m := parent.mark()
	alloc := EntityAllocator.new(mut parent, capacity) or {
		parent.rewind(m)
		return none
	}
	mut stores := []ComponentStore{cap: int(reg.static_count())}
	for id in u16(0) .. reg.static_count() {
		schema := reg.component(id) or {
			parent.rewind(m)
			return none
		}
		store := new_component_store(mut parent, schema.fields, capacity) or {
			parent.rewind(m)
			return none
		}
		stores << store
	}
	return World{
		alloc:  alloc
		stores: stores
	}
}

// The type array lives only during setup: ComponentStore copies the types.
fn new_component_store(mut parent memory.LinearArena, fields []FieldSchema, capacity u32) ?ComponentStore {
	mut types := []FieldType{cap: fields.len}
	defer {
		unsafe { types.free() }
	}
	for f in fields {
		types << f.typ
	}
	return ComponentStore.new(mut parent, types, capacity)
}

// Adds a store for a runtime-defined component; returns the id. If it does not fit, returns an error and the array is
// unchanged.
pub fn (mut w World) add_store(mut arena memory.LinearArena, fields []FieldType) !u16 {
	if w.stores.len >= max_components {
		return error('store limit exceeded: ${max_components}')
	}
	store := ComponentStore.new(mut arena, fields, w.capacity()) or {
		return error('component store does not fit in the arena')
	}
	// Growth does not free the old buffer (V leaks without a GC): grown manually, the old buffer is released.
	if w.stores.len == w.stores.cap {
		mut bigger := []ComponentStore{cap: w.stores.cap * 2 + 4}
		bigger << w.stores
		unsafe { w.stores.free() }
		w.stores = bigger
	}
	w.stores << store
	return u16(w.stores.len - 1)
}

// Rebuilds each script store (static_count()..<count()) in the arena with the new layout. A field is copied if the old
// layout has the same name and type; otherwise the insert default (0, null_entity for entity) stays. The dense order
// and sparse mapping stay the same (rows are added in dense order). Static stores are not touched. new_reg can carry
// more components than old_reg: the extras are added as empty stores in the same arena (the budget covers all). On
// error w is unchanged.
pub fn (mut w World) migrate_script_stores(old_reg &Registry, new_reg &Registry, mut arena memory.LinearArena) ! {
	oldn := w.stores.len
	total := int(new_reg.count())
	if int(old_reg.count()) != oldn || total < oldn || total > max_components || old_reg.static_count() != new_reg.static_count() {
		return error('migration: registries do not match the stores')
	}
	first := int(new_reg.static_count())
	mut built := []ComponentStore{cap: total - first}
	defer {
		unsafe { built.free() }
	}
	for id in first .. total {
		nc := new_reg.component(u16(id)) or { return error('migration: new component missing') }
		mut types := []FieldType{cap: nc.fields.len}
		for f in nc.fields {
			types << f.typ
		}
		made := ComponentStore.new(mut arena, types, w.capacity())
		unsafe { types.free() }
		mut ns := made or { return error('component store does not fit in the arena') }
		if id < oldn {
			oc := old_reg.component(u16(id)) or { return error('migration: old component missing') }
			// New field -> old field (-1: no match).
			mut fmap := [max_fields]int{}
			for fi, nf in nc.fields {
				fmap[fi] = -1
				for oi, ofd in oc.fields {
					if ofd.name == nf.name && ofd.typ == nf.typ {
						fmap[fi] = oi
						break
					}
				}
			}
			old := &w.stores[id]
			for row in u32(0) .. old.len() {
				nrow := ns.insert(old.index_at(row)) or { return error('migration: could not add row') }
				for fi in 0 .. nc.fields.len {
					if fmap[fi] >= 0 {
						ns.set_raw(nrow, u16(fi), old.get_raw(row, u16(fmap[fi])))
					}
				}
			}
		}
		built << ns
	}
	// Growth does not free the old buffer (V leaks without a GC): it is grown manually.
	if total > w.stores.cap {
		mut bigger := []ComponentStore{cap: total}
		bigger << w.stores
		unsafe { w.stores.free() }
		w.stores = bigger
	}
	for i, ns in built {
		if first + i < oldn {
			w.stores[first + i] = ns
		} else {
			w.stores << ns
		}
	}
}

// To check whether the migration fits in the arena: sets up every script store of new_reg in the arena (without
// copying rows). The caller rolls the arena back. The size depends only on capacity and field types, not on rows.
pub fn (w &World) script_stores_fit(new_reg &Registry, mut arena memory.LinearArena) bool {
	for id in int(new_reg.static_count()) .. int(new_reg.count()) {
		nc := new_reg.component(u16(id)) or { return false }
		mut types := []FieldType{cap: nc.fields.len}
		for f in nc.fields {
			types << f.typ
		}
		made := ComponentStore.new(mut arena, types, w.capacity())
		unsafe { types.free() }
		if made == none {
			return false
		}
	}
	return true
}

// Releases World's component array on the V heap (arena memory goes with the region).
pub fn (mut w World) free() {
	unsafe { w.stores.free() }
}

pub fn (mut w World) spawn() ?EntityID {
	return w.alloc.create()
}

// Copies all components and field bits of src (including prev_* and entity fields, as they are) to a new entity.
// If src is dead or the capacity is full it returns none and nothing changes. Does not allocate.
pub fn (mut w World) clone_entity(src EntityID) ?EntityID {
	if !w.alloc.is_alive(src) {
		return none
	}
	dup := w.alloc.create()?
	for i in 0 .. w.stores.len {
		srow := w.stores[i].row_of(src.index()) or { continue }
		// Capacity is the same in both stores and dup is new (in no store): insert cannot fail.
		drow := w.stores[i].insert(dup.index()) or { continue }
		for f in u16(0) .. w.stores[i].field_count() {
			w.stores[i].set_raw(drow, f, w.stores[i].get_raw(srow, f))
		}
	}
	return dup
}

// Deletes from the allocator first, then removes from each store. Returns false if not alive.
pub fn (mut w World) despawn(e EntityID) bool {
	if !w.alloc.destroy(e) {
		return false
	}
	for i in 0 .. w.stores.len {
		w.stores[i].remove(e.index())
	}
	return true
}

pub fn (mut w World) add_component(e EntityID, comp u16) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	if w.stores[comp].has(e.index()) {
		return .already_has
	}
	_ = w.stores[comp].insert(e.index()) or { return .capacity_full }
	return .ok
}

pub fn (mut w World) remove_component(e EntityID, comp u16) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	if !w.stores[comp].remove(e.index()) {
		return .missing_component
	}
	return .ok
}

pub fn (mut w World) set_field(e EntityID, comp u16, field u16, bits u64) Status {
	if !w.is_alive(e) {
		return .dead_entity
	}
	if comp >= w.store_count() {
		return .unknown_component
	}
	row := w.stores[comp].row_of(e.index()) or { return .missing_component }
	// set_raw does not validate the field; the bound is checked here.
	if field >= w.stores[comp].field_count() {
		return .unknown_field
	}
	w.stores[comp].set_raw(row, field, bits)
	return .ok
}

pub fn (w &World) is_alive(e EntityID) bool {
	return w.alloc.is_alive(e)
}

// A stale handle cannot reach the component of an entity reusing the same index; is_alive prevents this.
pub fn (w &World) has(e EntityID, comp u16) bool {
	return w.is_alive(e) && comp < w.store_count() && w.stores[comp].has(e.index())
}

pub fn (w &World) get_field(e EntityID, comp u16, field u16) ?u64 {
	if !w.is_alive(e) || comp >= w.store_count() {
		return none
	}
	s := w.store(comp)
	if field >= s.field_count() {
		return none
	}
	row := s.row_of(e.index()) or { return none }
	return s.get_raw(row, field)
}

pub fn (w &World) store_count() u16 {
	return u16(w.stores.len)
}

// The caller guarantees comp < store_count(); outside that bound it would read past the array.
pub fn (w &World) store(comp u16) &ComponentStore {
	return &w.stores[comp]
}

pub fn (w &World) entities() &EntityAllocator {
	return &w.alloc
}

// Entity capacity (the capacity in the scene.save header).
pub fn (w &World) capacity() u32 {
	return w.alloc.capacity
}

pub fn (w &World) alive_count() u32 {
	return w.alloc.alive_count()
}
