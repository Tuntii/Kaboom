module sim

import os
import ecs
import cmd
import memory
import math

fn replay_test_path(name string) string {
	return os.join_path(os.temp_dir(), 'vcore_sim_${name}.vcrc')
}

// Live scenario: 10 entities, Transform/Body, 500 steps, 3 set_field + 1 despawn, 500 steps.
// Writes the record to a file and returns the live hash at the moment recording stopped.
fn record_live_scenario(path string, reg &ecs.Registry) u64 {
	cfg := Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 4096
	}
	need := cfg.bytes_needed(reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut s := Sim.new(mut a, reg, cfg) or { panic('Sim.new none') }

	s.start_recording()
	for _ in 0 .. 10 {
		s.push(cmd.Command{
			kind:   .spawn
			source: .agent
		})
	}
	_ = s.flush()
	for i in 0 .. 10 {
		e := ecs.make_entity(u32(i), 0)
		assert s.world.is_alive(e)
		s.push(cmd.Command{
			kind:   .add_component
			source: .agent
			comp:   ecs.transform_id
			entity: e
		})
		s.push(cmd.Command{
			kind:   .add_component
			source: .agent
			comp:   ecs.body_id
			entity: e
		})
		s.push(cmd.Command{
			kind:   .set_field
			source: .agent
			comp:   ecs.body_id
			field:  0
			entity: e
			value:  u64(math.f32_bits(f32(1.0)))
		})
	}
	_ = s.flush()
	for _ in 0 .. 500 {
		s.step()
	}
	// A spawn at a non-zero tick: the divergence check of the recorded id is also tested there.
	s.push(cmd.Command{
		kind:   .spawn
		source: .agent
	})
	s.push(cmd.Command{
		kind:   .set_field
		source: .agent
		comp:   ecs.body_id
		field:  1
		entity: ecs.make_entity(2, 0)
		value:  u64(math.f32_bits(f32(-0.5)))
	})
	s.push(cmd.Command{
		kind:   .set_field
		source: .agent
		comp:   ecs.body_id
		field:  0
		entity: ecs.make_entity(4, 0)
		value:  u64(math.f32_bits(f32(2.5)))
	})
	s.push(cmd.Command{
		kind:   .set_field
		source: .agent
		comp:   ecs.transform_id
		field:  0
		entity: ecs.make_entity(6, 0)
		value:  u64(math.f32_bits(f32(7.0)))
	})
	s.push(cmd.Command{
		kind:   .despawn
		source: .agent
		entity: ecs.make_entity(8, 0)
	})
	for _ in 0 .. 500 {
		s.step()
	}
	s.recorder.stop()
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	return s.state_hash()
}

// Replays the record and returns the error message; an empty string if successful.
fn replay_error(rec cmd.Recording, reg &ecs.Registry) string {
	_ = replay(rec, reg) or { return err.msg() }
	return ''
}

// Builds a copy in which the entity field of the input at the given index is changed.
fn with_entity(rec cmd.Recording, idx int, e ecs.EntityID) cmd.Recording {
	mut entries := rec.entries.clone()
	mut c := entries[idx].cmd
	c.entity = e
	entries[idx] = cmd.RecordEntry{
		tick: entries[idx].tick
		cmd:  c
	}
	return cmd.Recording{
		capacity: rec.capacity
		end_tick: rec.end_tick
		entries:  entries
	}
}

fn test_record_replay_twice_bit_identical() {
	reg := ecs.core_registry() or { panic(err) }
	path := replay_test_path('bit_identical')
	defer {
		os.rm(path) or {}
	}
	live := record_live_scenario(path, &reg)
	rec := cmd.load_recording(path) or { panic(err) }
	assert rec.end_tick == 1000
	a := replay(rec, &reg) or { panic(err) }
	b := replay(rec, &reg) or { panic(err) }
	assert a.hash == live && b.hash == live && a.end_tick == 1000
}

