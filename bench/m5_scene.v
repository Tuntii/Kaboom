module main

import os
import memory
import ecs
import sim
import kernels
import protocol
import bench.m5scene

// M5 demo scene: `v run bench/m5_scene.v <path>` writes a .vscene with 5000 discs and 4 walls (opens in the editor).
fn main() {
	if os.args.len != 2 {
		eprintln('usage: m5_scene <path.vscene>')
		exit(2)
	}
	path := os.args[1]
	reg := ecs.core_registry() or { panic('could not build registry') }
	sc := m5scene.demo_scene()
	cfg := m5scene.config(sc, kernels.Simd.auto)
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('could not reserve region') }
	defer {
		memory.release(region)
	}
	mut arena := memory.LinearArena.new(region, need)
	mut s := sim.Sim.new(mut arena, &reg, cfg) or { panic('could not build sim') }
	m5scene.build_scene(mut s, &reg, sc)
	os.mkdir_all(os.dir(path)) or {}
	os.write_file(path, protocol.scene_text(&s.world, &reg)) or { panic('could not write scene: ${err}') }
	println('scene written: ${path} (${sc.discs} discs)')
	s.free()
}