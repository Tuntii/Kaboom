module main

import os
import time
import math
import memory
import ecs
import cmd
import sim
import vscript
import kernels
import bench.m5scene
import bench.benchkit

// M6a benchmark: VScript script on 100k entities per tick. Scenario A: Transform + Body + Sprite (no collider or contacts; the physics pipeline still runs).
// Scenario B: M5 scene (physics + script). The script reads Body.vx, branches, and emits one write command to Sprite.g.
// The script stage is measured with sim.script_phase_ns (set_script_timing). Data is generated from a seed with splitmix64.
const suite_name = 'm6_vscript'
const seed = u64(0x6A)
const entity_count = 100_000
// The script emits 100k writes per tick, which do not fit in the default queue of 65,536.
const queue_capacity = u32(131_072)
const warmup = 120
const ticks = 600
const rule_src = '@event on_tick(e) with Body, Sprite {\n\tif e.Body.vx > 0 {\n\t\te.Sprite.g = 1\n\t} else {\n\t\te.Sprite.g = 0\n\t}\n}\n'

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

// f32 in [lo, hi); top 24 bits.
fn (mut r Rng) f32_in(lo f32, hi f32) f32 {
	x := r.next()
	return lo + (hi - lo) * f32(u32(x >> 40)) / f32(1 << 24)
}

// Result summary: the tick, script, physics and command measurements of a single scenario.
struct Run {
	name      string
	entities  int
	total     benchkit.Stats
	script    benchkit.Stats
	barrier   benchkit.Stats
	physics   ?benchkit.Stats
	commands  benchkit.Stats
	mem_bytes u64
	hash      u64
	queue_cap u32
}

