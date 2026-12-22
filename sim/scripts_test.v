module sim

import os
import ecs
import cmd
import memory
import math
import vscript

fn open_sim(cfg Config) (Sim, &u8) {
	reg := ecs.core_registry() or { panic(err) }
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	return s, region
}

fn small_cfg() Config {
	return Config{
		capacity:        64
		queue_capacity:  4096
		record_capacity: 65_536
	}
}

fn load(mut s Sim, name string, src string) {
	reg := ecs.core_registry() or { panic(err) }
	res := vscript.compile(name, src, &reg)
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script(name, ch) or { panic(err) }
}

fn read_f32(s &Sim, e ecs.EntityID, comp u16, field u16) f32 {
	bits := s.world.get_field(e, comp, field) or { panic('get_field none') }
	return math.f32_from_bits(u32(bits))
}

fn set_f32(mut s Sim, e ecs.EntityID, comp u16, field u16, v f32) {
	s.world.set_field(e, comp, field, u64(math.f32_bits(v)))
}

fn add_disc(mut s Sim, x f32, y f32, r f32) ecs.EntityID {
	e := s.world.spawn() or { panic('spawn none') }
	for c in [ecs.transform_id, ecs.body_id, ecs.collider_id, ecs.dynamics_id] {
		s.world.add_component(e, c)
	}
	set_f32(mut s, e, ecs.transform_id, 0, x)
	set_f32(mut s, e, ecs.transform_id, 1, y)
	set_f32(mut s, e, ecs.collider_id, 0, r)
	set_f32(mut s, e, ecs.collider_id, 1, 0.2)
	set_f32(mut s, e, ecs.dynamics_id, 1, -9.81)
	return e
}

fn add_wall(mut s Sim, cx f32, cy f32, hx f32, hy f32) ecs.EntityID {
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.transform_id)
	s.world.add_component(e, ecs.wall_id)
	set_f32(mut s, e, ecs.transform_id, 0, cx)
	set_f32(mut s, e, ecs.transform_id, 1, cy)
	set_f32(mut s, e, ecs.wall_id, 0, hx)
	set_f32(mut s, e, ecs.wall_id, 1, hy)
	return e
}

// Indices of the script's log (entity) records, in ring order.
fn logged(s &Sim, script string, since u64) []u32 {
	mut out := []u32{}
	for r in s.runtime_errors(since) {
		if r.kind == .info && r.script == script {
			out << vscript.as_entity(r.value).index()
		}
	}
	return out
}

fn error_count(s &Sim) int {
	return s.runtime_errors(0).filter(it.kind == .error).len
}

// Sprite.r: field 1 (size, r, g, b, h, shape).
fn test_tick_rule_applies_next_tick() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.sprite_id)
	load(mut s, 'r', '@event on_tick(e) with Sprite {\n\te.Sprite.r = e.Sprite.r + 1\n}\n')
	s.step()
	assert read_f32(&s, e, ecs.sprite_id, 1) == 0
	assert s.queue.len() == 1
	s.step()
	assert read_f32(&s, e, ecs.sprite_id, 1) == 1
	s.step()
	assert read_f32(&s, e, ecs.sprite_id, 1) == 2
	assert error_count(&s) == 0
}

fn test_spawn_event_once() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'sp', '@event on_spawn(e) {\n\tlog(e)\n}\n')
	for _ in 0 .. 3 {
		s.push(cmd.Command{ kind: .spawn, source: .agent })
	}
	s.step()
	assert logged(&s, 'sp', 0) == [u32(0), 1, 2]
	s.step()
	assert logged(&s, 'sp', 1).len == 0
	// LIFO free list: 0 is deleted, then 2; new spawns come in the order 2, 0; events come in the order 0, 2.
	s.world.despawn(ecs.make_entity(0, 0))
	s.world.despawn(ecs.make_entity(2, 0))
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	t := s.tick()
	s.step()
	assert logged(&s, 'sp', t) == [u32(0), 2]
	s.step()
	assert logged(&s, 'sp', t + 1).len == 0
}

