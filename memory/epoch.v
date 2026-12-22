module memory

// Double-buffered frame arena. Each frame writes one half; the previous frame's
// half is only read. advance() resets the new write half.
pub struct EpochArena {
mut:
	arenas [2]LinearArena
	frame  u64
}

// Both halves are taken 64-aligned from parent. If parent does not have enough space, returns none and
// parent is rolled back.
pub fn EpochArena.new(mut parent LinearArena, half_capacity u64) ?EpochArena {
	m := parent.mark()
	a := parent.alloc_aligned(half_capacity, 64) or {
		parent.rewind(m)
		return none
	}
	b := parent.alloc_aligned(half_capacity, 64) or {
		parent.rewind(m)
		return none
	}
	return EpochArena{
		arenas: [LinearArena.new(a, half_capacity), LinearArena.new(b, half_capacity)]!
	}
}

pub fn (mut e EpochArena) alloc(size u64, alignment u64) ?&u8 {
	return e.arenas[e.frame & 1].alloc_aligned(size, alignment)
}

// Read half is arenas[(frame - 1) & 1]. (frame + 1) & 1 is used so that frame - 1 does not overflow.
pub fn (e &EpochArena) read_base() &u8 {
	return e.arenas[(e.frame + 1) & 1].base
}

pub fn (e &EpochArena) read_used() u64 {
	if e.frame == 0 {
		return 0
	}
	return e.arenas[(e.frame + 1) & 1].used()
}

pub fn (mut e EpochArena) advance() {
	e.frame++
	e.arenas[e.frame & 1].reset()
}
