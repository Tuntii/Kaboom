module sim

import ecs
import memory
import physics
import vscript

pub enum ScriptErrorKind as u8 {
	error
	info // log(value) record
}

// Runtime error or log record. message is a fixed template; script is the name of the loaded script:
// writing to the ring does not allocate. value is meaningful only for .info.
pub struct ScriptError {
pub:
	tick    u64
	script  string
	kind    ScriptErrorKind
	line    u32
	col     u32
	entity  ecs.EntityID
	code    vscript.ErrCode
	message string
	value   vscript.Value
}

struct LoadedScript {
	name  string
	chunk vscript.Chunk
}

// Script runtime. scripts is on the V heap (loading happens outside the tick); the other buffers are in region (B2):
// the first load_script allocates them, Sim.free releases them. For a Sim that loads no script, all of them are zero
// and hold no memory.
struct ScriptRt {
mut:
	region     &u8 = unsafe { nil }
	scripts    []LoadedScript
	has_spawn  bool
	has_coll   bool
	vm         vscript.Vm
	fuel       u32
	args       []vscript.Value // 2 elements, arena memory; filled in place on every call
	events     &u64 = unsafe { nil }
	ev_cap     u32
	spawns     &u64 = unsafe { nil }
	sp_cap     u32
	sp_n       u32 // spawns applied since the previous step's script phase
	sp_dropped u64
	scratch    &u64        = unsafe { nil }
	ring       &ScriptError = unsafe { nil }
	ring_cap   u32
	ring_head  u32 // oldest record
	ring_len   u32
	dropped    u64
	input_mask u8 // key mask of the last script phase (bit i = vscript.input_keys[i])
}

fn scratch_cap(c Config) u32 {
	return if c.event_capacity > c.queue_capacity { c.event_capacity } else { c.queue_capacity }
}

// Size of the script region: event buffer, spawn list, sort scratch, args, error ring and VM;
// each allocation has a 64-byte pad.
fn scripts_bytes_needed(c Config) u64 {
	words := u64(c.event_capacity) + u64(c.queue_capacity) + u64(scratch_cap(c)) + 2
	return words * 8 + u64(c.error_ring) * u64(sizeof(ScriptError)) +
		vscript.Vm.bytes_needed(c.error_ring) + 5 * 64
}

// Number of bytes reserved for the script region; 0 if the runtime was not set up.
pub fn (s &Sim) script_region_bytes() u64 {
	return if s.rt.ready() { scripts_bytes_needed(s.cfg) } else { 0 }
}

fn take_u64(mut a memory.LinearArena, n u32) ?&u64 {
	p := a.alloc_aligned(u64(n) * 8, 8)?
	return unsafe { &u64(p) }
}

// On error, the caller rewinds the arena.
fn ScriptRt.new(mut a memory.LinearArena, c Config) ?ScriptRt {
	events := take_u64(mut a, c.event_capacity)?
	spawns := take_u64(mut a, c.queue_capacity)?
	scratch := take_u64(mut a, scratch_cap(c))?
	args_p := take_u64(mut a, 2)?
	ring := a.alloc_aligned(u64(c.error_ring) * u64(sizeof(ScriptError)), 8)?
	vm := vscript.Vm.new(mut a, c.error_ring)?
	mut args := []vscript.Value{}
	unsafe {
		args.data = args_p
		args.len = 2
		args.cap = 2
		args.flags = .nogrow | .nofree
	}
	return ScriptRt{
		vm:       vm
		fuel:     c.script_fuel
		args:     args
		events:   events
		ev_cap:   c.event_capacity
		spawns:   spawns
		sp_cap:   c.queue_capacity
		scratch:  scratch
		ring:     unsafe { &ScriptError(ring) }
		ring_cap: c.error_ring
	}
}

fn (rt &ScriptRt) ready() bool {
	return rt.region != unsafe { nil }
}

// Releases the region; buffers and counters are reset, the loaded script list is kept.
fn (mut rt ScriptRt) release() {
	if !rt.ready() {
		return
	}
	memory.release(rt.region)
	rt = ScriptRt{
		scripts: rt.scripts
	}
}

// Error code for load_script's region allocation failure (the caller treats it as an internal error).
pub const err_script_region = 1
// define_component error codes: arena or component limit exceeded, conflict with a different layout.
pub const err_component_budget = 2
pub const err_component_conflict = 3
// migrate_components: the layout cannot change while a recording is open (1008 in the protocol).
pub const err_record_active = 4