// Inside a script, handlers run in file order (not grouped by event type): if on_tick is written first
// it runs before on_spawn; at the barrier the last writer in file order wins.
fn test_handlers_run_in_file_order() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'order', '@event on_tick(e) with Sprite {\n\te.Sprite.r = 1\n}\n@event on_spawn(e) with Sprite {\n\te.Sprite.r = 2\n}\n')
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	e := ecs.make_entity(0, 0)
	s.push(cmd.Command{ kind: .add_component, source: .agent, comp: ecs.sprite_id, entity: e })
	s.step()
	assert error_count(&s) == 0
	s.step()
	assert read_f32(&s, e, ecs.sprite_id, 1) == 2
}

// Entities: 0, 1 discs; 2 a wall (static index 0 → entity 2, P1). Events (0,1), (0,2), (1,2).
fn test_collision_both_orders() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	add_disc(mut s, 0, 0.05, 0.1)
	add_disc(mut s, 0.15, 0.05, 0.1)
	add_wall(mut s, 0, -0.5, 2, 0.5)
	load(mut s, 'all', '@event on_collision(a, b) {\n\tlog(a)\n\tlog(b)\n}\n')
	load(mut s, 'col', '@event on_collision(a, b) with Collider {\n\tlog(a)\n\tlog(b)\n}\n')
	s.step()
	assert logged(&s, 'all', 0) == [u32(0), 1, 1, 0, 0, 2, 2, 0, 1, 2, 2, 1]
	assert logged(&s, 'col', 0) == [u32(0), 1, 1, 0, 0, 2, 1, 2]
	// Load order: all 'all' records come before 'col'.
	all := s.runtime_errors(0)
	assert all[0].script == 'all' && all[all.len - 1].script == 'col'
	assert s.physics_stats().dropped_events == 0
}

fn overflow_logs() ([]u32, u32, u32) {
	mut s, region := open_sim(Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
		event_capacity:  2
	})
	defer {
		s.free()
		memory.release(region)
	}
	for i in 0 .. 10 {
		add_disc(mut s, f32(i) * 0.05, 0, 0.1)
	}
	load(mut s, 'c', '@event on_collision(a, b) {\n\tlog(a)\n}\n')
	s.step()
	st := s.physics_stats()
	return logged(&s, 'c', 0), st.dropped_events, st.contacts
}

// 10 overlapping discs, event capacity 2: the first 2 contacts are kept, the rest are dropped and counted; 4 calls in
// both directions.
fn test_event_overflow_counted() {
	l1, d1, c1 := overflow_logs()
	l2, d2, _ := overflow_logs()
	assert c1 > 2
	assert d1 == c1 - 2 && d2 == d1
	assert l1.len == 4
	assert l1 == l2
}

fn test_write_after_despawn() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.sprite_id)
	load(mut s, 'd', '@event on_tick(e) with Sprite {\n\tdespawn(e)\n\te.Sprite.r = 1\n}\n')
	s.step()
	assert s.queue.len() == 2
	s.step()
	assert !s.world.is_alive(e)
	assert s.queue.result(0).status == .ok
	assert s.queue.result(1).status == .dead_entity
	assert s.script_rejected() == 1
	assert error_count(&s) == 0
}

const det_src = '@event on_collision(a, b) with Body {
	a.Body.vy = a.Body.vy + 0.5
}
@event on_tick(e) with Body, Transform {
	if e.Transform.y > 3 {
		e.Body.vx = e.Body.vx * 0.5
	}
}
'

// Inner size 4 × 6 m box and n discs (fixed placement).
fn build_scene(mut s Sim, n int) {
	add_wall(mut s, 0, -0.5, 2.5, 0.5)
	add_wall(mut s, 0, 6.5, 2.5, 0.5)
	add_wall(mut s, -2.5, 3, 0.5, 3.5)
	add_wall(mut s, 2.5, 3, 0.5, 3.5)
	for i in 0 .. n {
		add_disc(mut s, f32(-1.8) + f32(0.3) * f32(i % 12), f32(0.15) + f32(0.3) * f32(i / 12),
			f32(0.12))
	}
}

