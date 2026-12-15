module physics

import memory

// -d track_heap ile çalıştırıldığında build'in sıfır heap tahsisi yaptığını kanıtlar.
fn test_grid_build_no_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('atlandi: -d track_heap ile calistir')
		return
	}
	// Kanca gerçekten sayıyor mu?
	x := 'canli mi'.repeat(3)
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
	region := memory.reserve(need) or { panic('reserve basarisiz') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut g := Grid.new(mut a, n) or { panic('Grid.new none') }

	before := memory.heap_alloc_count()
	for _ in 0 .. 100 {
		g.build(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, n, 1.0)
	}
	assert memory.heap_alloc_count() == before
}
