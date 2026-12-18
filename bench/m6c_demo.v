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

// M6c gösterim sahnesi: `v -gc none run bench/m6c_demo.v examples/health/health_demo.vscene`.
// M5 gösterim sahnesi (5000 daire), her daireye Health{hp: start_hp} eklenir. Health, health.vs'in
// @component bloğuyla aynı düzende tanımlanır; scene.load v2 şemasından tanımlar, script.load sonra no-op olur.
const start_hp = f32(100)
// Her low_every. daire düşük hp ile başlar: 600 adımda ölümler görünür, renkler çeşitlenir.
const low_every = 4
const low_hp = f32(20)

fn main() {
	if os.args.len != 2 {
		eprintln('kullanim: m6c_demo <yol.vscene>')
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

	mut hp_field := ecs.default_field('hp', .f32_)
	hp_field.min = 0
	hp_field.max = 100
	hp_field.ranged = true
	hp_field.unit = 'hp'
	hid := s.define_component('Health', [hp_field]) or { panic('Health tanimlanamadi: ${err}') }
	hp_idx := (s.registry().component(hid) or { panic('Health semasi yok') }).field_index('hp') or { panic('hp yok') }

	// İlk sc.discs varlık dairedir (build_scene sırası); kimlikler dünyadan okunur.
	mut cmds := []cmd.Command{cap: sc.discs * 2}
	alloc := s.world.entities()
	mut n := 0
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		if n >= sc.discs {
			break
		}
		hp := if n % low_every == 0 { low_hp } else { start_hp }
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
			value:  u64(math.f32_bits(hp))
		}
		n++
	}
	for start := 0; start < cmds.len; start += int(cfg.queue_capacity) {
		end := if start + int(cfg.queue_capacity) < cmds.len { start + int(cfg.queue_capacity) } else { cmds.len }
		for i in start .. end {
			if s.push(cmds[i]) != .ok {
				panic('komut kuyruga sigmadi')
			}
		}
		if s.flush() != u32(end - start) {
			panic('komut batch: beklenenden az ok')
		}
	}
	os.mkdir_all(os.dir(path)) or {}
	os.write_file(path, protocol.scene_text(&s.world, s.registry())) or { panic('sahne yazilamadi: ${err}') }
	println('sahne yazildi: ${path} (${sc.discs} daire)')
	s.free()
}
