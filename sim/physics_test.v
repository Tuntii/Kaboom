module sim

import cmd
import ecs
import kernels
import math
import memory
import os


// Allocates memory for the test and sets up a Sim; the region is released by the caller.
fn open_sim(cfg Config) (Sim, &u8) {
	reg := ecs.core_registry() or { panic(err) }
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	return s, region
}

fn read_f32(s &Sim, e ecs.EntityID, comp u16, field u16) f32 {
	bits := s.world.get_field(e, comp, field) or { panic('get_field none') }
	return math.f32_from_bits(u32(bits))
}

// Field indices are component declaration order (ecs/core.v): Transform x,y; Body vx,vy; Dynamics ax,ay,mass,damping;
// Collider radius,restitution; Wall hx,hy.
fn set_f32(mut s Sim, e ecs.EntityID, comp u16, field u16, v f32) {
	s.world.set_field(e, comp, field, u64(math.f32_bits(v)))
}

// Transform + Body + Collider + Dynamics (ay gravity, mass 0 → 1 kg).
fn add_disc(mut s Sim, x f32, y f32, r f32, rest f32) ecs.EntityID {
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.transform_id)
	s.world.add_component(e, ecs.body_id)
	s.world.add_component(e, ecs.collider_id)
	s.world.add_component(e, ecs.dynamics_id)
	set_f32(mut s, e, ecs.transform_id, 0, x)
	set_f32(mut s, e, ecs.transform_id, 1, y)
	set_f32(mut s, e, ecs.collider_id, 0, r)
	set_f32(mut s, e, ecs.collider_id, 1, rest)
	set_f32(mut s, e, ecs.dynamics_id, 1, f32(-9.81))
	return e
}

fn add_wall(mut s Sim, cx f32, cy f32, hx f32, hy f32) {
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.transform_id)
	s.world.add_component(e, ecs.wall_id)
	set_f32(mut s, e, ecs.transform_id, 0, cx)
	set_f32(mut s, e, ecs.transform_id, 1, cy)
	set_f32(mut s, e, ecs.wall_id, 0, hx)
	set_f32(mut s, e, ecs.wall_id, 1, hy)
}

// Inner size 4 × 6 m: x ∈ [-2, 2], y ∈ [0, 6]. Four walls (ground, ceiling, left, right).
fn add_box(mut s Sim) {
	add_wall(mut s, 0, -0.5, 2.5, 0.5)
	add_wall(mut s, 0, 6.5, 2.5, 0.5)
	add_wall(mut s, -2.5, 3, 0.5, 3.5)
	add_wall(mut s, 2.5, 3, 0.5, 3.5)
}

// n circles: r 0.05–0.15 (LCG, seed 42); a 12-column lattice, spacing 0.3 m, no overlap at the start.
fn build_stack(mut s Sim, n int) []ecs.EntityID {
	mut ids := []ecs.EntityID{}
	mut seed := u32(42)
	for i in 0 .. n {
		seed = seed * u32(1664525) + u32(1013904223)
		r := f32(0.05) + f32(0.1) * (f32(seed >> 8) / f32(1 << 24))
		col := f32(i % 12)
		row := f32(i / 12)
		ids << add_disc(mut s, f32(-1.8) + f32(0.3) * col, f32(0.15) + f32(0.3) * row, r, f32(0.2))
	}
	return ids
}

fn test_gravity_free_fall() {
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	e := add_disc(mut s, 0, 100, 0.1, 0)
	mut v := f32(0)
	for _ in 0 .. 120 {
		s.step()
		v = (v + f32(-9.81) * dt) * f32(1)
	}
	assert read_f32(&s, e, ecs.body_id, 1) == v
}

struct StackResult {
mut:
	max_speed   f32
	max_overlap f32
	escaped     int
}

