module sim

import cmd
import ecs
import memory

// Replay result: the end tick and the state hash at that tick.
pub struct ReplayResult {
pub:
	end_tick u64
	hash     u64
}

// Replays the recording in a fresh Sim: first the world snapshot (an empty world in version 1), then the tick and
// inputs are applied directly.
pub fn replay(rec cmd.Recording, reg &ecs.Registry) !ReplayResult {
	// Validation needs no allocation; a corrupt recording is rejected before a region is allocated.
	mut prev := rec.start_tick
	for e in rec.entries {
		if e.tick < prev {
			return error('replay diverged: tick ${e.tick}: record order is not monotonic (previous tick ${prev})')
		}
		prev = e.tick
	}
	if rec.end_tick < prev {
		return error('replay diverged: tick ${rec.end_tick}: end is before the last input (tick ${prev})')
	}

	// Replay does not use a queue or flush; history is only a small allocation for Sim setup.
	// No script is loaded (P6): script commands in the recording produce the state; scripts are not applied twice.
	cfg := Config{
		capacity:         rec.capacity
		record_capacity:  1
		history_capacity: 1
		history_groups:   1
		event_capacity:   0
		error_ring:       0
	}
	need := cfg.bytes_needed(reg)
	region := memory.reserve(need) or { return error('replay setup failed: region reservation failed (${need} bytes)') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut s := Sim.new(mut a, reg, cfg) or { return error('replay setup failed: Sim could not be created') }
	// Sim.new clones the registry, and the world stays on the V heap: they are released on every exit (defers run in
	// reverse order: Sim first, then the region).
	defer { s.free() }
	if rec.snapshot.len > 0 {
		s.world.restore(rec.snapshot) or { return error('replay snapshot rejected: ${err.msg()}') }
		s.phys.clear_warm()
	}
	s.set_tick(rec.start_tick)

	// The divergence is returned with the prefix "replay diverged: "; the protocol maps this prefix to 1011.
	for i, e in rec.entries {
		for s.tick() < e.tick {
			s.step()
		}
		r := cmd.apply(mut s.world, e.cmd)
		if r.status != .ok {
			return error('replay diverged: tick ${e.tick} entry ${i} status ${r.status} entity ${e.cmd.entity}')
		}
		// The id produced by spawn must match the recording; otherwise the world has diverged.
		if e.cmd.kind == .spawn && r.entity != e.cmd.entity {
			return error('replay diverged: tick ${e.tick} entry ${i} status ok expected_entity ${e.cmd.entity} got ${r.entity}')
		}
		// The id produced by clone must also match the recording (stored there in value).
		if e.cmd.kind == .clone && r.entity != ecs.EntityID(e.cmd.value) {
			return error('replay diverged: tick ${e.tick} entry ${i} status ok expected_entity ${ecs.EntityID(e.cmd.value)} got ${r.entity}')
		}
	}
	for s.tick() < rec.end_tick {
		s.step()
	}
	res := ReplayResult{
		end_tick: s.tick()
		hash:     s.state_hash()
	}
	return res
}