// Sets up the script runtime for the first time (B2). Outside the tick, called only from load_script; does nothing if
// it already exists.
fn (mut s Sim) ensure_rt() ! {
	if s.rt.ready() {
		return
	}
	need := scripts_bytes_needed(s.cfg)
	region := memory.reserve(need) or { return error_with_code('could not allocate ${need} bytes for the script runtime', err_script_region) }
	mut a := memory.LinearArena.new(region, need)
	mut rt := ScriptRt.new(mut a, s.cfg) or {
		memory.release(region)
		return error_with_code('could not set up the script runtime (${need} bytes)', err_script_region)
	}
	rt.region = region
	rt.scripts = s.rt.scripts
	s.rt = rt
}

// Releases the arrays of a chunk that is being replaced or removed (outside the tick). An array shared with keep (the
// same chunk, or a reload with a shared array) is not released. The name is not released: ring records point to it.
fn free_chunk(ch vscript.Chunk, keep vscript.Chunk) {
	unsafe {
		if ch.handlers.data != keep.handlers.data {
			for h in ch.handlers {
				h.with.free()
			}
			ch.handlers.free()
		}
		if ch.code.data != keep.code.data {
			ch.code.free()
		}
		if ch.consts.data != keep.consts.data {
			ch.consts.free()
		}
		if ch.fields.data != keep.fields.data {
			ch.fields.free()
		}
		if ch.lines.data != keep.lines.data {
			ch.lines.free()
		}
		if ch.cols.data != keep.cols.data {
			ch.cols.free()
		}
		if ch.redefined.data != keep.redefined.data {
			for cs in ch.redefined {
				cs.fields.free()
			}
			ch.redefined.free()
		}
	}
}

fn (mut rt ScriptRt) refresh_flags() {
	rt.has_spawn = false
	rt.has_coll = false
	for s in rt.scripts {
		for h in s.chunk.handlers {
			rt.has_spawn = rt.has_spawn || h.event == .on_spawn
			rt.has_coll = rt.has_coll || h.event == .on_collision
		}
	}
}

// Checks whether the chunk can be loaded against reg (component ids, field index and type); does not change Sim.
// Called before the migration with the proposed registry (proposed): a load error must not surface after the migration.
pub fn (s &Sim) check_chunk(name string, chunk vscript.Chunk, reg &ecs.Registry) ! {
	if name == '' {
		return error('script name cannot be empty')
	}
	n := reg.count()
	for h in chunk.handlers {
		for c in h.with {
			if c >= n {
				return error('script ${name}: component id ${c} is not in the world')
			}
		}
	}
	for f in chunk.fields {
		if f.comp >= n {
			return error('script ${name}: component id ${f.comp} is not in the world')
		}
		schema := reg.component(f.comp) or {
			return error('script ${name}: component id ${f.comp} is not in the registry')
		}
		if int(f.field) >= schema.fields.len {
			return error('script ${name}: ${schema.name} has no field ${f.field}')
		}
		if schema.fields[f.field].typ != f.typ {
			return error('script ${name}: ${schema.name}.${schema.fields[f.field].name} type ${schema.fields[f.field].typ.name()}, chunk says ${f.typ.name()}')
		}
	}
}

// Loads the script; if the same name exists it is replaced in place (load order is kept) and the old chunk is released.
// Called outside the tick. Sim owns the chunk: one chunk has one name and one Sim (loading it under another name or
// into another Sim would double-release). If the chunk was compiled against another registry (component id, field index
// or field type does not match), it is rejected. The first load allocates the script region; spawns are collected only
// from the flushes after that (B2).
pub fn (mut s Sim) load_script(name string, chunk vscript.Chunk) ! {
	s.check_chunk(name, chunk, &s.reg)!
	for sc in s.rt.scripts {
		// A script that only declares components has empty code (data nil): two empty chunks do not count as sharing an
		// array.
		same_chunk := (chunk.code.data != unsafe { nil } && sc.chunk.code.data == chunk.code.data)
			|| (chunk.redefined.data != unsafe { nil } && sc.chunk.redefined.data == chunk.redefined.data)
		if sc.name != name && same_chunk {
			return error('script ${name}: chunk already loaded as ${sc.name}')
		}
	}
	s.ensure_rt()!
	ls := LoadedScript{
		name:  name
		chunk: chunk
	}
	for i, sc in s.rt.scripts {
		if sc.name == name {
			s.rt.scripts[i] = ls
			s.rt.refresh_flags()
			free_chunk(sc.chunk, chunk)
			return
		}
	}
	s.rt.scripts << ls
	s.rt.refresh_flags()
}

// Removes the script and releases the chunk arrays; false if it is not loaded. Called outside the tick.
// The name is not released: error ring records point to it.
pub fn (mut s Sim) unload_script(name string) bool {
	for i, sc in s.rt.scripts {
		if sc.name == name {
			ch := sc.chunk
			s.rt.scripts.delete(i)
			s.rt.refresh_flags()
			free_chunk(ch, vscript.Chunk{})
			return true
		}
	}
	return false
}

