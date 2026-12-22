module main

import os
import time
import math
import memory
import ecs
import cmd
import sim
import platform
import render
import bench.benchkit

// M3 render benchmark: 100k quads in a hidden 1280x720 window. Measured: prepare only; draw + glFinish; prepare + draw + glFinish.
// Data is generated from a seed with splitmix64; render is reported separately from the simulation (spec §7.14).
const suite_name = 'm3_render'
const seed = u64(0x5EED)
const entity_count = u32(100_000)
const queue_capacity = u32(131_072)
// Entities per batch during setup: 10 commands/entity * 10k = 100k, which stays below the queue capacity.
const setup_chunk = 10_000
const warmup = 10
const iterations = 200
const view_h = f32(220)
const alpha = f32(0.5)

// splitmix64 state. The same seed produces the same sequence.
struct Rng {
mut:
	state u64
}

fn (mut r Rng) next() u64 {
	r.state += u64(0x9E3779B97F4A7C15)
	mut z := r.state
	z = (z ^ (z >> 30)) * u64(0xBF58476D1CE4E5B9)
	z = (z ^ (z >> 27)) * u64(0x94D049BB133111EB)
	return z ^ (z >> 31)
}

// f32 in [lo, hi). Uses the top 24 bits; exact because the divisor is 2^24.
fn (mut r Rng) f32_in(lo f32, hi f32) f32 {
	x := r.next()
	return lo + (hi - lo) * f32(u32(x >> 40)) / f32(1 << 24)
}

// All measurement state is in one heap object; closures carry pointers (same pattern as M2).
struct Bench {
mut:
	world &ecs.World
	f     render.QuadFields
	n     u32
	cw    int
	ch    int
	r     render.Renderer
}

fn config() sim.Config {
	return sim.Config{
		capacity:        entity_count
		queue_capacity:  queue_capacity
		record_capacity: 1
	}
}

fn set_cmd(comp u16, field u16, e ecs.EntityID, v f32) cmd.Command {
	return cmd.Command{
		kind:   .set_field
		source: .editor
		comp:   comp
		field:  field
		entity: e
		value:  u64(math.f32_bits(v))
	}
}

fn add_cmd(comp u16, e ecs.EntityID) cmd.Command {
	return cmd.Command{
		kind:   .add_component
		source: .editor
		comp:   comp
		entity: e
	}
}

// Pushes the commands in chunks of the queue capacity, flushing after each chunk. Each batch must be fully accepted.
fn push_batched(mut s sim.Sim, cmds []cmd.Command) {
	for start := 0; start < cmds.len; start += int(queue_capacity) {
		end := if start + int(queue_capacity) < cmds.len { start + int(queue_capacity) } else { cmds.len }
		for i in start .. end {
			if s.push(cmds[i]) != .ok {
				panic('command did not fit in the queue')
			}
		}
		if s.flush() != u32(end - start) {
			panic('command batch: fewer accepted than expected')
		}
	}
}

// Setup: spawn entities (read the ids from the spawn results), then write Transform + Sprite fields in batches.
// Position in [-100, 100), size [0.2, 1.0), color [0, 1). prev_* is set equal to the position so the first frame does not jump.
fn setup(mut s sim.Sim, mut rng Rng, f render.QuadFields) []ecs.EntityID {
	mut ids := []ecs.EntityID{len: int(entity_count)}
	for base := 0; base < int(entity_count); base += int(queue_capacity) {
		end := if base + int(queue_capacity) < int(entity_count) {
			base + int(queue_capacity)
		} else {
			int(entity_count)
		}
		for _ in base .. end {
			if s.push(cmd.Command{ kind: .spawn, source: .editor }) != .ok {
				panic('spawn did not fit in the queue')
			}
		}
		if s.flush() != u32(end - base) {
			panic('spawn: fewer accepted than expected')
		}
		for i in base .. end {
			r := s.queue.result(u32(i - base))
			if r.status != .ok {
				panic('spawn failed')
			}
			ids[i] = r.entity
		}
	}

	for base := 0; base < ids.len; base += setup_chunk {
		end := if base + setup_chunk < ids.len { base + setup_chunk } else { ids.len }
		mut cmds := []cmd.Command{cap: (end - base) * 10}
		for e in ids[base..end] {
			cmds << add_cmd(ecs.transform_id, e)
			cmds << add_cmd(ecs.sprite_id, e)
			x := rng.f32_in(-100.0, 100.0)
			y := rng.f32_in(-100.0, 100.0)
			cmds << set_cmd(ecs.transform_id, f.x, e, x)
			cmds << set_cmd(ecs.transform_id, f.y, e, y)
			cmds << set_cmd(ecs.transform_id, f.prev_x, e, x)
			cmds << set_cmd(ecs.transform_id, f.prev_y, e, y)
			cmds << set_cmd(ecs.sprite_id, f.size, e, rng.f32_in(0.2, 1.0))
			cmds << set_cmd(ecs.sprite_id, f.r, e, rng.f32_in(0.0, 1.0))
			cmds << set_cmd(ecs.sprite_id, f.g, e, rng.f32_in(0.0, 1.0))
			cmds << set_cmd(ecs.sprite_id, f.b, e, rng.f32_in(0.0, 1.0))
		}
		push_batched(mut s, cmds)
	}
	return ids
}