fn test_replay_detects_divergence() {
	reg := ecs.core_registry() or { panic(err) }
	path := replay_test_path('divergence')
	defer {
		os.rm(path) or {}
	}
	record_live_scenario(path, &reg)
	rec := cmd.load_recording(path) or { panic(err) }

	// set_field on an entity that does not exist: the error must name the tick of the first set_field.
	mut first_set := -1
	for i, e in rec.entries {
		if e.cmd.kind == .set_field {
			first_set = i
			break
		}
	}
	assert first_set >= 0
	bad_set := with_entity(rec, first_set, ecs.make_entity(9999, 0))
	assert replay_error(bad_set, &reg).starts_with('replay diverged: tick ${rec.entries[first_set].tick} entry ${first_set} ')

	// Error if the id the spawn will produce differs: the first spawn at tick 0.
	bad_spawn := with_entity(rec, 0, ecs.make_entity(9999, 0))
	assert replay_error(bad_spawn, &reg).starts_with('replay diverged: tick 0 entry 0 ')
}

// Divergence at a non-zero tick: the error message must name tick 500, for the first set_field and the spawn.
fn test_replay_divergence_reports_nonzero_tick() {
	reg := ecs.core_registry() or { panic(err) }
	path := replay_test_path('divergence_500')
	defer {
		os.rm(path) or {}
	}
	record_live_scenario(path, &reg)
	rec := cmd.load_recording(path) or { panic(err) }

	mut set_idx := -1
	mut spawn_idx := -1
	for i, e in rec.entries {
		if e.tick == 500 && e.cmd.kind == .set_field && set_idx < 0 {
			set_idx = i
		}
		if e.tick == 500 && e.cmd.kind == .spawn && spawn_idx < 0 {
			spawn_idx = i
		}
	}
	assert set_idx >= 0 && spawn_idx >= 0

	bad_set := with_entity(rec, set_idx, ecs.make_entity(9999, 0))
	assert replay_error(bad_set, &reg).starts_with('replay diverged: tick 500 ')

	bad_spawn := with_entity(rec, spawn_idx, ecs.make_entity(9999, 0))
	assert replay_error(bad_spawn, &reg).starts_with('replay diverged: tick 500 ')
}

// A record too large to have its capacity allocated: the region cannot be allocated, an error is returned, no panic.
fn test_replay_reservation_failure_returns_error() {
	reg := ecs.core_registry() or { panic(err) }
	rec := cmd.Recording{
		capacity: 0xFFFF_FFF0
		end_tick: 1
		entries:  [
			cmd.RecordEntry{
				tick: 0
				cmd:  cmd.Command{
					kind:   .spawn
					source: .agent
				}
			},
		]
	}
	msg := replay_error(rec, &reg)
	assert msg.starts_with('replay setup failed: ')
}

fn test_replay_rejects_non_monotonic_ticks() {
	reg := ecs.core_registry() or { panic(err) }
	rec := cmd.Recording{
		capacity: 64
		end_tick: 10
		entries:  [
			cmd.RecordEntry{
				tick: 5
				cmd:  cmd.Command{
					kind:   .spawn
					source: .agent
				}
			},
			cmd.RecordEntry{
				tick: 3
				cmd:  cmd.Command{
					kind:   .spawn
					source: .agent
				}
			},
		]
	}
	assert replay_error(rec, &reg) == 'replay diverged: tick 3: record order is not monotonic (previous tick 5)'
}

fn test_replay_rejects_end_tick_before_last_entry() {
	reg := ecs.core_registry() or { panic(err) }
	rec := cmd.Recording{
		capacity: 64
		end_tick: 4
		entries:  [
			cmd.RecordEntry{
				tick: 5
				cmd:  cmd.Command{
					kind:   .spawn
					source: .agent
				}
			},
		]
	}
	assert replay_error(rec, &reg) == 'replay diverged: tick 4: end is before the last input (tick 5)'
}