// Loaded script names, in load order.
pub fn (s &Sim) scripts() []string {
	return s.rt.scripts.map(it.name)
}

// Number of loaded scripts and the name of the i-th script (load order): the allocation-free counterpart of scripts()
// (returns the string Sim stored).
pub fn (s &Sim) script_count() int {
	return s.rt.scripts.len
}

pub fn (s &Sim) script_name_at(i int) string {
	return s.rt.scripts[i].name
}

// The chunk of the loaded script (on the V heap; valid after Sim.free too, but not after unload or a reload under the
// same name). sim.reset uses it to reload into the new engine.
pub fn (s &Sim) script_chunk(name string) ?vscript.Chunk {
	for sc in s.rt.scripts {
		if sc.name == name {
			return sc.chunk
		}
	}
	return none
}

// Ring records with tick >= since_tick, from oldest to newest. Copies; called outside the tick.
pub fn (s &Sim) runtime_errors(since_tick u64) []ScriptError {
	// Full capacity: a growing array would leak one buffer per step under -gc none.
	mut out := []ScriptError{cap: int(s.rt.ring_len)}
	for i in 0 .. s.rt.ring_len {
		r := unsafe { s.rt.ring[(s.rt.ring_head + i) % s.rt.ring_cap] }
		if r.tick >= since_tick {
			out << r
		}
	}
	return out
}

// Number of records dropped by ring overflow and VM log overflow (total).
pub fn (s &Sim) runtime_errors_dropped() u64 {
	return s.rt.dropped
}

// Number of script commands rejected at the barrier (e.g. a write to the same entity after despawn).
pub fn (s &Sim) script_rejected() u64 {
	return s.queue.script_rejected()
}

// If the ring is full, overwrites the oldest and counts the dropped one.
fn (mut rt ScriptRt) push_error(r ScriptError) {
	if rt.ring_cap == 0 {
		rt.dropped++
		return
	}
	if rt.ring_len < rt.ring_cap {
		unsafe {
			rt.ring[(rt.ring_head + rt.ring_len) % rt.ring_cap] = r
		}
		rt.ring_len++
		return
	}
	unsafe {
		rt.ring[rt.ring_head] = r
	}
	rt.ring_head = (rt.ring_head + 1) % rt.ring_cap
	rt.dropped++
}

// Accumulates the spawns applied by the last flush; key is index << 16 | generation. If the buffer is full, the spawn
// is dropped and counted.
fn (mut s Sim) note_spawns() {
	for i in 0 .. s.queue.len() {
		k := s.queue.command(i).kind
		if k != .spawn && k != .clone {
			continue
		}
		r := s.queue.result(i)
		if r.status != .ok {
			s.note_clone_rejected(i, r.status)
			continue
		}
		if s.rt.sp_n >= s.rt.sp_cap {
			s.rt.sp_dropped++
			continue
		}
		unsafe {
			s.rt.spawns[s.rt.sp_n] = (u64(r.entity.index()) << 16) | u64(r.entity.generation())
		}
		s.rt.sp_n++
	}
}

// Writes the rejected script clone (dead template, full world) to the error buffer; the script_rejected counter was
// already incremented in the queue.
fn (mut s Sim) note_clone_rejected(i u32, st ecs.Status) {
	c := s.queue.command(i)
	if c.source != .script || c.kind != .clone {
		return
	}
	code := if st == .dead_entity { vscript.ErrCode.e_dead_entity } else { vscript.ErrCode.e_capacity }
	s.rt.push_error(ScriptError{
		tick:    s.current_tick
		kind:    .error
		entity:  c.entity
		code:    code
		message: vscript.err_message(code)
		value:   vscript.val_nil
	})
}

// Accumulated spawns in index order (P8); sp_n is reset at the end of the step.
fn (mut s Sim) sorted_spawns() u32 {
	physics.radix_sort_u64(s.rt.spawns, s.rt.scratch, s.rt.sp_n)
	return s.rt.sp_n
}

// Number of spawns that missed on_spawn because the buffer (queue_capacity) was full (total).
pub fn (s &Sim) spawn_events_dropped() u64 {
	return s.rt.sp_dropped
}

fn passes(w &ecs.World, e ecs.EntityID, with []u16) bool {
	for c in with {
		if !w.has(e, c) {
			return false
		}
	}
	return true
}

