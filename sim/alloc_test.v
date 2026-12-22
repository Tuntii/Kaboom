module sim

import ecs
import cmd
import math
import memory
import vscript

// Allocates memory for the test and sets up a Sim; the region is released by the caller.
fn open_sim(cfg Config) (Sim, &u8) {
	reg := ecs.core_registry() or { panic(err) }
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	return s, region
}

// Proves that the tick path makes zero heap allocations when run with -d track_heap.
fn test_tick_has_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	// Does the hook really count?
	x := 'is it alive'.repeat(3)
	before0 := memory.heap_alloc_count()
	_ = x + '!'
	assert memory.heap_alloc_count() > before0

	cfg := Config{
		capacity:        1024
		queue_capacity:  1024
		record_capacity: 200_000
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	for _ in 0 .. 1000 {
		e := s.world.spawn() or { panic('spawn none') }
		s.world.add_component(e, ecs.transform_id)
		s.world.add_component(e, ecs.body_id)
	}
	s.start_recording()
	before := memory.heap_alloc_count()
	for _ in 0 .. 100 {
		for i in 0 .. 1000 {
			s.push(cmd.Command{
				kind:   .set_field
				source: .agent
				comp:   ecs.body_id
				field:  0
				entity: ecs.make_entity(u32(i), 0)
				value:  0
			})
		}
		s.step()
	}
	assert memory.heap_alloc_count() == before
	// The history must really capture; otherwise the zero-allocation proof does not cover the history.
	assert s.history.undo_len() > 0

	// Structural commands (add, remove, despawn, spawn) are also written to history; they must make no allocations in the
	// measured ticks.
	e0 := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(e0, ecs.body_id) == .ok
	mut e1 := s.world.spawn() or { panic('spawn none') }
	before2 := memory.heap_alloc_count()
	for _ in 0 .. 100 {
		s.push(cmd.Command{ kind: .add_component, source: .agent, comp: ecs.transform_id, entity: e1 })
		s.push(cmd.Command{ kind: .remove_component, source: .agent, comp: ecs.body_id, entity: e0 })
		s.push(cmd.Command{ kind: .add_component, source: .agent, comp: ecs.body_id, entity: e0 })
		s.push(cmd.Command{ kind: .despawn, source: .agent, entity: e1 })
		s.push(cmd.Command{ kind: .spawn, source: .agent })
		s.step()
		// Every structural command must really be applied; otherwise the test passes for nothing.
		assert s.queue.result(0).status == .ok && s.queue.result(1).status == .ok
		assert s.queue.result(2).status == .ok && s.queue.result(3).status == .ok
		// The last command (spawn) makes the returned new id the e1 of the next tick.
		e1 = s.queue.result(4).entity
	}
	assert memory.heap_alloc_count() == before2
}

// A physics step (100 circles + walls) must run without allocations.
fn test_physics_step_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	cfg := Config{
		capacity:        256
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	// Its own scene: 100 circles (Transform+Body+Collider+Dynamics) and four walls.
	for i in 0 .. 100 {
		e := s.world.spawn() or { panic('spawn none') }
		s.world.add_component(e, ecs.transform_id)
		s.world.add_component(e, ecs.body_id)
		s.world.add_component(e, ecs.collider_id)
		s.world.add_component(e, ecs.dynamics_id)
		s.world.set_field(e, ecs.transform_id, 0, u64(math.f32_bits(f32(i % 10) * 0.3 - 1.5)))
		s.world.set_field(e, ecs.transform_id, 1, u64(math.f32_bits(f32(i / 10) * 0.3 + 0.2)))
		s.world.set_field(e, ecs.collider_id, 0, u64(math.f32_bits(f32(0.1))))
		s.world.set_field(e, ecs.dynamics_id, 1, u64(math.f32_bits(f32(-9.81))))
	}
	for w in 0 .. 4 {
		e := s.world.spawn() or { panic('spawn none') }
		s.world.add_component(e, ecs.transform_id)
		s.world.add_component(e, ecs.wall_id)
		s.world.set_field(e, ecs.transform_id, 0, u64(math.f32_bits(f32(w) * 2 - 3)))
		s.world.set_field(e, ecs.transform_id, 1, u64(math.f32_bits(f32(w % 2) * 6 - 1)))
		s.world.set_field(e, ecs.wall_id, 0, u64(math.f32_bits(f32(0.5))))
		s.world.set_field(e, ecs.wall_id, 1, u64(math.f32_bits(f32(4))))
	}
	before := memory.heap_alloc_count()
	for _ in 0 .. 120 {
		s.step()
	}
	assert memory.heap_alloc_count() == before
}

