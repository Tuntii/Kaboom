module sim

import ecs
import cmd
import memory
import kernels
import physics
import time

#flag -ffp-contract=off

// Fixed step: 120 Hz. An f32 constant; no FMA and no f64.
pub const dt = f32(1.0) / f32(120.0)

pub struct Config {
pub:
	capacity        u32 = 100_000
	queue_capacity  u32 = 65_536
	record_capacity u32 = 1_048_576
	history_capacity u32 = 65_536
	history_groups   u32 = 4_096
	iterations       u32 = 4
	// 0 means 8 × capacity.
	contact_capacity u32
	static_capacity  u32 = 1024
	simd             kernels.Simd = .auto
	// Scripts (M6a): per-tick collision event buffer, instruction budget per handler call, error ring.
	// These buffers are not in bytes_needed: the first load_script allocates its own region (B2).
	event_capacity u32 = 65_536
	script_fuel    u32 = 10_000
	error_ring     u32 = 256
	// Arena for the script component stores (M6b); allocated at the first define_component, not in bytes_needed.
	script_component_bytes u64 = 64 * 1024 * 1024
}

fn (c Config) contact_cap() u32 {
	return if c.contact_capacity == 0 { 8 * c.capacity } else { c.contact_capacity }
}

// Upper bound: each allocation has at most 63 bytes of alignment gap; 64 bytes per allocation covers it.
pub fn (c Config) bytes_needed(reg &ecs.Registry) u64 {
	mut total := u64(0)
	mut allocs := u64(0)
	// EntityAllocator: generation u16, free list u32, alive bit array u64 words.
	words := (u64(c.capacity) + 63) / 64
	total += u64(c.capacity) * 6 + words * 8
	allocs += 3
	for id in u16(0) .. reg.static_count() {
		schema := reg.component(id) or { break }
		// Sparse and dense arrays are u32.
		total += u64(c.capacity) * 8
		allocs += 2
		for f in schema.fields {
			total += u64(c.capacity) * u64(f.typ.size())
			allocs++
		}
	}
	total += u64(c.queue_capacity) * (u64(sizeof(cmd.Command)) + u64(sizeof(cmd.ApplyResult)))
	allocs += 2
	total += u64(c.record_capacity) * u64(sizeof(cmd.RecordEntry))
	allocs++
	// History already includes its own allocation padding (11 allocations).
	total += cmd.History.bytes_needed(reg, c.history_capacity, c.history_groups)
	total += physics.Physics.bytes_needed(c.capacity, c.contact_cap(), c.static_capacity)
	return total + allocs * 64
}

// Sim takes all its memory from the parent arena; the tick path does not allocate.
pub struct Sim {
pub mut:
	world    ecs.World
	queue    cmd.CommandQueue
	recorder cmd.Recorder
	history  cmd.History
mut:
	// The field is named current_tick so it does not clash with the tick() method.
	current_tick u64
	// Field indices are resolved from the registry in Sim.new; they are not hard-coded.
	tr_x      u16
	tr_y      u16
	tr_prev_x u16
	tr_prev_y u16
	phys      physics.Physics
	iterations u32
	simd       kernels.Simd
	// The script runtime is set up with these settings at the first load_script; the registry validates field types.
	cfg        Config
	reg        ecs.Registry
	rt         ScriptRt
	// Script component arena (M6b): allocated at the first define, freed by free.
	comp_region &u8 = unsafe { nil }
	comp_arena  memory.LinearArena
	// Script phase duration (ns); filled for the last tick while script_timing is on.
	script_timing bool
	script_ns     u64
	// Barrier (queue application) duration (ns); filled for the last tick while flush_timing is on.
	flush_timing bool
	flush_ns     u64
}

