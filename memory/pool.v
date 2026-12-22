module memory

import math.bits

// Fixed-size slot pool. In the bitmap 1 = free. In the last word, bits beyond slot_count are 0.
pub struct PoolAllocator {
mut:
	slots      &u8
	stride     u64
	slot_count u32
	free_bits  &u64
	word_count u32
	live       u32
	// Words below this are completely full; acquire starts from there.
	first_free u32
}

// The slot block and bitmap are taken 64-aligned from parent. On overflow or an invalid size returns none; parent is
// rolled back.
pub fn PoolAllocator.new(mut parent LinearArena, slot_size u64, slot_count u32) ?PoolAllocator {
	max := u64(-1)
	// An upper bound so align_forward(slot_size, 16) does not wrap; slot_size 0 is invalid.
	if slot_count == 0 || slot_size == 0 || slot_size > max - 15 {
		return none
	}
	stride := align_forward(slot_size, 16)
	if stride > max / u64(slot_count) {
		return none
	}
	// Computed in u64: a u32 sum would wrap for slot_count > 0xFFFFFFC0.
	word_count := u32((u64(slot_count) + 63) / 64)
	m := parent.mark()
	slots := parent.alloc_aligned(stride * u64(slot_count), 64) or {
		parent.rewind(m)
		return none
	}
	bitmap := parent.alloc_aligned(u64(word_count) * 8, 64) or {
		parent.rewind(m)
		return none
	}
	free_bits := unsafe { &u64(bitmap) }
	for w in 0 .. int(word_count) {
		unsafe {
			free_bits[w] = max
		}
	}
	// Zero the bits beyond slot_count in the last word so they are never handed out.
	rem := slot_count % 64
	if rem != 0 {
		unsafe {
			free_bits[int(word_count) - 1] = (u64(1) << rem) - 1
		}
	}
	return PoolAllocator{
		slots:      unsafe { slots }
		stride:     stride
		slot_count: slot_count
		free_bits:  free_bits
		word_count: word_count
	}
}

// Returns the lowest free slot. If full, none.
pub fn (mut p PoolAllocator) acquire() ?u32 {
	for w in int(p.first_free) .. int(p.word_count) {
		word := unsafe { p.free_bits[w] }
		if word == 0 {
			continue
		}
		bit := u32(bits.trailing_zeros_64(word))
		unsafe {
			p.free_bits[w] = word & ~(u64(1) << bit)
		}
		p.first_free = u32(w)
		p.live++
		return u32(w) * 64 + bit
	}
	p.first_free = p.word_count
	return none
}

// Gives the slot back. Returns false if it is out of range or already free.
pub fn (mut p PoolAllocator) release(idx u32) bool {
	if idx >= p.slot_count {
		return false
	}
	w := int(idx / 64)
	bit := u64(1) << u64(idx % 64)
	word := unsafe { p.free_bits[w] }
	if word & bit != 0 {
		return false
	}
	unsafe {
		p.free_bits[w] = word | bit
	}
	if u32(w) < p.first_free {
		p.first_free = u32(w)
	}
	p.live--
	return true
}

pub fn (p &PoolAllocator) slot_ptr(idx u32) &u8 {
	assert idx < p.slot_count
	return unsafe { &u8(u64(p.slots) + u64(idx) * p.stride) }
}

pub fn (p &PoolAllocator) live_count() u32 {
	return p.live
}