// With a script that carries all three events loaded, the physics + spawn + record tick path must make no allocations.
fn test_scripted_step_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	cfg := Config{
		capacity:        512
		queue_capacity:  4096
		record_capacity: 1_048_576
		error_ring:      16
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	for i in 0 .. 100 {
		e := s.world.spawn() or { panic('spawn none') }
		for c in [ecs.transform_id, ecs.body_id, ecs.collider_id, ecs.dynamics_id, ecs.sprite_id] {
			s.world.add_component(e, c)
		}
		s.world.set_field(e, ecs.transform_id, 0, u64(math.f32_bits(f32(i % 10) * 0.15 - 0.75)))
		s.world.set_field(e, ecs.transform_id, 1, u64(math.f32_bits(f32(i / 10) * 0.15 + 0.1)))
		s.world.set_field(e, ecs.collider_id, 0, u64(math.f32_bits(f32(0.1))))
		s.world.set_field(e, ecs.dynamics_id, 1, u64(math.f32_bits(f32(-9.81))))
	}
	fl := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(fl, ecs.transform_id)
	s.world.add_component(fl, ecs.wall_id)
	s.world.set_field(fl, ecs.transform_id, 1, u64(math.f32_bits(f32(-0.5))))
	s.world.set_field(fl, ecs.wall_id, 0, u64(math.f32_bits(f32(5))))
	s.world.set_field(fl, ecs.wall_id, 1, u64(math.f32_bits(f32(0.5))))
	reg := ecs.core_registry() or { panic(err) }
	src := '@event on_spawn(e) {\n\tlog(e)\n\tadd(e, Sprite)\n}\n' +
		'@event on_collision(a, b) with Sprite {\n\ta.Sprite.r = a.Sprite.r + 1\n}\n' +
		'@event on_tick(e) with Sprite, Body {\n\te.Sprite.g = 1 / (e.Sprite.b - e.Sprite.b + 1)\n\tif e.Sprite.r > 50 {\n\t\tx := e.Sprite.r + true\n\t}\n}\n'
	res := vscript.compile('all', src, &reg)
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script('all', ch) or { panic(err) }
	s.start_recording()
	before := memory.heap_alloc_count()
	for _ in 0 .. 200 {
		s.push(cmd.Command{ kind: .spawn, source: .agent })
		s.step()
	}
	assert memory.heap_alloc_count() == before
	assert s.physics_stats().contacts > 0
	assert s.recorder.len() > 0
	assert s.runtime_errors(0).len > 0
}

// unload and reloading under the same name free the old chunk's arrays; the script name of the ring record lives on.
fn test_unload_and_reload_free_chunk() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut s, region := open_sim(Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	})
	defer {
		s.free()
		memory.release(region)
	}
	reg := ecs.core_registry() or { panic(err) }
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.sprite_id)
	src := '@event on_tick(e) with Sprite {\n\tlog(e.Sprite.r)\n}\n'
	r1 := vscript.compile('a', src, &reg)
	s.load_script('a', r1.chunk or { panic('compile') }) or { panic(err) }
	s.step()
	r2 := vscript.compile('a', src, &reg)
	ch2 := r2.chunk or { panic('compile') }
	live0 := memory.heap_live_count()
	s.load_script('a', ch2) or { panic(err) }
	assert memory.heap_live_count() < live0
	// Reloading the same chunk frees nothing.
	live1 := memory.heap_live_count()
	s.load_script('a', ch2) or { panic(err) }
	assert memory.heap_live_count() == live1
	s.step()
	assert s.unload_script('a')
	assert memory.heap_live_count() < live1
	errs := s.runtime_errors(0)
	assert errs.len == 2
	assert errs[0].script == 'a' && errs[1].script == 'a'
}