// 1200 ticks; the highest speed over the last 120 ticks, the largest overlap in the final state, and the number of
// circles that escaped the box.
fn run_stack(iterations u32) StackResult {
	cfg := Config{
		capacity:        256
		queue_capacity:  64
		record_capacity: 64
		iterations:      iterations
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	add_box(mut s)
	ids := build_stack(mut s, 200)
	mut res := StackResult{}
	for t in 0 .. 1200 {
		s.step()
		if t >= 1080 {
			for e in ids {
				vx := read_f32(&s, e, ecs.body_id, 0)
				vy := read_f32(&s, e, ecs.body_id, 1)
				sp := math.sqrtf(vx * vx + vy * vy)
				if sp > res.max_speed {
					res.max_speed = sp
				}
			}
		}
	}
	for i, e in ids {
		x := read_f32(&s, e, ecs.transform_id, 0)
		y := read_f32(&s, e, ecs.transform_id, 1)
		ri := read_f32(&s, e, ecs.collider_id, 0)
		if x - ri < -2.02 || x + ri > 2.02 || y - ri < -0.02 || y + ri > 6.02 {
			res.escaped++
		}
		for j in i + 1 .. ids.len {
			ej := ids[j]
			dx := read_f32(&s, ej, ecs.transform_id, 0) - x
			dy := read_f32(&s, ej, ecs.transform_id, 1) - y
			ov := ri + read_f32(&s, ej, ecs.collider_id, 0) - math.sqrtf(dx * dx + dy * dy)
			if ov > res.max_overlap {
				res.max_overlap = ov
			}
		}
	}
	return res
}

fn stack_ok(r StackResult) bool {
	return r.max_speed <= 0.05 && r.max_overlap <= 0.02 && r.escaped == 0
}

fn test_stack_settles() {
	mut r := run_stack(4)
	if !stack_ok(r) {
		eprintln('iterations 4: max_speed=${r.max_speed} max_overlap=${r.max_overlap} escaped=${r.escaped}; trying 8')
		r = run_stack(8)
	}
	eprintln('stack result: max_speed=${r.max_speed} max_overlap=${r.max_overlap} escaped=${r.escaped}')
	assert stack_ok(r)
}

// Same scene, 300 ticks; the scalar and AVX2 state hashes must be bit-equal. AVX2 is not compiled under tcc: skipped.
fn run_scene_hash(simd kernels.Simd, ticks int) u64 {
	cfg := Config{
		capacity:        256
		queue_capacity:  64
		record_capacity: 64
		simd:            simd
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	add_box(mut s)
	build_stack(mut s, 200)
	for _ in 0 .. ticks {
		s.step()
	}
	return s.state_hash()
}

fn test_scalar_equals_avx2_300_ticks() {
	if !kernels.has_avx2() {
		eprintln('skipped: no AVX2 (tcc or CPU without support)')
		return
	}
	assert run_scene_hash(.scalar, 300) == run_scene_hash(.avx2, 300)
}

fn test_same_seed_same_hash() {
	assert run_scene_hash(.auto, 300) == run_scene_hash(.auto, 300)
}

// 10 overlapping circles, contact_capacity 4: the contacts that do not fit are dropped and counted; the state hash is
// the same in both runs.
fn overflow_run() (u64, u32) {
	cfg := Config{
		capacity:         16
		queue_capacity:   64
		record_capacity:  64
		contact_capacity: 4
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	for i in 0 .. 10 {
		add_disc(mut s, f32(i) * 0.05, 0, 0.1, 0)
	}
	s.step()
	return s.state_hash(), s.physics_stats().dropped_contacts
}

fn test_contact_overflow_counted() {
	h1, d1 := overflow_run()
	h2, _ := overflow_run()
	assert d1 > 0
	assert h1 == h2
}

fn test_static_overflow_counted() {
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
		static_capacity: 2
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	add_wall(mut s, 0, 0, 1, 1)
	add_wall(mut s, 5, 0, 1, 1)
	add_wall(mut s, 10, 0, 1, 1)
	s.step()
	assert s.physics_stats().dropped_statics == 1
}

fn test_zero_radius_world() {
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	for i in 0 .. 3 {
		add_disc(mut s, f32(i), 0, 0, 0)
	}
	s.step()
	st := s.physics_stats()
	assert st.contacts == 0
	assert st.cell_size == 0
	assert st.dynamic == 3
}

fn test_despawn_mid_run() {
	cfg := Config{
		capacity:        64
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	ids := build_stack(mut s, 10)
	for t in 0 .. 120 {
		if t == 60 {
			for i in 0 .. 5 {
				s.world.despawn(ids[i])
			}
		}
		s.step()
	}
	assert s.physics_stats().dynamic == 5
}

// The tick 1000 hash of the pre-M5 (83b2a61) M2 scenario: tests/scenarios/m2_agent.jsonl, id 12.
fn test_m2_hash_unchanged() {
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	e0 := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e0, ecs.transform_id)
	s.world.add_component(e0, ecs.body_id)
	set_f32(mut s, e0, ecs.body_id, 0, 1)
	set_f32(mut s, e0, ecs.body_id, 1, 0.5)
	e1 := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e1, ecs.transform_id)
	set_f32(mut s, e1, ecs.transform_id, 0, 10)
	set_f32(mut s, e1, ecs.transform_id, 1, 10)
	e2 := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e2, ecs.transform_id)
	s.world.add_component(e2, ecs.body_id)
	set_f32(mut s, e2, ecs.body_id, 0, -2)
	for _ in 0 .. 1000 {
		s.step()
	}
	s.world.despawn(e2)
	assert s.state_hash() == u64(0x295ef060ea709c48)
}

// A recording started mid-run must give the live hash when replayed in a fresh Sim (R12).
fn test_recording_started_mid_run_replays_to_live_hash() {
	reg := ecs.core_registry() or { panic(err) }
	path := os.join_path(os.temp_dir(), 'vcore_sim_warm_mid_run.vcrc')
	defer { os.rm(path) or {} }
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer { memory.release(region) }
	add_wall(mut s, 0, -0.5, 2, 0.5)
	for i in 0 .. 6 {
		add_disc(mut s, 0, 0.1 + f32(i) * 0.2, 0.1, 0.2)
	}
	for _ in 0 .. 60 {
		s.step()
	}
	s.start_recording()
	for _ in 0 .. 10 {
		s.step()
	}
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	s.recorder.stop()
	rec := cmd.load_recording(path) or { panic(err) }
	r := replay(rec, &reg) or { panic(err) }
	assert r.end_tick == s.tick()
	assert r.hash == s.state_hash()
}
