module physics

import math
import memory

const i32_min = i32(-2147483648)

fn entry_at(g &Grid, k u32) u32 {
	return unsafe { g.entries[k] }
}

// Allocates memory for the test and builds a Grid; the region is released by the caller.
fn open_grid(cap u32) (Grid, &u8) {
	need := Grid.bytes_needed(cap)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	g := Grid.new(mut a, cap) or { panic('Grid.new none') }
	return g, region
}

fn test_hash_cell_values() {
	assert hash_cell(0, 0) == 0
	assert hash_cell(1, 0) == 73856093 & (buckets - 1)
	assert hash_cell(0, 1) == 19349663 & (buckets - 1)
	// -1 is 0xFFFFFFFF in u32; the multiplication and xor are computed with u32 wraparound.
	m := u32(0xFFFFFFFF)
	expected := (m * u32(73856093) ^ m * u32(19349663)) & (buckets - 1)
	assert hash_cell(-1, -1) == expected
}

fn test_grid_bucket_contains_all_in_index_order() {
	n := u32(50)
	mut px := []f32{len: int(n)}
	mut py := []f32{len: int(n)}
	mut st := u32(12345)
	for i in 0 .. int(n) {
		st ^= st << 13
		st ^= st >> 17
		st ^= st << 5
		px[i] = f32(st % 4000) / 100.0 - 20.0
		st ^= st << 13
		st ^= st >> 17
		st ^= st << 5
		py[i] = f32(st % 4000) / 100.0 - 20.0
	}
	mut g, region := open_grid(64)
	defer { memory.release(region) }
	g.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, n, 1.0)

	mut seen := []u32{len: int(n)}
	for h in u32(0) .. buckets {
		start, end := g.bucket(h)
		mut prev := i64(-1)
		for k in start .. end {
			idx := entry_at(&g, k)
			assert idx < n
			assert i64(idx) > prev
			prev = i64(idx)
			seen[idx]++
			cx, cy := g.cell_of(idx)
			assert hash_cell(cx, cy) == h
		}
	}
	for i in 0 .. int(n) {
		assert seen[i] == 1
	}
}

fn test_grid_hash_collision_same_bucket() {
	// Find two different cells that fall in the same bucket: (0,0) and (c,0).
	base := hash_cell(0, 0)
	mut c := i32(0)
	for k in 1 .. 300000 {
		if hash_cell(i32(k), 0) == base {
			c = i32(k)
			break
		}
	}
	assert c != 0
	px := [f32(0.5), f32(c) + 0.5]!
	py := [f32(0.5), f32(0.5)]!
	mut g, region := open_grid(4)
	defer { memory.release(region) }
	g.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, 2, 1.0)
	start, end := g.bucket(base)
	assert end - start == 2
	assert entry_at(&g, start) == 0
	assert entry_at(&g, start + 1) == 1
	x0, _ := g.cell_of(0)
	x1, _ := g.cell_of(1)
	assert x0 == 0
	assert x1 == c
}

fn test_grid_huge_and_nan_positions() {
	nan := math.f32_from_bits(0x7fc00000)
	px := [f32(1e30), nan, f32(-1e30)]!
	py := [f32(0.0), f32(0.0), f32(0.0)]!
	mut g, region := open_grid(3)
	defer { memory.release(region) }
	g.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, 3, 1.0)
	x0, _ := g.cell_of(0)
	x1, _ := g.cell_of(1)
	x2, _ := g.cell_of(2)
	assert x0 == i32_min
	assert x1 == i32_min
	assert x2 == i32_min
	mut total := u32(0)
	for h in u32(0) .. buckets {
		s, e := g.bucket(h)
		total += e - s
	}
	assert total == 3
}

fn test_grid_build_modes_bit_equal() {
	n := u32(37)
	mut px := []f32{len: int(n)}
	mut py := []f32{len: int(n)}
	for i in 0 .. int(n) {
		px[i] = f32(i) * 0.37 - 5.0
		py[i] = f32(i) * -0.91 + 3.0
	}
	mut gs, rs := open_grid(n)
	defer { memory.release(rs) }
	mut gv, rv := open_grid(n)
	defer { memory.release(rv) }
	gs.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, n, 0.5)
	gv.build(.avx2, unsafe { &px[0] }, unsafe { &py[0] }, n, 0.5)
	for k in 0 .. n {
		assert entry_at(&gs, k) == entry_at(&gv, k)
	}
}

fn test_grid_bytes_needed_covers_allocations() {
	cap := u32(100)
	need := Grid.bytes_needed(cap)
	// Base not aligned; each allocation has at most 63 bytes of gap.
	region := memory.reserve(need + 64) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(unsafe { region + 1 }, need)
	_ := Grid.new(mut a, cap) or { panic('bytes_needed too small') }
}