// The tick is also allocation-free in a world with a script component.
fn test_step_zero_allocs_with_script_component() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	cfg := Config{
		capacity:        1024
		queue_capacity:  1024
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	id := s.define_component('Health', [ecs.default_field('hp', .f32_)]) or { panic(err) }
	for _ in 0 .. 1000 {
		e := s.world.spawn() or { panic('spawn none') }
		assert s.world.add_component(e, ecs.transform_id) == .ok
		assert s.world.add_component(e, id) == .ok
	}
	before := memory.heap_alloc_count()
	for _ in 0 .. 100 {
		s.step()
	}
	assert memory.heap_alloc_count() == before
}

// 50 migrations (between two layouts): the V heap counter must stay constant.
fn test_repeated_migration_no_heap_growth() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	id := s.define_component('Health', [ecs.default_field('hp', .f32_), ecs.default_field('armor', .i32_)])!
	e := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(e, id) == .ok
	mut ra := s.reg.clone()
	mut rb := s.reg.clone()
	ra.redefine(id, [ecs.default_field('hp', .f32_), ecs.default_field('armor', .i32_)])!
	rb.redefine(id, [ecs.default_field('hp', .f32_), ecs.default_field('shield', .f32_), ecs.default_field('armor', .f32_)])!
	s.migrate_components(&rb)! // warm-up
	s.migrate_components(&ra)!
	before := memory.heap_live_count()
	for i in 0 .. 50 {
		if i % 2 == 0 {
			s.migrate_components(&rb)!
		} else {
			s.migrate_components(&ra)!
		}
	}
	after := memory.heap_live_count()
	assert after <= before + 16 && before <= after + 16
	ra.free()
	rb.free()
}

// Arena Task 1: the tick path with an Input entity and a script calling key() makes no allocations.
fn test_key_step_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut s, region := open_sim(Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 4096
		error_ring:      16
	})
	defer {
		s.free()
		memory.release(region)
	}
	iid := s.ensure_input() or { panic(err) }
	inp := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(inp, iid)
	spr := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(spr, ecs.sprite_id)
	res := vscript.compile('k', "@event on_tick(e) with Sprite {\n\tif key('left') && !key('up') {\n\t\te.Sprite.r = 1\n\t} else {\n\t\te.Sprite.r = 0\n\t}\n}\n", s.registry())
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script('k', ch) or { panic(err) }
	s.step()
	before := memory.heap_alloc_count()
	for i in 0 .. 200 {
		s.world.set_field(inp, iid, 0, u64(i % 2))
		s.step()
	}
	assert memory.heap_alloc_count() == before
	assert s.input_mask() <= 1
	assert s.runtime_errors(0).filter(it.kind == .error).len == 0
}

// Every tick: clone + despawn; the tick path (flush, note_spawns, on_spawn) must make no allocations.
fn test_clone_despawn_loop_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	cfg := Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 100_000
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	tpl := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(tpl, ecs.transform_id) == .ok
	assert s.world.add_component(tpl, ecs.sprite_id) == .ok
	// on_spawn destroys the entities: each tick a clone is born and dies.
	reg := s.registry()
	res := vscript.compile('cl', '@event on_spawn(e) with Sprite {\n\te.Transform.x = 1\n\tdespawn(e)\n}\n', reg)
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script('cl', ch) or { panic(err) }
	s.start_recording()
	// Warm-up: one-time allocations of the first ticks must not enter the measurement.
	for _ in 0 .. 5 {
		s.push(cmd.Command{ kind: .clone, source: .agent, entity: tpl })
		s.step()
	}
	before := memory.heap_alloc_count()
	for _ in 0 .. 500 {
		s.push(cmd.Command{ kind: .clone, source: .agent, entity: tpl })
		s.step()
	}
	assert memory.heap_alloc_count() == before
	// The loop really cloned: the template plus the last pending clone are alive (earlier ones were despawned in
	// on_spawn).
	assert s.world.entities().alive_count() == 2
}