fn new_replay_sim(reg &ecs.Registry, cfg Config) (Sim, &u8) {
	need := cfg.bytes_needed(reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	s := Sim.new(mut a, reg, cfg) or { panic('Sim.new none') }
	return s, region
}

// World snapshot: a world with gaps, a retired slot and generation > 0 restores with the same hash and next id.
fn test_snapshot_restore_matches_hash_and_next_id() {
	reg := ecs.core_registry() or { panic('registry failed') }
	cfg := Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	}
	need := cfg.bytes_needed(&reg)
	region_a := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region_a) }
	mut a := memory.LinearArena.new(region_a, need)
	mut src := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	region_b := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region_b) }
	mut b := memory.LinearArena.new(region_b, need)
	mut dst := Sim.new(mut b, &reg, cfg) or { panic('Sim.new none') }

	for _ in 0 .. 3 {
		e := src.world.spawn() or { panic('spawn none') }
		assert src.world.despawn(e)
	}
	mut es := []ecs.EntityID{}
	for _ in 0 .. 5 {
		es << src.world.spawn() or { panic('spawn none') }
	}
	for e in es {
		_ = src.world.add_component(e, ecs.transform_id)
		_ = src.world.add_component(e, ecs.body_id)
		_ = src.world.set_field(e, ecs.body_id, 0, u64(math.f32_bits(f32(e.index()) + 0.5)))
	}
	assert src.world.despawn(es[1])
	assert src.world.despawn(es[3])
	for _ in 0 .. 25 {
		src.step()
	}
	dst.world.restore(src.world.snapshot()) or { panic(err) }
	dst.set_tick(src.tick())
	assert dst.state_hash() == src.state_hash()
	for _ in 0 .. 10 {
		src.step()
		dst.step()
	}
	assert dst.state_hash() == src.state_hash()
	ea := src.world.spawn() or { panic('spawn none') }
	eb := dst.world.spawn() or { panic('spawn none') }
	assert ea == eb
	assert dst.state_hash() == src.state_hash()
}

// A version 1 record (empty world, tick 0, no snapshot) is still replayed and gives the same hash as the live state.
fn test_v1_recording_still_replays() {
	reg := ecs.core_registry() or { panic('registry failed') }
	e := ecs.make_entity(0, 0)
	value := u64(math.f32_bits(f32(2.5)))
	rec := cmd.Recording{
		capacity:   16
		start_tick: 0
		end_tick:   4
		snapshot:   []u8{}
		entries:    [
			cmd.RecordEntry{
				tick: 0
				cmd:  cmd.Command{ kind: .spawn, source: .agent, entity: e }
			},
			cmd.RecordEntry{
				tick: 0
				cmd:  cmd.Command{ kind: .add_component, source: .agent, entity: e, comp: ecs.transform_id }
			},
			cmd.RecordEntry{
				tick: 1
				cmd:  cmd.Command{ kind: .set_field, source: .agent, entity: e, comp: ecs.transform_id, field: 0, value: value }
			},
		]
	}
	res := replay(rec, &reg) or { panic(err) }
	mut live, region := new_replay_sim(&reg, Config{ capacity: 16, queue_capacity: 64, record_capacity: 64 })
	defer { memory.release(region) }
	_ = cmd.apply(mut live.world, rec.entries[0].cmd)
	_ = cmd.apply(mut live.world, rec.entries[1].cmd)
	live.step()
	_ = cmd.apply(mut live.world, rec.entries[2].cmd)
	for _ in 0 .. 3 {
		live.step()
	}
	assert res.end_tick == 4
	assert res.hash == live.state_hash()
}

// A slot in the free list with generation 0xFFFF: the snapshot is restored; the hash and next id are the same.
fn test_snapshot_restore_with_free_slot_at_max_generation() {
	reg := ecs.core_registry() or { panic('registry failed') }
	cfg := Config{
		capacity:        8
		queue_capacity:  64
		record_capacity: 64
	}
	mut src, rs := new_replay_sim(&reg, cfg)
	defer { memory.release(rs) }
	mut dst, rd := new_replay_sim(&reg, cfg)
	defer { memory.release(rd) }
	for _ in 0 .. 0xFFFF {
		e := src.world.spawn() or { panic('spawn none') }
		assert src.world.despawn(e)
	}
	src.step()
	dst.world.restore(src.world.snapshot()) or { panic(err) }
	dst.set_tick(src.tick())
	assert dst.state_hash() == src.state_hash()
	ea := src.world.spawn() or { panic('spawn none') }
	eb := dst.world.spawn() or { panic('spawn none') }
	assert ea == ecs.make_entity(0, 0xFFFF)
	assert ea == eb
	assert dst.state_hash() == src.state_hash()
}

// An open record is discarded when the Sim is shut down.
fn test_free_drops_open_recording() {
	reg := ecs.core_registry() or { panic('registry failed') }
	mut s, r := new_replay_sim(&reg, Config{ capacity: 8, queue_capacity: 8, record_capacity: 8 })
	defer { memory.release(r) }
	s.start_recording()
	assert s.recorder.is_active()
	s.free()
	assert !s.recorder.is_active()
}

fn push_set(mut s Sim, e ecs.EntityID, comp u16, field u16, v f32) {
	s.push(cmd.Command{
		kind:   .set_field
		source: .agent
		comp:   comp
		field:  field
		entity: e
		value:  u64(math.f32_bits(v))
	})
}