fn scene_hash(with_scripts bool, ticks int) u64 {
	mut s, region := open_sim(Config{
		capacity:        128
		queue_capacity:  4096
		record_capacity: 64
	})
	defer {
		s.free()
		memory.release(region)
	}
	build_scene(mut s, 60)
	if with_scripts {
		load(mut s, 'det', det_src)
	}
	for _ in 0 .. ticks {
		s.step()
	}
	assert error_count(&s) == 0
	return s.state_hash()
}

fn test_script_determinism() {
	h1 := scene_hash(true, 300)
	h2 := scene_hash(true, 300)
	assert h1 == h2
	// The script must really have an effect.
	assert h1 != scene_hash(false, 300)
}

fn test_replay_without_scripts_matches() {
	reg := ecs.core_registry() or { panic(err) }
	path := os.join_path(os.temp_dir(), 'vcore_sim_scripts_replay.vcrc')
	defer { os.rm(path) or {} }
	cfg := Config{
		capacity:        128
		queue_capacity:  4096
		record_capacity: 1_048_576
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	build_scene(mut s, 60)
	load(mut s, 'det', det_src)
	s.start_recording()
	for _ in 0 .. 200 {
		s.step()
	}
	assert s.recorder.len() > 0
	assert !s.recorder.overflowed()
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	s.recorder.stop()
	rec := cmd.load_recording(path) or { panic(err) }
	assert rec.entries.any(it.cmd.source == .script)
	r := replay(rec, &reg) or { panic(err) }
	assert r.end_tick == s.tick()
	assert r.hash == s.state_hash()
}

// M2 scenario: loading and unloading the script leaves the hash unchanged. An inert on_collision does not change the
// physics hash.
fn test_goldens_unchanged_without_scripts() {
	mut s, region := open_sim(Config{
		capacity:        16
		queue_capacity:  64
		record_capacity: 64
	})
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'x', det_src)
	assert s.scripts() == ['x']
	assert s.unload_script('x')
	assert s.scripts().len == 0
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

	mut a, ra := open_sim(Config{ capacity: 128, queue_capacity: 64, record_capacity: 64 })
	defer {
		a.free()
		memory.release(ra)
	}
	mut b, rb := open_sim(Config{ capacity: 128, queue_capacity: 64, record_capacity: 64 })
	defer {
		b.free()
		memory.release(rb)
	}
	build_scene(mut a, 60)
	build_scene(mut b, 60)
	load(mut b, 'noop', '@event on_collision(a, b) {\n\tx := 1\n}\n')
	for _ in 0 .. 200 {
		a.step()
		b.step()
	}
	assert a.state_hash() == b.state_hash()
	assert a.physics_stats().contacts == b.physics_stats().contacts
}

// Loading under the same name replaces in place (order is kept).
fn test_load_replaces_in_place() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'a', det_src)
	load(mut s, 'b', det_src)
	load(mut s, 'a', '@event on_tick(e) {\n\tx := 1\n}\n')
	assert s.scripts() == ['a', 'b']
}

// On a tick where no handler runs the queue stays 'applied'; the next tick must not collect the same spawns again.
fn test_spawn_event_not_repeated_after_idle_tick() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'sp', '@event on_spawn(e) with Sprite {\n\tlog(e)\n}\n')
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.step()
	assert logged(&s, 'sp', 0).len == 0
	s.world.add_component(ecs.make_entity(0, 0), ecs.sprite_id)
	s.step()
	assert logged(&s, 'sp', 0).len == 0
}

// After a scripted step, the queue holds the tick's script commands; the outside caller reads the results from the
// mark() base.
fn test_result_index_after_scripted_step() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	e := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(e, ecs.sprite_id)
	load(mut s, 'r', '@event on_tick(e) with Sprite {\n\te.Sprite.r = e.Sprite.r + 1\n}\n')
	s.step()
	base := s.queue.mark()
	assert base == 1
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.flush()
	assert s.queue.len() == 2
	r := s.queue.result(base)
	assert r.status == .ok
	assert r.entity.index() == 1
	// The pending script write was also applied in this flush.
	assert read_f32(&s, e, ecs.sprite_id, 1) == 1
}