// Runs the measurement. f is called (warmup + iterations) times; draw_calls must grow by exactly expected_draws.
fn measure_checked(b &Bench, name string, expected_draws u64, f fn ()) benchkit.Stats {
	before := b.r.draw_calls()
	st := benchkit.measure(warmup, iterations, f)
	grown := b.r.draw_calls() - before
	if grown != expected_draws {
		panic('${name}: draw_calls grew by ${grown}, expected ${expected_draws}')
	}
	return st
}

@[console]
fn main() {
	label := if os.args.len > 1 { os.args[1] } else { 'local' }
	reg := ecs.core_registry() or { panic('could not build registry') }
	f := render.resolve_quad_fields(&reg) or { panic('could not resolve field indices: ${err}') }

	// The window and GL are set up first; on failure the program exits with a clear message.
	mut w := platform.Window.new(platform.WindowConfig{ visible: false, width: 1280, height: 720 }) or {
		eprintln('m3_render: could not open window (GL may be unavailable): ${err}')
		exit(3)
	}
	render.load_gl() or {
		eprintln('m3_render: could not load GL functions: ${err}')
		w.close()
		exit(3)
	}
	r := render.Renderer.new(entity_count) or {
		eprintln('m3_render: could not build Renderer: ${err}')
		w.close()
		exit(3)
	}
	cw, ch := w.size()

	region_size := config().bytes_needed(&reg)
	region := memory.reserve(region_size) or { panic('could not reserve region') }
	mut arena := memory.LinearArena.new(region, region_size)
	mut s := sim.Sim.new(mut arena, &reg, config()) or { panic('could not build sim') }
	mut rng := Rng{
		state: seed
	}
	setup(mut s, mut rng, f)
	// World summary after setup (same 0x%016x format as m2); the measurements do not change the world.
	scene_hash := '0x${s.state_hash():016x}'
	mem := arena.used()

	mut b := &Bench{
		world: &s.world
		f:     f
		cw:    cw
		ch:    ch
		r:     r
	}
	// The renderer's own buffer: draw only uploads this. With a separate array, zeroed instances would be drawn.
	mut out := b.r.payload()
	n0, skipped0 := render.prepare(b.world, b.f, alpha, mut out)
	if skipped0 != 0 || n0 != entity_count {
		panic('setup: ${n0} written, ${skipped0} skipped, expected ${entity_count}')
	}
	if out[0].w <= 0 {
		panic('setup: payload[0].size ${out[0].w} (zeroed instance)')
	}
	b.n = n0

	bp := b
	f_prepare := fn [bp] () {
		mut m := unsafe { bp }
		mut o := m.r.payload()
		_, skipped := render.prepare(m.world, m.f, alpha, mut o)
		if skipped != 0 {
			panic('prepare: capacity exceeded')
		}
	}
	f_draw := fn [bp] () {
		mut m := unsafe { bp }
		m.r.draw(render.Camera{ view_h: view_h }, m.cw, m.ch, m.n)
		render.finish()
	}
	f_frame := fn [bp] () {
		mut m := unsafe { bp }
		mut o := m.r.payload()
		n, skipped := render.prepare(m.world, m.f, alpha, mut o)
		if skipped != 0 {
			panic('frame: capacity exceeded')
		}
		m.r.draw(render.Camera{ view_h: view_h }, m.cw, m.ch, n)
		render.finish()
	}

	// prepare only: there must be no draw call.
	prepare_stats := measure_checked(bp, 'render_prepare_100k', 0, f_prepare)
	// draw and frame: each measurement is (warmup + iterations) frames, and each frame is exactly one draw call.
	frames := u64(warmup + iterations)
	draw_stats := measure_checked(bp, 'render_draw_100k', frames, f_draw)
	frame_stats := measure_checked(bp, 'render_frame_100k', frames, f_frame)

	results := [
		benchkit.Result{
			name:           'render_prepare_100k'
			entities:       entity_count
			ops_per_sample: 1
			stats:          prepare_stats
			mem_bytes:      mem
			state_hash:     scene_hash
			seed:           seed
		},
		benchkit.Result{
			name:           'render_draw_100k'
			entities:       entity_count
			ops_per_sample: 1
			stats:          draw_stats
			mem_bytes:      mem
			state_hash:     scene_hash
			seed:           seed
		},
		benchkit.Result{
			name:           'render_frame_100k'
			entities:       entity_count
			ops_per_sample: 1
			stats:          frame_stats
			mem_bytes:      mem
			state_hash:     scene_hash
			seed:           seed
		},
	]
	date := time.now().custom_format('YYYY-MM-DD-HHmmss')
	report := benchkit.Report{
		suite:     suite_name
		label:     label
		date:      date
		v_version: 'V 0.5.2 ' + @VHASH
		results:   results
	}
	dir := benchkit.results_dir()
	path := benchkit.write_report(report, dir) or { panic('could not write report: ${err}') }

	print_table(report)
	println('report: ${path}')
	if prev := benchkit.latest_report(dir, suite_name, path) {
		println('')
		println('compared to previous report (${prev.date}):')
		print(benchkit.compare(prev, report))
	}

	b.r.close()
	w.close()
	memory.release(region)
}

fn print_table(r benchkit.Report) {
	println('name                   entities ops/sample median(ns/sample)  p99(ns/sample)   memory(B)')
	for res in r.results {
		println('${res.name:-24} ${res.entities:6}   ${res.ops_per_sample:8}  ${res.stats.median_ns:16}  ${res.stats.p99_ns:14}   ${res.mem_bytes:9}')
	}
}