fn push_add(mut s Sim, e ecs.EntityID, comp u16) {
	s.push(cmd.Command{
		kind:   .add_component
		source: .agent
		comp:   comp
		entity: e
	})
}

// Physics scene: 20 discs + ground, 200 steps, then agent set_field (velocity, acceleration, mass), 200 steps; the
// replay hash is the same as the live one.
fn test_replay_with_physics() {
	reg := ecs.core_registry() or { panic(err) }
	path := replay_test_path('physics')
	defer {
		os.rm(path) or {}
	}
	cfg := Config{
		capacity:        64
		queue_capacity:  512
		record_capacity: 4096
	}
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	s.start_recording()
	for _ in 0 .. 21 {
		s.push(cmd.Command{
			kind:   .spawn
			source: .agent
		})
	}
	_ = s.flush()
	// Discs 0..19 (3 columns, stacked on top of each other), 20 ground.
	for i in 0 .. 20 {
		e := ecs.make_entity(u32(i), 0)
		for c in [ecs.transform_id, ecs.body_id, ecs.collider_id, ecs.dynamics_id] {
			push_add(mut s, e, c)
		}
		push_set(mut s, e, ecs.transform_id, 0, f32(i % 3) * f32(0.25) - f32(0.25))
		push_set(mut s, e, ecs.transform_id, 1, f32(0.3) + f32(i) * f32(0.2))
		push_set(mut s, e, ecs.collider_id, 0, 0.12)
		push_set(mut s, e, ecs.collider_id, 1, 0.3)
		push_set(mut s, e, ecs.dynamics_id, 1, -9.81)
	}
	floor := ecs.make_entity(20, 0)
	push_add(mut s, floor, ecs.transform_id)
	push_add(mut s, floor, ecs.wall_id)
	push_set(mut s, floor, ecs.transform_id, 1, -0.5)
	push_set(mut s, floor, ecs.wall_id, 0, 5)
	push_set(mut s, floor, ecs.wall_id, 1, 0.5)
	_ = s.flush()
	for _ in 0 .. 200 {
		s.step()
	}
	push_set(mut s, ecs.make_entity(3, 0), ecs.body_id, 0, 3)
	push_set(mut s, ecs.make_entity(5, 0), ecs.dynamics_id, 1, 4)
	push_set(mut s, ecs.make_entity(7, 0), ecs.dynamics_id, 2, 5)
	for _ in 0 .. 200 {
		s.step()
	}
	assert s.physics_stats().contacts > 0
	s.recorder.stop()
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	live := s.state_hash()
	rec := cmd.load_recording(path) or { panic(err) }
	r := replay(rec, &reg) or { panic(err) }
	assert r.hash == live && r.end_tick == 400
}

// A recording that overflowed is saved up to the overflow tick and replays to the live state at the start of that tick.
fn test_truncated_recording_replays_to_overflow_tick() {
	reg := ecs.core_registry() or { panic(err) }
	path := replay_test_path('truncated')
	defer {
		os.rm(path) or {}
	}
	cfg := Config{
		capacity:        64
		queue_capacity:  64
		record_capacity: 64
	}
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }

	// hashes[t] is the live hash at the start of tick t, before any command of that tick is applied.
	mut hashes := []u64{len: 20}
	s.start_recording()
	for t in 0 .. 20 {
		hashes[t] = s.state_hash()
		if t == 0 {
			for _ in 0 .. 10 {
				s.push(cmd.Command{
					kind:   .spawn
					source: .agent
				})
			}
			for i in 0 .. 10 {
				s.push(cmd.Command{
					kind:   .add_component
					source: .agent
					comp:   ecs.transform_id
					entity: ecs.make_entity(u32(i), 0)
				})
			}
		} else {
			for i in 0 .. 10 {
				push_set(mut s, ecs.make_entity(u32(i), 0), ecs.transform_id, 0, f32(t * 10 + i))
			}
		}
		s.step()
	}
	overflow_tick := s.recorder.save_truncated(path, cfg.capacity, s.tick()) or { panic(err) }
	s.recorder.stop()
	assert overflow_tick > 0 && overflow_tick < 20
	rec := cmd.load_recording(path) or { panic(err) }
	assert rec.end_tick == overflow_tick
	r := replay(rec, &reg) or { panic(err) }
	assert r.end_tick == overflow_tick
	assert r.hash == hashes[int(overflow_tick)]
}
