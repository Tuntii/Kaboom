module image

import os
import memory

// PNG writes must not leak allocations: after the warm-up call, 10 writes raise the live allocation count by at most 2.
fn test_write_png_does_not_leak() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap not set; PNG leak test did not run')
		return
	}
	tmp := os.join_path(os.temp_dir(), 'vcore_png_leak_${os.getpid()}.png')
	px := []u8{len: 64 * 64 * 4, init: u8(index % 251)}
	write_png(tmp, 64, 64, px, true) or { panic(err) }
	before := memory.heap_live_count()
	for _ in 0 .. 10 {
		write_png(tmp, 64, 64, px, true) or { panic(err) }
	}
	growth := memory.heap_live_count() - before
	os.rm(tmp) or {}
	assert growth <= 2, 'PNG live allocation growth: ${growth}'
}
