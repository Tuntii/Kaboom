module main

import os
import memory
import ecs
import sim
import kernels
import protocol
import bench.m5scene

// M5 gösterim sahnesi: `v run bench/m5_scene.v <yol>` 5000 daire + 4 duvar içeren .vscene yazar (editörde açılır).
fn main() {
	if os.args.len != 2 {
		eprintln('kullanim: m5_scene <yol.vscene>')
		exit(2)
	}
	path := os.args[1]
	reg := ecs.core_registry() or { panic('registry kurulamadi') }
	sc := m5scene.demo_scene()
	cfg := m5scene.config(sc, kernels.Simd.auto)
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('bolge ayrilamadi') }
	defer {
		memory.release(region)
	}
	mut arena := memory.LinearArena.new(region, need)
	mut s := sim.Sim.new(mut arena, &reg, cfg) or { panic('sim kurulamadi') }
	m5scene.build_scene(mut s, &reg, sc)
	os.mkdir_all(os.dir(path)) or {}
	os.write_file(path, protocol.scene_text(&s.world, &reg)) or { panic('sahne yazilamadi: ${err}') }
	println('sahne yazildi: ${path} (${sc.discs} daire)')
	s.free()
}