// (a) A spawn applied with no script does not leak into an on_spawn loaded later.
fn test_spawn_event_no_stale_pickup() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.step()
	load(mut s, 'sp', '@event on_spawn(e) {\n\tlog(e)\n}\n')
	s.step()
	assert logged(&s, 'sp', 0).len == 0
}

// (b) Multiple flushes between ticks: even if a push after the spawn clears the results, on_spawn still comes one time.
fn test_spawn_event_survives_later_flush() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	load(mut s, 'sp', '@event on_spawn(e) with Sprite {\n\tlog(e)\n}\n')
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.flush()
	e := s.queue.result(0).entity
	s.push(cmd.Command{ kind: .add_component, source: .agent, comp: ecs.sprite_id, entity: e })
	s.flush()
	s.step()
	assert logged(&s, 'sp', 0) == [u32(0)]
	s.step()
	assert logged(&s, 'sp', 0).len == 1
}

// An outside flush between ticks applies and records the pending script commands with that tick; the replay still gives
// the live hash.
fn test_replay_matches_with_flush_between_ticks() {
	reg := ecs.core_registry() or { panic(err) }
	path := os.join_path(os.temp_dir(), 'vcore_sim_scripts_replay_flush.vcrc')
	defer { os.rm(path) or {} }
	cfg := Config{
		capacity:        128
		queue_capacity:  4096
		record_capacity: 1_048_576
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	build_scene(mut s, 60)
	load(mut s, 'det', det_src)
	load(mut s, 'sp', '@event on_spawn(e) {\n\tadd(e, Sprite)\n}\n')
	s.start_recording()
	mut pending := u32(0)
	for t in 0 .. 200 {
		s.step()
		if t % 25 == 0 {
			base := s.queue.mark()
			pending += base
			s.push(cmd.Command{ kind: .spawn, source: .agent })
			s.flush()
			assert s.queue.result(base).status == .ok
		}
	}
	// The outside flush must really have applied the pending script commands.
	assert pending > 0
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	s.recorder.stop()
	rec := cmd.load_recording(path) or { panic(err) }
	r := replay(rec, &reg) or { panic(err) }
	assert r.hash == s.state_hash()
	assert error_count(&s) == 0
}

// B2: script buffers do not go into the Sim arena; a Sim that loads no script has no region.
fn test_script_runtime_is_lazy() {
	reg := ecs.core_registry() or { panic(err) }
	cfg := small_cfg()
	bare := Config{
		...cfg
		event_capacity: 0
		script_fuel:    0
		error_ring:     0
	}
	assert cfg.bytes_needed(&reg) == bare.bytes_needed(&reg)
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { panic('reserve failed') }
	defer { memory.release(region) }
	mut a := memory.LinearArena.new(region, need)
	mut s := Sim.new(mut a, &reg, cfg) or { panic('Sim.new none') }
	used := a.used()
	assert !s.rt.ready()
	// With no runtime, the counters and the ring are empty; spawns are not collected.
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.step()
	assert s.spawn_events_dropped() == 0 && s.runtime_errors_dropped() == 0
	assert s.runtime_errors(0).len == 0
	load(mut s, 'lg', '@event on_tick(e) {\n\tlog(1)\n}\n')
	assert s.rt.ready()
	assert a.used() == used
	s.step()
	assert logged(&s, 'lg', 0).len == 1
	s.free()
	assert !s.rt.ready()
	s.free() // a second free does not release the region again
	assert s.runtime_errors(0).len == 0
	assert s.scripts() == ['lg']
}

// load_script validates each FieldRef against the registry: component, field index and type.
fn test_load_script_validates_fields() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	reg := ecs.core_registry() or { panic(err) }
	res := vscript.compile('f', '@event on_tick(e) {\n\te.Transform.x = 1\n}\n', &reg)
	good := res.chunk or { panic('compile error') }
	f0 := good.fields[0]
	bad_idx := vscript.Chunk{
		...good
		fields: [vscript.FieldRef{ comp: f0.comp, field: 200, typ: f0.typ }]
	}
	mut m_bad_idx := ''
	s.load_script('f', bad_idx) or { m_bad_idx = err.msg() }
	assert m_bad_idx.contains('field 200'), m_bad_idx
	bad_typ := vscript.Chunk{
		...good
		fields: [vscript.FieldRef{ comp: f0.comp, field: f0.field, typ: .entity }]
	}
	mut m_bad_typ := ''
	s.load_script('f', bad_typ) or { m_bad_typ = err.msg() }
	assert m_bad_typ.contains('type'), m_bad_typ
	bad_comp := vscript.Chunk{
		...good
		fields: [vscript.FieldRef{ comp: 999, field: 0, typ: .f32_ }]
	}
	mut m_bad_comp := ''
	s.load_script('f', bad_comp) or { m_bad_comp = err.msg() }
	assert m_bad_comp.contains('999'), m_bad_comp
	assert s.scripts().len == 0
	// A rejected load does not set up the runtime.
	assert !s.rt.ready()
	s.load_script('f', good) or { panic(err) }
	assert s.scripts() == ['f']
}

