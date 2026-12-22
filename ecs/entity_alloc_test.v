module ecs

import memory

fn test_create_sequential() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 8) or { panic('new none') }
	for i in 0 .. 3 {
		e := ea.create() or { panic('create none, i=${i}') }
		assert e.index() == u32(i)
		assert e.generation() == 0
	}
	assert ea.alive_count() == 3
}

fn test_reuse_bumps_generation() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 8) or { panic('new none') }
	mut ids := []EntityID{}
	for _ in 0 .. 3 {
		ids << (ea.create() or { panic('create none') })
	}
	b := ids[1]
	assert ea.destroy(b)
	e := ea.create() or { panic('create none') }
	assert e.index() == 1
	assert e.generation() == 1
	assert !ea.is_alive(b)
	assert ea.is_alive(e)
}

fn test_untrusted_handles() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 8) or { panic('new none') }
	mut ids := []EntityID{}
	for _ in 0 .. 3 {
		ids << (ea.create() or { panic('create none') })
	}
	b := ids[1]
	assert ea.destroy(b)
	// Slot 1 is free, generation 1: since the alive bit is 0, this handle must not count as alive.
	assert !ea.is_alive(make_entity(1, 1))
	assert !ea.destroy(make_entity(1, 1))
	assert !ea.destroy(b)
	assert !ea.is_alive(make_entity(1, 2))
	assert !ea.is_alive(make_entity(5, 0))
	assert !ea.is_alive(null_entity)
	assert !ea.destroy(make_entity(7, 0))
	// A fake copy of a live handle with bits 48..63 added: not canonical, must be rejected.
	live := ids[0]
	forged := EntityID(u64(live) | (u64(1) << 60))
	assert !ea.is_alive(forged)
	assert !ea.destroy(forged)
	assert ea.is_alive(live)
	assert ea.alive_count() == 2
}

fn test_capacity_exhausted() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 2) or { panic('new none') }
	ea.create() or { panic('create none') }
	ea.create() or { panic('create none') }
	if _ := ea.create() {
		assert false
	}
}

fn test_new_rejects_null_index_capacity() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	if _ := EntityAllocator.new(mut arena, null_index) {
		assert false
	}
}

fn test_generation_retire() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 2) or { panic('new none') }
	mut e := ea.create() or { panic('create none') }
	for _ in 0 .. int(max_generation) {
		assert ea.destroy(e)
		e = ea.create() or { panic('create none') }
	}
	assert e.index() == 0
	assert e.generation() == max_generation
	assert ea.destroy(e)
	assert ea.retired_count() == 1
	// Retired slot: alive bit 0, generation max_generation; this handle must not be alive in any way.
	assert !ea.is_alive(make_entity(0, max_generation))
	assert !ea.destroy(make_entity(0, max_generation))
	f := ea.create() or { panic('create none after retire') }
	assert f.index() == 1
	assert f.generation() == 0
	if _ := ea.create() {
		assert false
	}
}

fn test_handle_at_and_high_water() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 65536)
	mut ea := EntityAllocator.new(mut arena, 8) or { panic('new none') }
	e0 := ea.create() or { panic('create none') }
	_ := ea.create() or { panic('create none') }
	_ := ea.create() or { panic('create none') }
	assert ea.high_water() == 3
	assert ea.destroy(make_entity(1, 0))
	assert (ea.handle_at(0) or { panic('handle_at(0) none') }) == e0
	// Dead slot and beyond high_water: none.
	assert ea.handle_at(1) == none
	assert ea.handle_at(7) == none
}

// Array allocation fits, the bitmap does not: the parent must be rolled back.
fn test_new_rolls_back_on_bitmap_failure() {
	base := memory.reserve(65536) or { panic('reserve failed') }
	defer { memory.release(base) }
	mut arena := memory.LinearArena.new(base, 180)
	// Offset 8: gens 64..80, next 128..160, bits 192..200 (> 180).
	arena.alloc_aligned(8, 1) or { panic('prealloc none') }
	before := arena.used()
	if _ := EntityAllocator.new(mut arena, 8) {
		assert false, 'bitmap does not fit, none must be returned'
	}
	assert arena.used() == before
}