// On error, the parent is rewound to where it started. none if the Transform or Body field is not in the registry.
pub fn Sim.new(mut parent memory.LinearArena, reg &ecs.Registry, cfg Config) ?Sim {
	tr := reg.component(ecs.transform_id) or { return none }
	tr_x := tr.field_index('x') or { return none }
	tr_y := tr.field_index('y') or { return none }
	tr_prev_x := tr.field_index('prev_x') or { return none }
	tr_prev_y := tr.field_index('prev_y') or { return none }
	m := parent.mark()
	world := ecs.World.new(mut parent, reg, cfg.capacity) or {
		parent.rewind(m)
		return none
	}
	queue := cmd.CommandQueue.new(mut parent, cfg.queue_capacity) or {
		parent.rewind(m)
		return none
	}
	recorder := cmd.Recorder.new(mut parent, cfg.record_capacity) or {
		parent.rewind(m)
		return none
	}
	history := cmd.History.new(mut parent, reg, cfg.history_capacity, cfg.history_groups) or {
		parent.rewind(m)
		return none
	}
	phys := physics.Physics.new(mut parent, reg, cfg.capacity, cfg.contact_cap(), cfg.static_capacity) or {
		parent.rewind(m)
		return none
	}
	mut my_reg := reg.clone()
	mut world2 := world
	mut comp_region := &u8(unsafe { nil })
	mut comp_arena := memory.LinearArena.new(unsafe { nil }, 0)
	if my_reg.static_count() < my_reg.count() {
		comp_region = memory.reserve(cfg.script_component_bytes) or {
			my_reg.free()
			parent.rewind(m)
			return none
		}
		comp_arena = memory.LinearArena.new(comp_region, cfg.script_component_bytes)
		for id in my_reg.static_count() .. my_reg.count() {
			schema := my_reg.component(id) or { break }
			mut types := field_types(schema.fields)
			world2.add_store(mut comp_arena, types) or {
				unsafe { types.free() }
				my_reg.free()
				world2.free()
				memory.release(comp_region)
				parent.rewind(m)
				return none
			}
			unsafe { types.free() }
		}
	}
	return Sim{
		comp_region: comp_region
		comp_arena:  comp_arena
		world:      world2
		queue:      queue
		recorder:   recorder
		history:    history
		tr_x:       tr_x
		tr_y:       tr_y
		tr_prev_x:  tr_prev_x
		tr_prev_y:  tr_prev_y
		phys:       phys
		iterations: cfg.iterations
		simd:       cfg.simd
		cfg:        cfg
		reg:        my_reg
	}
}

// Releases the engine's V heap allocations (world component array) and the script region; the remaining memory lives in
// the parent arena. Loaded chunks are not released (sim.reset moves them to the new engine). A second call does not
// release the region again.
pub fn (mut s Sim) free() {
	s.world.free()
	s.rt.release()
	s.reg.free()
	if s.comp_region != unsafe { nil } {
		memory.release(s.comp_region)
		s.comp_region = unsafe { nil }
		s.comp_arena = memory.LinearArena.new(unsafe { nil }, 0)
	}
	// The world snapshot of an open recording is released too; the server may close in the middle of a recording.
	s.recorder.stop()
}

// The engine's own registry (including script components); invalid after Sim.free.
pub fn (s &Sim) registry() &ecs.Registry {
	return &s.reg
}

pub fn (mut s Sim) push(c cmd.Command) cmd.PushResult {
	return s.queue.push(c)
}

// Applies the queue with the current tick number. Applied spawns are collected for on_spawn (P8: since the previous
// step's script phase); since the script runtime is set up at the first load_script, spawns from flushes before it are
// not collected (B2).
pub fn (mut s Sim) flush() u32 {
	rej0 := s.queue.script_rejected()
	ok := s.queue.flush(mut s.world, s.current_tick, mut s.recorder, mut s.history)
	if (ok > 0 || s.queue.script_rejected() != rej0) && s.rt.ready() {
		s.note_spawns()
	}
	return ok
}

// Order (spec §7): commands, prev_* writes, physics (+ collision events), scripts, tick++.
pub fn (mut s Sim) step() {
	t1 := if s.flush_timing { time.sys_mono_now() } else { u64(0) }
	s.flush()
	if s.flush_timing {
		s.flush_ns = time.sys_mono_now() - t1
	}
	scripted := s.rt.scripts.len > 0
	nsp := if scripted && s.rt.has_spawn { s.sorted_spawns() } else { u32(0) }
	tr := s.world.store(ecs.transform_id)
	x := tr.column_f32(s.tr_x)
	y := tr.column_f32(s.tr_y)
	px := tr.column_f32(s.tr_prev_x)
	py := tr.column_f32(s.tr_prev_y)
	for row in 0 .. tr.len() {
		unsafe {
			px[row] = x[row]
			py[row] = y[row]
		}
	}
	s.phys.step(mut s.world, s.simd, s.iterations, dt)
	if scripted {
		// If no script has on_collision, event generation is skipped (the M5 benchmark does not change).
		nev := if s.rt.has_coll {
			s.phys.collision_events(s.rt.events, s.rt.scratch, s.rt.ev_cap)
		} else {
			u32(0)
		}
		t0 := if s.script_timing { time.sys_mono_now() } else { u64(0) }
		s.run_scripts(nsp, nev)
		if s.script_timing {
			s.script_ns = time.sys_mono_now() - t0
		}
	}
	// Reset on every step whether or not there is a script: a later-loaded on_spawn does not see old spawns.
	s.rt.sp_n = 0
	s.current_tick++
}

// Turns the phase timer on/off (benchmark); when off it has no cost.
pub fn (mut s Sim) set_physics_timing(on bool) {
	s.phys.timing = on
}

// Turns the script phase timer on/off (benchmark); when off it costs one branch.
pub fn (mut s Sim) set_script_timing(on bool) {
	s.script_timing = on
}

// Script phase duration (ns) of the last tick; while set_script_timing is on.
pub fn (s &Sim) script_phase_ns() u64 {
	return s.script_ns
}