// A spawn pushed before the script runtime is set up gives no event to a script loaded later; the next spawn does.
fn test_spawn_before_first_load() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.step()
	assert !s.rt.ready()
	load(mut s, 'sp', '@event on_spawn(e) {\n\tlog(1)\n}\n')
	s.step()
	assert logged(&s, 'sp', 0).len == 0
	s.push(cmd.Command{ kind: .spawn, source: .agent })
	s.step()
	assert logged(&s, 'sp', 0).len == 1
}

// One chunk, one name, one Sim: the same chunk loaded under another name is rejected; shared arrays are not released
// twice.
fn test_load_script_rejects_shared_chunk() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	reg := ecs.core_registry() or { panic(err) }
	res := vscript.compile('a', '@event on_tick(e) {\n\tlog(1)\n}\n', &reg)
	ch := res.chunk or { panic('compile error') }
	s.load_script('a', ch) or { panic(err) }
	mut msg := ''
	s.load_script('b', ch) or { msg = err.msg() }
	assert msg.contains('already'), msg
	assert s.scripts() == ['a']
	// The same chunk with the same name: replaced in place; nothing is released (no double release).
	s.load_script('a', ch) or { panic(err) }
	// Only one array is shared with a new chunk: the shared array is not released, the others are released.
	res2 := vscript.compile('a', '@event on_tick(e) {\n\tlog(2)\n}\n', &reg)
	ch2 := res2.chunk or { panic('compile error') }
	mixed := vscript.Chunk{
		...ch2
		lines: ch.lines
	}
	s.load_script('a', mixed) or { panic(err) }
	assert s.script_chunk('a') or { panic('missing') }.lines.data == ch.lines.data
	assert s.unload_script('a')
}

// ---- Arena Task 1: Input component and key() ----

fn load_in(mut s Sim, name string, src string) {
	res := vscript.compile(name, src, s.registry())
	ch := res.chunk or { panic('compile error: ${res.errors}') }
	s.load_script(name, ch) or { panic(err) }
}

fn add_input_entity(mut s Sim, input_id u16) ecs.EntityID {
	e := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(e, input_id) == .ok
	return e
}

fn test_key_reads_lowest_index_input_entity() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	iid := s.ensure_input() or { panic(err) }
	low := add_input_entity(mut s, iid)
	high := add_input_entity(mut s, iid)
	spr := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(spr, ecs.sprite_id)
	s.world.set_field(high, iid, 0, 1)
	load_in(mut s, 'k', "@event on_tick(e) with Sprite {\n\tif key('left') {\n\t\te.Sprite.r = 1\n\t}\n}\n")
	s.step()
	s.step()
	assert read_f32(&s, spr, ecs.sprite_id, 1) == 0
	assert s.input_mask() == 0
	s.world.set_field(low, iid, 0, 1)
	s.step()
	s.step()
	assert read_f32(&s, spr, ecs.sprite_id, 1) == 1
	assert s.input_mask() == 1
	assert error_count(&s) == 0
}