fn fidx(reg &ecs.Registry, comp u16, name string) u16 {
	c := reg.component(comp) or { panic('no such component') }
	return c.field_index(name) or { panic('no field: ${name}') }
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

fn spawn_all(mut s sim.Sim, n int) []ecs.EntityID {
	mut ids := []ecs.EntityID{len: n}
	for base := 0; base < n; base += int(queue_capacity) {
		end := if base + int(queue_capacity) < n { base + int(queue_capacity) } else { n }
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
	return ids
}

// Scenario A: 100k entities, Transform + Body + Sprite; Body.vx between -10 and 10 (the branch goes both ways).
fn setup_a(mut s sim.Sim, reg &ecs.Registry) {
	ids := spawn_all(mut s, entity_count)
	b_vx := fidx(reg, ecs.body_id, 'vx')
	mut rng := Rng{
		state: seed
	}
	mut cmds := []cmd.Command{cap: entity_count * 4}
	for e in ids {
		cmds << add_cmd(ecs.transform_id, e)
		cmds << add_cmd(ecs.body_id, e)
		cmds << add_cmd(ecs.sprite_id, e)
		cmds << set_cmd(ecs.body_id, b_vx, e, rng.f32_in(-10.0, 10.0))
	}
	push_batched(mut s, cmds)
}

fn config_a() sim.Config {
	return sim.Config{
		capacity:        entity_count
		queue_capacity:  queue_capacity
		record_capacity: 1
	}
}

// Run: fresh Sim, setup, script load, warmup, measurement. All measurements are read after the tick.
fn run_scenario(reg &ecs.Registry, scene_b bool) Run {
	sc := m5scene.bench_scene()
	cfg := if scene_b { m5scene.config(sc, kernels.Simd.auto) } else { config_a() }
	need := cfg.bytes_needed(reg)
	region := memory.reserve(need) or { panic('could not reserve region') }
	defer {
		memory.release(region)
	}
	mut arena := memory.LinearArena.new(region, need)
	mut s := sim.Sim.new(mut arena, reg, cfg) or { panic('could not build sim') }
	if scene_b {
		m5scene.build_scene(mut s, reg, sc)
	} else {
		setup_a(mut s, reg)
	}
	res := vscript.compile('m6', rule_src, reg)
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script('m6', ch) or { panic(err) }
	mem := arena.used() + s.script_region_bytes() // the script region lies outside the arena
	for _ in 0 .. warmup {
		s.step()
	}
	s.set_physics_timing(true)
	s.set_script_timing(true)
	s.set_flush_timing(true)
	mut total := []u64{cap: ticks}
	mut script := []u64{cap: ticks}
	mut barrier := []u64{cap: ticks}
	mut phys := []u64{cap: ticks}
	mut cmds := []u64{cap: ticks}
	for _ in 0 .. ticks {
		t0 := time.sys_mono_now()
		s.step()
		total << time.sys_mono_now() - t0
		script << s.script_phase_ns()
		barrier << s.flush_phase_ns()
		t := s.physics_timings()
		phys << t.gather + t.velocity + t.grid + t.contacts + t.solve + t.position + t.baumgarte + t.scatter
		cmds << u64(s.queue.len())
	}
	errs := s.runtime_errors(0)
	if errs.len > 0 {
		panic('script run error: ${errs.len}')
	}
	out := Run{
		name:      if scene_b { 'B_m5_physics_script' } else { 'A_100k_script' }
		entities:  if scene_b { sc.discs } else { entity_count }
		total:     benchkit.summarize(total) or { panic('no samples') }
		script:    benchkit.summarize(script) or { panic('no samples') }
		barrier:   benchkit.summarize(barrier) or { panic('no samples') }
		physics:   if scene_b { benchkit.summarize(phys) or { panic('no samples') } } else { none }
		commands:  benchkit.summarize(cmds) or { panic('no samples') }
		mem_bytes: mem
		hash:      s.state_hash()
		queue_cap: cfg.queue_capacity
	}
	s.free()
	return out
}

fn print_run(r Run) {
	println('')
	println('scenario ${r.name}: ${r.entities} entities, memory ${r.mem_bytes / 1048576} MiB, queue_capacity ${r.queue_cap}')
	println('stage                  min(us)  median(us)   p99(us)  median ns/entity')
	row('tick (total)', r.total, r.entities)
	row('script (on_tick)', r.script, r.entities)
	row('barrier (flush)', r.barrier, r.entities)
	if p := r.physics {
		row('physics (total)', p, r.entities)
	}
	println('commands/tick: median ${r.commands.median_ns}, p99 ${r.commands.p99_ns}, min ${r.commands.min_ns}')
	println('state hash: 0x${r.hash:016x}')
}

fn row(name string, x benchkit.Stats, entities int) {
	ns_per := f64(x.median_ns) / f64(entities)
	println('${name:-20} ${f64(x.min_ns) / 1000.0:10.1f} ${f64(x.median_ns) / 1000.0:11.1f} ${f64(x.p99_ns) / 1000.0:9.1f} ${ns_per:10.2f}')
}

fn results_of(r Run) []benchkit.Result {
	mut out := []benchkit.Result{}
	out << benchkit.Result{
		name:           'tick_${r.name}'
		entities:       u32(r.entities)
		ops_per_sample: 1
		stats:          r.total
		mem_bytes:      r.mem_bytes
		state_hash:     '0x${r.hash:016x}'
		seed:           seed
	}
	out << benchkit.Result{
		name:           'script_${r.name}'
		entities:       u32(r.entities)
		ops_per_sample: 1
		stats:          r.script
		mem_bytes:      r.mem_bytes
		seed:           seed
	}
	out << benchkit.Result{
		name:           'barrier_${r.name}'
		entities:       u32(r.entities)
		ops_per_sample: 1
		stats:          r.barrier
		mem_bytes:      r.mem_bytes
		seed:           seed
	}
	if p := r.physics {
		out << benchkit.Result{
			name:           'physics_${r.name}'
			entities:       u32(r.entities)
			ops_per_sample: 1
			stats:          p
			mem_bytes:      r.mem_bytes
			seed:           seed
		}
	}
	return out
}

fn main() {
	label := if os.args.len > 1 { os.args[1] } else { 'local' }
	reg := ecs.core_registry() or { panic('could not build registry') }

	a := run_scenario(&reg, false)
	b := run_scenario(&reg, true)
	print_run(a)
	print_run(b)

	mut results := []benchkit.Result{}
	results << results_of(a)
	results << results_of(b)
	report := benchkit.Report{
		suite:     suite_name
		label:     label
		date:      time.now().custom_format('YYYY-MM-DD-HHmmss')
		v_version: 'V 0.5.2 ' + @VHASH
		results:   results
	}
	path := benchkit.write_report(report, benchkit.results_dir()) or { panic('could not write report: ${err}') }
	println('')
	println('report: ${path}')
}
