module memory

// Bump allocator. All allocators are built on top of it.
@[aligned: 64]
pub struct LinearArena {
mut:
	base     &u8
	capacity u64
	offset   u64
	failed   u64
}

pub fn LinearArena.new(base &u8, cap u64) LinearArena {
	return LinearArena{
		base:     unsafe { base }
		capacity: cap
	}
}

// Aligned allocation. Returns none on overflow or an invalid alignment, and offset does not change.
// Checked before the addition: under the invariant offset <= capacity, capacity - offset is never negative, so the u64
// wraparound of align_forward is not relied on.
pub fn (mut a LinearArena) alloc_aligned(size u64, alignment u64) ?&u8 {
	// assert is removed in -prod; the alignment check must run in every build.
	if !is_pow2(alignment) {
		a.failed++
		return none
	}
	curr := u64(a.base) + a.offset
	padding := pad_for(curr, alignment)
	if padding > a.capacity - a.offset || size > a.capacity - a.offset - padding {
		a.failed++
		return none
	}
	a.offset += padding + size
	return unsafe { &u8(curr + padding) }
}

pub fn (mut a LinearArena) reset() {
	a.offset = 0
}

pub fn (a &LinearArena) used() u64 {
	return a.offset
}

// Rewind point: the current cursor.
pub fn (a &LinearArena) mark() u64 {
	return a.offset
}

// Moves the cursor back to m. If m is ahead of the current cursor it is ignored (no forward rewind).
pub fn (mut a LinearArena) rewind(m u64) {
	if m <= a.offset {
		a.offset = m
	}
}

// Number of allocations rejected (overflow or invalid alignment).
pub fn (a &LinearArena) failed_allocs() u64 {
	return a.failed
}