fn test_key_false_without_input_entity() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	_ = s.ensure_input() or { panic(err) }
	spr := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(spr, ecs.sprite_id)
	load_in(mut s, 'k', "@event on_tick(e) with Sprite {\n\tif key('up') {\n\t\te.Sprite.r = 1\n\t}\n}\n")
	s.step()
	s.step()
	assert read_f32(&s, spr, ecs.sprite_id, 1) == 0
	assert error_count(&s) == 0
}

fn test_key_false_after_input_entity_despawned() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	iid := s.ensure_input() or { panic(err) }
	inp := add_input_entity(mut s, iid)
	s.world.set_field(inp, iid, 2, 1) // up
	spr := s.world.spawn() or { panic('spawn none') }
	s.world.add_component(spr, ecs.sprite_id)
	load_in(mut s, 'k', "@event on_tick(e) with Sprite {\n\te.Sprite.g = 0\n\tif key('up') {\n\t\te.Sprite.g = 1\n\t}\n}\n")
	s.step()
	s.step()
	assert read_f32(&s, spr, ecs.sprite_id, 2) == 1
	assert s.world.despawn(inp)
	s.step()
	s.step()
	assert read_f32(&s, spr, ecs.sprite_id, 2) == 0
	assert s.input_mask() == 0
	assert error_count(&s) == 0
}

fn test_ensure_input_idempotent_and_conflict() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	a := s.ensure_input() or { panic(err) }
	b := s.ensure_input() or { panic(err) }
	assert a == b
	assert a == 6
	// The same layout declared again is a no-op.
	same := '@component Input {\n\tleft bool\n\tright bool\n\tup bool\n\tdown bool\n\taction bool\n\trestart bool\n}\n'
	res := vscript.compile('same', same, s.registry())
	assert res.errors.len == 0, '${res.errors}'
	ch := res.chunk or { panic('chunk missing') }
	assert ch.components.len == 0
	assert ch.redefined.len == 0
	s.load_script('same', ch) or { panic(err) }
	// A different layout is a conflict; even in redefine mode Input does not change.
	for redefine in [false, true] {
		bad := vscript.compile_with('bad', '@component Input {\n\tleft f32\n}\n', s.registry(), vscript.CompileOpts{
			redefine: redefine
		})
		assert bad.errors.len == 1
		assert bad.errors[0].code == .e_component_conflict
	}
}

fn test_input_survives_script_reload_and_unload() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	iid := s.ensure_input() or { panic(err) }
	inp := add_input_entity(mut s, iid)
	s.world.set_field(inp, iid, 3, 1) // down
	n0 := s.registry().count()
	src := "@event on_tick(e) with Sprite {\n\tif key('down') {\n\t\te.Sprite.r = 1\n\t}\n}\n"
	load_in(mut s, 'k', src)
	load_in(mut s, 'k', src.replace('= 1', '= 0.5'))
	assert s.unload_script('k')
	assert s.registry().count() == n0
	assert (s.registry().find(ecs.input_name) or { 0xFFFF }) == iid
	assert s.world.has(inp, iid)
	assert (s.world.get_field(inp, iid, 3) or { 0 }) == 1
	assert (s.ensure_input() or { 0xFFFF }) == iid
	// Migration of another script component keeps the Input values and its id.
	_ = s.define_component('Foo', [ecs.default_field('a', .f32_)]) or { panic(err) }
	mut proposed := s.registry().clone()
	proposed.redefine(proposed.find('Foo') or { panic('Foo missing') }, [
		ecs.default_field('a', .f32_),
		ecs.default_field('b', .f32_),
	]) or { panic(err) }
	s.migrate_components(&proposed) or { panic(err) }
	proposed.free()
	assert (s.registry().find(ecs.input_name) or { 0xFFFF }) == iid
	assert (s.world.get_field(inp, iid, 3) or { 0 }) == 1
}