// A single handler call; error and log records are written to the ring.
fn (mut s Sim) call(si int, h &vscript.Handler) {
	sc := &s.rt.scripts[si]
	r := s.rt.vm.run(&sc.chunk, h, s.rt.args, &s.world, mut s.queue, s.rt.fuel)
	if err := r.err {
		s.rt.push_error(ScriptError{
			tick:    s.current_tick
			script:  sc.name
			kind:    .error
			line:    err.line
			col:     err.col
			entity:  err.entity
			code:    err.code
			message: err.message
			value:   vscript.val_nil
		})
	}
	if s.rt.vm.log_len > 0 || s.rt.vm.log_dropped > 0 {
		for i in 0 .. s.rt.vm.log_len {
			l := s.rt.vm.log_at(i)
			s.rt.push_error(ScriptError{
				tick:    s.current_tick
				script:  sc.name
				kind:    .info
				line:    l.line
				entity:  vscript.as_entity(s.rt.args[0])
				message: 'log'
				value:   l.value
			})
		}
		s.rt.dropped += s.rt.vm.log_dropped
		s.rt.vm.clear_log()
	}
}

// Script phase (spec §7 step 4): scripts in load order, handlers in file order within each script.
// Reads see the state at the start of the tick; writes go to the queue (the barrier of the next tick).
fn (mut s Sim) run_scripts(nsp u32, nev u32) {
	s.rt.input_mask = s.build_input_mask()
	s.rt.vm.input_mask = s.rt.input_mask
	s.rt.vm.dt = f64(dt)
	s.rt.vm.tick = s.current_tick
	alloc := s.world.entities()
	for si in 0 .. s.rt.scripts.len {
		for hi in 0 .. s.rt.scripts[si].chunk.handlers.len {
			h := &s.rt.scripts[si].chunk.handlers[hi]
			match h.event {
				.on_spawn {
					for k in 0 .. nsp {
						key := unsafe { s.rt.spawns[k] }
						e := ecs.make_entity(u32(key >> 16), u16(key & 0xFFFF))
						// An entity born and dead in the same flush (its index reused) is skipped.
						if !s.world.is_alive(e) || !passes(&s.world, e, h.with) {
							continue
						}
						s.rt.args[0] = vscript.val_entity(e)
						s.call(si, h)
					}
				}
				.on_collision {
					for k in 0 .. nev {
						key := unsafe { s.rt.events[k] }
						a := alloc.handle_at(u32(key >> 32)) or { continue }
						b := alloc.handle_at(u32(key & 0xFFFFFFFF)) or { continue }
						// P3: (a, b) then (b, a); the filter applies to the first parameter in each direction.
						if passes(&s.world, a, h.with) {
							s.rt.args[0] = vscript.val_entity(a)
							s.rt.args[1] = vscript.val_entity(b)
							s.call(si, h)
						}
						if passes(&s.world, b, h.with) {
							s.rt.args[0] = vscript.val_entity(b)
							s.rt.args[1] = vscript.val_entity(a)
							s.call(si, h)
						}
					}
				}
				.on_tick {
					if h.with.len == 0 {
						// Empty with: all live entities, in index order.
						for idx in 0 .. alloc.high_water() {
							e := alloc.handle_at(idx) or { continue }
							s.rt.args[0] = vscript.val_entity(e)
							s.call(si, h)
						}
						continue
					}
					st := s.world.store(h.with[0])
					for row in 0 .. st.len() {
						e := alloc.handle_at(st.index_at(row)) or { continue }
						if !passes(&s.world, e, h.with) {
							continue
						}
						s.rt.args[0] = vscript.val_entity(e)
						s.call(si, h)
					}
				}
			}
		}
	}
}

// Defines the input component (if not defined yet) and returns its id; with the same layout it returns that id, with a
// different one err_component_conflict. Input is not a core component (so ids do not shift): it is added to the world
// as a script component. Script reload/unload and migration never delete components, and the compiler does not redefine
// the Input layout; so its id and values stay in place. Outside the tick.
pub fn (mut s Sim) ensure_input() !u16 {
	return s.define_component(ecs.input_name, ecs.input_fields())
}

// Mask used by key() in the last script phase (bit i = vscript.input_keys[i]); for tests.
pub fn (s &Sim) input_mask() u8 {
	return s.rt.input_mask
}

// Input entity = the lowest-indexed live entity carrying Input; key fields are read from the state at the start of the
// tick. Does not allocate; 0 if Input is undefined or its layout differs from what is expected.
fn (s &Sim) build_input_mask() u8 {
	id := s.reg.find(ecs.input_name) or { return 0 }
	if id >= s.world.store_count() {
		return 0
	}
	st := s.world.store(id)
	n := u16(vscript.input_keys.len)
	if st.field_count() < n {
		return 0
	}
	mut best_row := u32(0)
	mut best_idx := u32(0xFFFFFFFF)
	for row in 0 .. st.len() {
		ix := st.index_at(row)
		if ix < best_idx {
			best_idx = ix
			best_row = row
		}
	}
	if best_idx == 0xFFFFFFFF {
		return 0
	}
	mut m := u8(0)
	for i in u16(0) .. n {
		if st.get_raw(best_row, i) != 0 {
			m |= u8(1) << i
		}
	}
	return m
}
