module physics

import memory

// Proves that Grid.build makes zero heap allocations when run with -d track_heap.
fn test_grid_build_no_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	// Does the hook really count?
	x := 'is it alive'.repeat(3)
	before0 := memory.heap_alloc_count()
	_ = x + '!'
	assert memory.heap_alloc_count() > before0

	n := u32(1000)
	mut px := []f32{len: int(n)}
	mut py := []f32{len: int(n)}
	for i in 0 .. int(n) {
		px[i] = f32(i) * 0.25 - 100.0
		py[i] = f32(i % 97) * 0.5
	}
	need := Grid.bytes_needed(n)
	region := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut g := Grid.new(mut a, n) or { panic('Grid.new none') }

	before := memory.heap_alloc_count()
	for _ in 0 .. 100 {
		g.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, n, 1.0)
	}
	assert memory.heap_alloc_count() == before
}