fn test_core_registry_unchanged() {
	reg := ecs.core_registry() or { panic(err) }
	assert reg.count() == 6
	assert reg.find(ecs.input_name) == none
}

const clone_src = '@component Chase {\n\ttarget entity\n}\n@event on_tick(e) with Chase {\n\tif tick() == 0 {\n\t\tclone(e)\n\t}\n}\n@event on_spawn(e) with Chase {\n\tlog(e)\n\te.Transform.x = 5\n}\n'

fn test_script_clone_runs_on_spawn_same_tick() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	_ = s.define_component('Chase', [ecs.default_field('target', .entity)]) or { panic(err) }
	load_in(mut s, 'cl', clone_src)
	cid := s.registry().find('Chase') or { panic('Chase missing') }
	tpl := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(tpl, ecs.transform_id) == .ok
	assert s.world.add_component(tpl, cid) == .ok
	set_f32(mut s, tpl, ecs.transform_id, 0, 1)
	set_f32(mut s, tpl, ecs.transform_id, 1, 2)
	s.step()
	// tick 0: the clone command is in the queue, not yet applied.
	assert s.world.entities().alive_count() == 1
	s.step()
	// The clone is born at the barrier and on_spawn runs in the same step (log evidence); the positioning write is at the
	// next barrier.
	assert s.world.entities().alive_count() == 2
	assert logged(&s, 'cl', 0) == [u32(1)]
	dup := ecs.make_entity(1, 0)
	assert read_f32(&s, dup, ecs.transform_id, 0) == 1
	s.step()
	assert read_f32(&s, dup, ecs.transform_id, 0) == 5
	assert read_f32(&s, tpl, ecs.transform_id, 0) == 1
	assert read_f32(&s, dup, ecs.transform_id, 1) == 2
	assert s.world.has(dup, cid)
	assert error_count(&s) == 0
}

fn test_clone_recorded_and_replayed() {
	path := os.join_path(os.temp_dir(), 'vcore_sim_clone_replay.vcrc')
	defer { os.rm(path) or {} }
	cfg := Config{
		capacity:        64
		queue_capacity:  4096
		record_capacity: 65_536
	}
	mut s, region := open_sim(cfg)
	defer {
		s.free()
		memory.release(region)
	}
	add_wall(mut s, 0, -0.5, 2.5, 0.5)
	_ = s.define_component('Chase', [ecs.default_field('target', .entity)]) or { panic(err) }
	load_in(mut s, 'cl', '@component Chase {\n\ttarget entity\n}\n@event on_tick(e) with Chase {\n\tif tick() == 5 || tick() == 30 {\n\t\tclone(e)\n\t}\n}\n@event on_spawn(e) with Chase {\n\te.Transform.x = 0.5\n}\n')
	cid := s.registry().find('Chase') or { panic('Chase missing') }
	tpl := add_disc(mut s, 1, 2, 0.1)
	assert s.world.add_component(tpl, cid) == .ok
	s.start_recording()
	for _ in 0 .. 60 {
		s.step()
	}
	assert error_count(&s) == 0
	// The clones must really have been born: at tick 5 the template clones, at tick 30 the template and the first clone
	// do (3 clones); plus the template and the wall.
	assert s.world.entities().alive_count() == 5
	s.recorder.save(path, cfg.capacity, s.tick()) or { panic(err) }
	s.recorder.stop()
	rec := cmd.load_recording(path) or { panic(err) }
	assert rec.entries.filter(it.cmd.kind == .clone).len == 3
	r := replay(rec, s.registry()) or { panic(err) }
	assert r.end_tick == s.tick()
	assert r.hash == s.state_hash()
	// In the record the new id is in value, the template in entity; if value is tampered with, replay reports the
	// divergence.
	assert rec.entries.filter(it.cmd.kind == .clone).all(ecs.EntityID(it.cmd.value) != it.cmd.entity && !ecs.EntityID(it.cmd.value).is_null())
	mut bad := rec.entries.clone()
	for i, en in bad {
		if en.cmd.kind == .clone {
			bad[i] = cmd.RecordEntry{
				tick: en.tick
				cmd:  cmd.Command{
					...en.cmd
					value: en.cmd.value + 1
				}
			}
			break
		}
	}
	tampered := cmd.Recording{
		capacity:   rec.capacity
		start_tick: rec.start_tick
		end_tick:   rec.end_tick
		snapshot:   rec.snapshot
		entries:    bad
	}
	replay(tampered, s.registry()) or {
		assert err.msg().starts_with('replay diverged')
		return
	}
	assert false, 'tampered clone id produced no divergence'
}

