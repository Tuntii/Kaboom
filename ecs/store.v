module ecs

import memory

// Store for a single component type: sparse set + one SoA column per field.
// The key is the entity index; the liveness check is done in World.
// All arrays are taken 64-aligned from the parent arena.
pub struct ComponentStore {
mut:
	// shortcut: plain sparse array (capacity × 4 B), switch to a paged layout in M6 when script components grow
	sparse   &u32
	dense    &u32
	columns  [max_fields]&u8
	sizes    [max_fields]u8
	field_n  u16
	capacity u32
	count    u32
}

// Fields are laid out one by one from zero; on overflow or at the max_fields / null_index bound it returns none and
// the parent is rolled back.
pub fn ComponentStore.new(mut parent memory.LinearArena, fields []FieldType, capacity u32) ?ComponentStore {
	if fields.len > max_fields || capacity >= null_index {
		return none
	}
	m := parent.mark()
	// Sizes are computed in u64: V int is 32 bit, capacity * size can overflow.
	sparse_mem := parent.alloc_aligned(u64(capacity) * 4, 64) or {
		parent.rewind(m)
		return none
	}
	dense_mem := parent.alloc_aligned(u64(capacity) * 4, 64) or {
		parent.rewind(m)
		return none
	}
	mut s := ComponentStore{
		sparse:   unsafe { &u32(sparse_mem) }
		dense:    unsafe { &u32(dense_mem) }
		field_n:  u16(fields.len)
		capacity: capacity
	}
	for i, f in fields {
		col := parent.alloc_aligned(u64(capacity) * u64(f.size()), 64) or {
			parent.rewind(m)
			return none
		}
		s.columns[i] = unsafe { col }
		s.sizes[i] = u8(f.size())
	}
	for i in u32(0) .. capacity {
		unsafe {
			s.sparse[i] = null_index
		}
	}
	return s
}

// Opens a new row, zeroes all its fields and returns the row number. Returns none if the index
// already has a row or index >= capacity.
pub fn (mut s ComponentStore) insert(index u32) ?u32 {
	if index >= s.capacity || s.has(index) {
		return none
	}
	row := s.count
	unsafe {
		s.sparse[index] = row
		s.dense[row] = index
	}
	for f in 0 .. s.field_n {
		p := s.cell(f, row)
		for b in 0 .. int(s.sizes[f]) {
			unsafe {
				p[b] = 0
			}
		}
	}
	s.count++
	// The 8-byte field is the entity; its default must be null_entity, not 0 (index 0).
	for f in 0 .. s.field_n {
		if s.sizes[f] == 8 {
			s.set_raw(row, f, u64(null_entity))
		}
	}
	return row
}

// Swap-and-pop: all columns of the last row move to the deleted row, and the sparse entry of the moved entity is
// updated.
pub fn (mut s ComponentStore) remove(index u32) bool {
	if !s.has(index) {
		return false
	}
	row := unsafe { s.sparse[index] }
	last := s.count - 1
	if row != last {
		moved := unsafe { s.dense[last] }
		for f in 0 .. s.field_n {
			src := s.cell(f, last)
			dst := s.cell(f, row)
			for b in 0 .. int(s.sizes[f]) {
				unsafe {
					dst[b] = src[b]
				}
			}
		}
		unsafe {
			s.dense[row] = moved
			s.sparse[moved] = row
		}
	}
	unsafe {
		s.sparse[index] = null_index
	}
	s.count--
	return true
}

pub fn (s &ComponentStore) has(index u32) bool {
	if index >= s.capacity {
		return false
	}
	row := unsafe { s.sparse[index] }
	return row < s.count && unsafe { s.dense[row] } == index
}

pub fn (s &ComponentStore) row_of(index u32) ?u32 {
	if !s.has(index) {
		return none
	}
	return unsafe { s.sparse[index] }
}

pub fn (s &ComponentStore) len() u32 {
	return s.count
}

// Returns null_index if row >= len.
pub fn (s &ComponentStore) index_at(row u32) u32 {
	if row >= s.count {
		return null_index
	}
	return unsafe { s.dense[row] }
}

pub fn (s &ComponentStore) field_count() u16 {
	return s.field_n
}

// Returns 0 if the field is out of range.
pub fn (s &ComponentStore) field_size(field u16) u32 {
	if field >= s.field_n {
		return 0
	}
	return u32(s.sizes[field])
}

// Raw bits, read little-endian and zero-extended to u64. Returns 0 for an invalid field or row.
pub fn (s &ComponentStore) get_raw(row u32, field u16) u64 {
	if field >= s.field_n || row >= s.count {
		return 0
	}
	p := s.cell(field, row)
	mut v := u64(0)
	for b in 0 .. int(s.sizes[field]) {
		v |= u64(unsafe { p[b] }) << u64(8 * b)
	}
	return v
}

// Writes only the size bytes of the field (little-endian). Does nothing for an invalid field or row.
pub fn (mut s ComponentStore) set_raw(row u32, field u16, bits u64) {
	if field >= s.field_n || row >= s.count {
		return
	}
	p := s.cell(field, row)
	for b in 0 .. int(s.sizes[field]) {
		unsafe {
			p[b] = u8(bits >> u64(8 * b))
		}
	}
}

// Start address of the f32 column; 64-aligned. Returns nil if field >= field_count(); the caller must check this.
pub fn (s &ComponentStore) column_f32(field u16) &f32 {
	if field >= s.field_n {
		return unsafe { nil }
	}
	return unsafe { &f32(s.columns[field]) }
}

// Byte address of the field in the row. The caller guarantees row < capacity and field < field_n.
fn (s &ComponentStore) cell(field u16, row u32) &u8 {
	return unsafe { &u8(u64(s.columns[field]) + u64(row) * u64(s.sizes[field])) }
}
