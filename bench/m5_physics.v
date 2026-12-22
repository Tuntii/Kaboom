module main

import os
import time
import memory
import ecs
import sim
import kernels
import bench.m5scene
import bench.benchkit

// M5 physics benchmark: 100k discs in one box; tick time and stage times with the scalar and AVX2 kernels.
// Data is generated from a seed with splitmix64. Flags: --simd scalar|avx2|both, --ticks N, --warmup N, --label L.
// Demo scene: bench/m5_scene.v.
const suite_name = 'm5_physics'
const seed = m5scene.seed
// One run in one mode: fresh Sim, scene, warmup, measurement. Returns: stage samples and the final state hash.
struct Run {
	mode      string
	total     benchkit.Stats
	stages    []benchkit.Stats // gather velocity grid contacts solve position baumgarte scatter
	contacts  u64
	dropped   u32
	hash      u64
	mem_bytes u64
}

const stage_names = ['gather', 'velocity', 'grid', 'contacts', 'solve', 'position', 'baumgarte', 'scatter']

fn run_mode(reg &ecs.Registry, sc m5scene.Scene, mode kernels.Simd, ticks int, warmup int) Run {
	cfg := m5scene.config(sc, mode)
	need := cfg.bytes_needed(reg)
	region := memory.reserve(need) or { panic('could not reserve region') }
	defer {
		memory.release(region)
	}
	mut arena := memory.LinearArena.new(region, need)
	mut s := sim.Sim.new(mut arena, reg, cfg) or { panic('could not build sim') }
	m5scene.build_scene(mut s, reg, sc)
	mem := arena.used()
	for _ in 0 .. warmup {
		s.step()
	}
	s.set_physics_timing(true)
	mut total := []u64{cap: ticks}
	mut st := [][]u64{len: stage_names.len, init: []u64{cap: ticks}}
	mut contacts := []u64{cap: ticks}
	for _ in 0 .. ticks {
		t0 := time.sys_mono_now()
		s.step()
		total << time.sys_mono_now() - t0
		t := s.physics_timings()
		st[0] << t.gather
		st[1] << t.velocity
		st[2] << t.grid
		st[3] << t.contacts
		st[4] << t.solve
		st[5] << t.position
		st[6] << t.baumgarte
		st[7] << t.scatter
		contacts << u64(s.physics_stats().contacts)
	}
	mut stages := []benchkit.Stats{}
	for i in 0 .. stage_names.len {
		stages << benchkit.summarize(st[i]) or { panic('no samples') }
	}
	cs := benchkit.summarize(contacts) or { panic('no samples') }
	out := Run{
		mode:      if mode == .avx2 { 'avx2' } else { 'scalar' }
		total:     benchkit.summarize(total) or { panic('no samples') }
		stages:    stages
		contacts:  cs.median_ns // summarize sorts; the values are contact counts
		dropped:   s.physics_stats().dropped_contacts
		hash:      s.state_hash()
		mem_bytes: mem
	}
	s.free()
	return out
}

fn print_run(r Run, sc m5scene.Scene) {
	println('')
	println('mode: ${r.mode}, ${sc.discs} discs, memory ${r.mem_bytes / 1048576} MiB, median contacts/tick ${r.contacts}, dropped contacts ${r.dropped}')
	println('stage                  min(us)  median(us)   p99(us)')
	println('${'tick (toplam)':-20} ${f64(r.total.min_ns) / 1000.0:10.1f} ${f64(r.total.median_ns) / 1000.0:11.1f} ${f64(r.total.p99_ns) / 1000.0:9.1f}')
	for i, n in stage_names {
		x := r.stages[i]
		println('${n:-20} ${f64(x.min_ns) / 1000.0:10.1f} ${f64(x.median_ns) / 1000.0:11.1f} ${f64(x.p99_ns) / 1000.0:9.1f}')
	}
	println('state hash: 0x${r.hash:016x}')
}

fn results_of(r Run, sc m5scene.Scene) []benchkit.Result {
	mut out := []benchkit.Result{}
	out << benchkit.Result{
		name:           'tick_${r.mode}_${sc.discs / 1000}k'
		entities:       u32(sc.discs)
		ops_per_sample: 1
		stats:          r.total
		mem_bytes:      r.mem_bytes
		state_hash:     '0x${r.hash:016x}'
		seed:           seed
	}
	for i, n in stage_names {
		out << benchkit.Result{
			name:           '${n}_${r.mode}_${sc.discs / 1000}k'
			entities:       u32(sc.discs)
			ops_per_sample: 1
			stats:          r.stages[i]
			mem_bytes:      r.mem_bytes
			seed:           seed
		}
	}
	return out
}

fn main() {
	mut simd := 'both'
	mut ticks := 600
	mut warmup := 120
	mut label := 'local'
	mut i := 1
	for i < os.args.len {
		a := os.args[i]
		if a in ['--simd', '--ticks', '--warmup', '--label'] && i + 1 < os.args.len {
			v := os.args[i + 1]
			match a {
				'--simd' { simd = v }
				'--ticks' { ticks = v.int() }
				'--warmup' { warmup = v.int() }
				else { label = v }
			}
			i += 2
			continue
		}
		eprintln('usage: m5_physics [--simd scalar|avx2|both] [--ticks N] [--warmup N] [--label L]')
		exit(2)
	}
	if simd !in ['scalar', 'avx2', 'both'] || ticks <= 0 || warmup < 0 {
		eprintln('invalid flag value')
		exit(2)
	}
	reg := ecs.core_registry() or { panic('could not build registry') }

	sc := m5scene.bench_scene()
	mut runs := []Run{}
	if simd in ['scalar', 'both'] {
		runs << run_mode(&reg, sc, .scalar, ticks, warmup)
	}
	if simd in ['avx2', 'both'] {
		if kernels.has_avx2() {
			runs << run_mode(&reg, sc, .avx2, ticks, warmup)
		} else {
			println('AVX2 not available: skipped')
		}
	}
	mut results := []benchkit.Result{}
	for r in runs {
		print_run(r, sc)
		results << results_of(r, sc)
	}
	if runs.len == 2 {
		if runs[0].hash != runs[1].hash {
			panic('determinism: scalar and avx2 hashes differ (0x${runs[0].hash:016x} != 0x${runs[1].hash:016x})')
		}
		println('')
		println('scalar and avx2 hashes equal: 0x${runs[0].hash:016x}')
	}
	report := benchkit.Report{
		suite:     suite_name
		label:     label
		date:      time.now().custom_format('YYYY-MM-DD-HHmmss')
		v_version: 'V 0.5.2 ' + @VHASH
		results:   results
	}
	path := benchkit.write_report(report, benchkit.results_dir()) or { panic('could not write report: ${err}') }
	println('report: ${path}')
}