fn test_script_clone_rejections_reach_error_buffer() {
	mut s, region := open_sim(Config{
		capacity:        3
		queue_capacity:  64
		record_capacity: 64
	})
	defer {
		s.free()
		memory.release(region)
	}
	_ = s.define_component('Chase', [ecs.default_field('target', .entity)]) or { panic(err) }
	load_in(mut s, 'cl', '@component Chase {\n\ttarget entity\n}\n@event on_tick(e) with Chase {\n\tclone(e)\n}\n')
	cid := s.registry().find('Chase') or { panic('Chase missing') }
	tpl := s.world.spawn() or { panic('spawn none') }
	assert s.world.add_component(tpl, cid) == .ok
	for _ in 0 .. 6 {
		s.step()
	}
	// When the world (3) is full, clones are rejected: E_CAPACITY in the error buffer, and the rejected counter goes
	// up.
	assert s.world.entities().alive_count() == 3
	assert s.script_rejected() > 0
	caps := s.runtime_errors(0).filter(it.kind == .error && it.code == .e_capacity)
	assert caps.len > 0
	assert caps[0].message == 'world capacity is full'
	assert caps[0].script == '' && caps[0].line == 0
	assert s.world.is_alive(caps[0].entity)

	mut s2, region2 := open_sim(small_cfg())
	defer {
		s2.free()
		memory.release(region2)
	}
	_ = s2.define_component('Chase', [ecs.default_field('target', .entity)]) or { panic(err) }
	load_in(mut s2, 'dd', '@component Chase {\n\ttarget entity\n}\n@event on_tick(e) with Chase {\n\tdespawn(e)\n\tclone(e)\n}\n')
	cid2 := s2.registry().find('Chase') or { panic('Chase missing') }
	t2 := s2.world.spawn() or { panic('spawn none') }
	assert s2.world.add_component(t2, cid2) == .ok
	s2.step()
	s2.step()
	assert s2.script_rejected() == 1
	dead := s2.runtime_errors(0).filter(it.kind == .error && it.code == .e_dead_entity)
	assert dead.len == 1
	assert dead[0].message == 'entity is not alive' && dead[0].entity == t2
}

// Verification the spec left open: a local that was read from an entity-typed field may be the root of a field access.
fn test_entity_local_field_access() {
	mut s, region := open_sim(small_cfg())
	defer {
		s.free()
		memory.release(region)
	}
	_ = s.define_component('Chase', [ecs.default_field('target', .entity)]) or { panic(err) }
	load_in(mut s, 'ch', '@component Chase {\n\ttarget entity\n}\n@event on_tick(e) with Chase {\n\tt := e.Chase.target\n\te.Transform.x = t.Transform.x\n}\n')
	cid := s.registry().find('Chase') or { panic('Chase missing') }
	goal := add_disc(mut s, 7, 0, 0.1)
	chaser := add_disc(mut s, 0, 3, 0.1)
	assert s.world.add_component(chaser, cid) == .ok
	assert s.world.set_field(chaser, cid, 0, u64(goal)) == .ok
	s.step()
	s.step()
	assert read_f32(&s, chaser, ecs.transform_id, 0) == 7
	assert error_count(&s) == 0
}
