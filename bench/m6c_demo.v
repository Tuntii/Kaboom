module main

import os
import math
import memory
import ecs
import sim
import cmd
import kernels
import protocol
import bench.m5scene

// M6c demo scene: `v -gc none run bench/m6c_demo.v examples/health/health_demo.vscene`.
// M5 demo scene (5000 discs); each disc gets Health{hp: start_hp} added. Health is defined with the same layout as the
// @component block in health.vs;
// scene.load defines it from the v2 schema, so script.load afterwards is a no-op.
const start_hp = f32(100)

fn main() {
	if os.args.len != 2 {
		eprintln('usage: m6c_demo <path.vscene>')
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

	mut hp_field := ecs.default_field('hp', .f32_)
	hp_field.min = 0
	hp_field.max = 100
	hp_field.ranged = true
	hp_field.unit = 'hp'
	hid := s.define_component('Health', [hp_field]) or { panic('could not define Health: ${err}') }
	hp_idx := (s.registry().component(hid) or { panic('no Health schema') }).field_index('hp') or { panic('no hp') }

	// The first sc.discs entities are discs (build_scene order); their ids are read from the world.
	mut cmds := []cmd.Command{cap: sc.discs * 2}
	alloc := s.world.entities()
	mut n := 0
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		if n >= sc.discs {
			break
		}
		cmds << cmd.Command{
			kind:   .add_component
			source: .editor
			comp:   hid
			entity: e
		}
		cmds << cmd.Command{
			kind:   .set_field
			source: .editor
			comp:   hid
			field:  hp_idx
			entity: e
			value:  u64(math.f32_bits(start_hp))
		}
		n++
	}
	m5scene.push_batched(mut s, cmds)
	os.mkdir_all(os.dir(path)) or {}
	os.write_file(path, protocol.scene_text(&s.world, s.registry())) or { panic('could not write scene: ${err}') }
	println('scene written: ${path} (${sc.discs} discs)')
	s.free()
}
