module main

import os
import time
import memory
import ecs
import bench.benchkit

// All memory benchmarks draw from this 256 MiB region. Setup is done by the parent; measurement is done in its own sub-region.
const region_size = u64(256) * 1024 * 1024
const arena_bench_size = u64(128) * 1024 * 1024
// Number of operations in one sample.
const ops = u32(100000)
const warmup = 10
const iterations = 200

fn main() {
	label := if os.args.len > 1 { os.args[1] } else { 'local' }
	region := memory.reserve(region_size) or { panic('could not reserve 256 MiB') }
	mut root := memory.LinearArena.new(region, region_size)

	results := [
		bench_arena_alloc(mut root),
		bench_pool(mut root),
		bench_entity(mut root),
		bench_epoch(mut root),
	]
	date := time.now().custom_format('YYYY-MM-DD-HHmmss')
	report := benchkit.Report{
		suite:     'm1_memory'
		label:     label
		date:      date
		v_version: 'V 0.5.2 ' + @VHASH
		results:   results
	}
	path := benchkit.write_report(report, benchkit.results_dir()) or { panic('could not write report: ${err}') }

	print_table(report)
	println('report: ${path}')
	if prev := benchkit.latest_report(benchkit.results_dir(), 'm1_memory', path) {
		println('')
		println('compared to previous report (${prev.date}):')
		print(benchkit.compare(prev, report))
	}
	memory.release(region)
}

fn print_table(r benchkit.Report) {
	println('name                   entities  median(ns/sample)  p99(ns/sample)   memory(B)')
	for res in r.results {
		println('${res.name:-24} ${res.entities:6}   ${res.stats.median_ns:16}  ${res.stats.p99_ns:14}   ${res.mem_bytes:9}')
	}
}

// 100k x alloc_aligned(64, 64) + reset. mem_bytes: the bytes the arena uses in one run.
fn bench_arena_alloc(mut root memory.LinearArena) benchkit.Result {
	base := root.alloc_aligned(arena_bench_size, 64) or { panic('could not allocate arena region') }
	mut arena := memory.LinearArena.new(base, arena_bench_size)
	for _ in 0 .. ops {
		arena.alloc_aligned(64, 64) or { panic('arena exhausted') }
	}
	mem := arena.used()
	arena.reset()

	ap := &arena
	f := fn [ap] () {
		mut a := unsafe { ap }
		for _ in 0 .. ops {
			a.alloc_aligned(64, 64) or { panic('arena exhausted') }
		}
		a.reset()
	}
	stats := benchkit.measure(warmup, iterations, f)
	return benchkit.Result{
		name:           'arena_alloc_64b'
		ops_per_sample: ops
		stats:          stats
		mem_bytes:      mem
	}
}

// 100k slots (32 B): take all, release all. Arena bytes are the difference in arena usage across the setup.
fn bench_pool(mut root memory.LinearArena) benchkit.Result {
	before := root.used()
	mut pool := memory.PoolAllocator.new(mut root, 32, ops) or { panic('could not build pool') }
	mem := root.used() - before

	pp := &pool
	f := fn [pp] () {
		mut p := unsafe { pp }
		for _ in 0 .. ops {
			p.acquire() or { panic('pool is full') }
		}
		// The lowest free slot is handed out first, so the indices come in order 0..ops-1.
		for i in 0 .. ops {
			if !p.release(i) {
				panic('could not release slot')
			}
		}
	}
	stats := benchkit.measure(warmup, iterations, f)
	return benchkit.Result{
		name:           'pool_acquire_release'
		ops_per_sample: ops
		stats:          stats
		mem_bytes:      mem
	}
}

// cap 100k: 100k creates, then 100k destroys. Handles are allocated in advance; no allocation during measurement.
fn bench_entity(mut root memory.LinearArena) benchkit.Result {
	before := root.used()
	mut ea := ecs.EntityAllocator.new(mut root, ops) or { panic('could not build entity allocator') }
	mem := root.used() - before

	mut handles := []ecs.EntityID{len: int(ops)}
	ep := &ea
	hp := &handles
	f := fn [ep, hp] () {
		mut e := unsafe { ep }
		h := unsafe { hp }
		for i in 0 .. h.len {
			created := e.create() or { panic('entities exhausted') }
			unsafe {
				h[i] = created
			}
		}
		for i in 0 .. h.len {
			if !e.destroy(unsafe { h[i] }) {
				panic('could not destroy entity')
			}
		}
	}
	stats := benchkit.measure(warmup, iterations, f)
	return benchkit.Result{
		name:           'entity_create_destroy'
		entities:       ops
		ops_per_sample: ops
		stats:          stats
		mem_bytes:      mem
	}
}

// 100k x alloc(32, 16); advance every 1000 allocations. Half capacity is 64 KiB; one frame uses 32 KB.
fn bench_epoch(mut root memory.LinearArena) benchkit.Result {
	before := root.used()
	mut ea := memory.EpochArena.new(mut root, u64(64) * 1024) or { panic('could not build epoch') }
	mem := root.used() - before

	ep := &ea
	f := fn [ep] () {
		mut e := unsafe { ep }
		for i in 0 .. ops {
			e.alloc(32, 16) or { panic('epoch exhausted') }
			if (i + 1) % 1000 == 0 {
				e.advance()
			}
		}
	}
	stats := benchkit.measure(warmup, iterations, f)
	return benchkit.Result{
		name:           'epoch_advance'
		ops_per_sample: ops
		stats:          stats
		mem_bytes:      mem
	}
}