// Turns the barrier timer on/off (benchmark); when off it costs one branch.
pub fn (mut s Sim) set_flush_timing(on bool) {
	s.flush_timing = on
}

// Barrier (queue application) duration (ns) of the last tick; while set_flush_timing is on.
pub fn (s &Sim) flush_phase_ns() u64 {
	return s.flush_ns
}

// Phase durations of the last tick (while set_physics_timing is on).
pub fn (s &Sim) physics_timings() physics.Timings {
	return s.phys.timings
}

// Physics counters of the last tick.
pub fn (s &Sim) physics_stats() physics.Stats {
	return s.phys.stats()
}

pub fn (s &Sim) tick() u64 {
	return s.current_tick
}

// Replay: moves the Sim to the recording's start tick. Not used on the tick path.
pub fn (mut s Sim) set_tick(t u64) {
	s.current_tick = t
}

// Starts a recording with the current world's snapshot and tick (D2: works in any world). Allocates; not on the tick path.
pub fn (mut s Sim) start_recording() {
	s.phys.clear_warm()
	s.recorder.start(s.world.snapshot(), s.current_tick)
}

pub fn (s &Sim) state_hash() u64 {
	return state_hash(&s.world, s.current_tick)
}

fn field_types(fields []ecs.FieldSchema) []ecs.FieldType {
	return fields.map(it.typ)
}

// Used bytes of the script component arena; 0 if nothing is defined.
pub fn (s &Sim) script_component_bytes_used() u64 {
	return s.comp_arena.used()
}

// Applies a layout change to the script components (proposed: changed fields and new components at the end) (outside
// the tick). If a recording is open, code 4. Fitting into the new region is tried beforehand: if it does not fit, code
// 2 and nothing (including the queue) changes. Then the pending commands are applied, because they carry the old
// (comp, field) indices, and all script stores (including new ones) are set up in the new region. On success the
// history is cleared.
// The FieldRef tables of loaded scripts are not refreshed here; the caller recompiles them against proposed (Task 3).
pub fn (mut s Sim) migrate_components(proposed &ecs.Registry) ! {
	if s.recorder.is_active() {
		return error_with_code('component layout cannot change while a recording is open', err_record_active)
	}
	if s.comp_region == unsafe { nil } {
		return error('no script component to migrate')
	}
	region := memory.reserve(s.cfg.script_component_bytes) or {
		return error_with_code('could not allocate ${s.cfg.script_component_bytes} bytes for the script component arena', err_component_budget)
	}
	mut arena := memory.LinearArena.new(region, s.cfg.script_component_bytes)
	m0 := arena.mark()
	if !s.world.script_stores_fit(proposed, mut arena) {
		memory.release(region)
		return error_with_code('component migration does not fit in the script arena', err_component_budget)
	}
	arena.rewind(m0)
	s.flush()
	s.world.migrate_script_stores(&s.reg, proposed, mut arena) or {
		memory.release(region)
		return error_with_code('component migration does not fit in the script arena: ${err.msg()}', err_component_budget)
	}
	memory.release(s.comp_region)
	s.comp_region = region
	s.comp_arena = arena
	// Cloned first, then the old registry is released: safe even when proposed is &s.reg.
	nreg := proposed.clone()
	s.reg.free()
	s.reg = nreg
	s.history.clear()
}

// Defines a component at runtime and opens its store from the arena (outside the tick). Re-defining with the same
// layout returns the existing id; a conflict with a different layout or a static name is code 3, exceeding the arena
// or the component limit is code 2.
pub fn (mut s Sim) define_component(name string, fields []ecs.FieldSchema) !u16 {
	if id := s.reg.find(name) {
		old := s.reg.component(id) or { return error('could not read component: ${name}') }
		if old.script && ecs.same_layout(old, ecs.ComponentSchema{ name: name, fields: fields }) {
			return id
		}
		return error_with_code('component ${name} is already defined with a different layout', err_component_conflict)
	}
	if s.comp_region == unsafe { nil } {
		s.comp_region = memory.reserve(s.cfg.script_component_bytes) or {
			return error_with_code('could not allocate ${s.cfg.script_component_bytes} bytes for the script component arena', err_component_budget)
		}
		s.comp_arena = memory.LinearArena.new(s.comp_region, s.cfg.script_component_bytes)
	}
	m := s.comp_arena.mark()
	n := s.reg.count()
	if n >= ecs.max_components {
		return error_with_code('component limit exceeded: ${ecs.max_components}', err_component_budget)
	}
	id := s.reg.define(name, fields)!
	mut types := field_types(fields)
	defer {
		unsafe { types.free() }
	}
	s.world.add_store(mut s.comp_arena, types) or {
		s.comp_arena.rewind(m)
		s.reg.truncate(n)
		return error_with_code('store for component ${name} does not fit in the script arena', err_component_budget)
	}
	return id
}
