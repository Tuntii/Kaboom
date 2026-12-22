module protocol

import os
import sim
import cmd
import ecs

// This file carries its own helpers: each _test.v is compiled separately, so the helpers in server_test.v are not visible here.
fn hist_server() Server {
	return Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn hcall(mut s Server, line string) Val {
	out := s.handle(line) or { panic('no response: ${line}') }
	return parse(out) or { panic('response is not JSON: ${out}') }
}

fn hpick(v Val, key string) Val {
	return v.get(key) or { null_val() }
}

fn hresult(v Val) Val {
	return hpick(v, 'result')
}

fn herror(v Val) int {
	e := v.get('error') or { return -1 }
	return int(hpick(e, 'code').f64())
}

fn hstr(v Val) string {
	return v.str().clone()
}

fn hitems(v Val) []Val {
	mut out := []Val{}
	mut c := v.first()
	for !c.is_nil() {
		out << c
		c = c.next()
	}
	return out
}

// Large world for the random test: 256 entities, 1000 commands.
fn new_history_server(capacity u32) Server {
	return Server.new(sim.Config{ capacity: capacity, queue_capacity: 64, record_capacity: 4096 }) or {
		panic(err)
	}
}

fn rq(id int, body string) string {
	return '{"jsonrpc":"2.0","id":${id},${body}}'
}

// The Transform.x value. If the entity is missing (error response) the test fails, so that a default of 0 cannot hide
// it.
fn tr_x(mut s Server, e u64) f64 {
	resp := hcall(mut s, rq(1, '"method":"entity.get","params":{"entity":${e}}'))
	assert herror(resp) == -1, 'entity ${e} is not alive'
	return hpick(hpick(hpick(hresult(resp), 'components'), 'Transform'), 'x').f64()
}

fn live_count(mut s Server) int {
	r := hresult(hcall(mut s, rq(1, '"method":"query.entities","params":{"with":["Transform"]}')))
	return int(hpick(r, 'count').f64())
}

fn spawn_at(mut s Server, x f64) u64 {
	r := hresult(hcall(mut s, rq(1, '"method":"entity.spawn","params":{"components":{"Transform":{"x":${x}}}}')))
	return u64(hpick(r, 'entity').f64())
}

// Requests from the editor go through handle_from; the others go through handle (agent).
fn set_x(mut s Server, e u64, x f64, src cmd.Source) {
	line := rq(1, '"method":"component.set","params":{"entity":${e},"component":"Transform","field":"x","value":${x}}')
	if src == .editor {
		_ = s.handle_from(line, .editor)
		return
	}
	_ = hcall(mut s, line)
}

fn history_op(mut s Server, method string) Val {
	return hresult(hcall(mut s, rq(1, '"method":"${method}"')))
}

fn test_undo_redo_set() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 1)
	set_x(mut s, e, 5, .agent)
	set_x(mut s, e, 7, .agent)
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 5
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 7
}

fn test_undo_spawn_and_despawn_remaps() {
	mut s := hist_server()
	defer {
		s.close()
	}
	old := spawn_at(mut s, 3)
	_ = hcall(mut s, rq(2, '"method":"component.add","params":{"entity":${old},"component":"Sprite","values":{"size":2}}'))
	_ = hcall(mut s, rq(3, '"method":"entity.despawn","params":{"entity":${old}}'))
	assert live_count(mut s) == 0
	u1 := history_op(mut s, 'history.undo')
	assert hpick(u1, 'applied').as_bool()
	remap := hitems(hpick(u1, 'remap'))
	assert remap.len == 1
	new_id := u64(hpick(remap[0], 'new').f64())
	assert u64(hpick(remap[0], 'old').f64()) == old
	assert new_id != old
	assert tr_x(mut s, new_id) == 3
	assert s.engine.world.has(ecs.EntityID(new_id), ecs.sprite_id)
	assert live_count(mut s) == 1
	// Group order: spawn, add Sprite, despawn (the first undo is above). The Sprite add is undone, then the spawn.
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert !s.engine.world.has(ecs.EntityID(new_id), ecs.sprite_id)
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert live_count(mut s) == 0
	assert !hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
	assert live_count(mut s) == 1
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
	assert live_count(mut s) == 0
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool() == false
	assert live_count(mut s) == 0
}

fn test_undo_interleaved_sources() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	set_x(mut s, e, 1, .agent)
	set_x(mut s, e, 2, .editor)
	set_x(mut s, e, 3, .agent)
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 2
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 1
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 0
	assert hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 1
}

fn test_undo_after_script_despawn_reports_failure() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	// Destruction caused by a script does not enter the history; the inverse of spawn now points at a dead entity.
	assert s.engine.push(cmd.Command{ kind: .despawn, source: .script, entity: ecs.EntityID(e) }) == .ok
	_ = s.engine.flush()
	u := history_op(mut s, 'history.undo')
	assert hpick(u, 'applied').as_bool()
	assert int(hpick(u, 'failed').f64()) >= 1
	assert int(hpick(u, 'commands').f64()) == 0
}

fn test_editor_group_spans_requests() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	for i in 1 .. 11 {
		set_x(mut s, e, f64(i), .editor)
	}
	s.history_end_group()
	assert s.engine.history.undo_len() == 2
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 0
	assert s.engine.history.undo_len() == 1
}

fn test_cancel_group_restores_and_leaves_no_trace() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 1, .editor)
	set_x(mut s, e, 2, .editor)
	set_x(mut s, e, 3, .editor)
	s.history_cancel_group() or { panic(err) }
	assert tr_x(mut s, e) == 0
	assert s.engine.history.undo_len() == 1
	assert s.engine.history.redo_len() == 0
	// A cancelled group is on no stack; undo goes to the previous group (spawn).
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert live_count(mut s) == 0
}

fn test_new_command_clears_redo() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 1)
	set_x(mut s, e, 5, .agent)
	set_x(mut s, e, 7, .agent)
	_ = history_op(mut s, 'history.undo')
	assert s.engine.history.redo_len() == 1
	set_x(mut s, e, 9, .agent)
	assert s.engine.history.redo_len() == 0
	assert !hpick(history_op(mut s, 'history.redo'), 'applied').as_bool()
}

fn test_empty_stack_is_not_an_error() {
	mut s := hist_server()
	defer {
		s.close()
	}
	r := history_op(mut s, 'history.undo')
	assert !hpick(r, 'applied').as_bool()
	assert hpick(r, 'commands').f64() == 0
	assert hpick(r, 'failed').f64() == 0
	// The reason field tells an empty stack apart from a rejection: it is returned only when rejected.
	assert hpick(r, 'reason').str() == 'empty'
	assert hpick(r, 'applied').as_bool() == false
}

fn test_undo_redo_recorded_and_replay_matches() {
	mut s := hist_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_hist_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = hcall(mut s, rq(1, '"method":"record.start"'))
	e := spawn_at(mut s, 1)
	set_x(mut s, e, 5, .agent)
	_ = history_op(mut s, 'history.undo')
	_ = history_op(mut s, 'history.redo')
	_ = history_op(mut s, 'history.undo')
	stop := hresult(hcall(mut s, rq(2, '"method":"record.stop","params":{"path":"${path}"}')))
	live := hstr(hpick(hresult(hcall(mut s, rq(3, '"method":"sim.state_hash"'))), 'hash'))
	assert hstr(hpick(stop, 'hash')) == live
	replay := hresult(hcall(mut s, rq(4, '"method":"replay.run","params":{"path":"${path}"}')))
	assert hstr(hpick(replay, 'hash')) == live
}

// Identity-independent content: a sorted list with the component ids and field bits of each live entity.
fn content_snapshot(s &Server) string {
	w := &s.engine.world
	alloc := w.entities()
	mut rows := []string{}
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		if !w.is_alive(e) {
			continue
		}
		mut row := ''
		for comp in u16(0) .. w.store_count() {
			if !w.has(e, comp) {
				continue
			}
			row += 'c${comp}['
			for f in 0 .. w.store(comp).field_count() {
				bits := w.get_field(e, comp, f) or { 0 }
				row += '${bits},'
			}
			row += ']'
		}
		rows << row
	}
	rows.sort()
	return rows.join('|')
}

// Deterministic pseudo-random number generator (xorshift64); the test seed is fixed.
struct Rng {
mut:
	state u64
}

fn (mut r Rng) next(n int) int {
	r.state ^= r.state << 13
	r.state ^= r.state >> 7
	r.state ^= r.state << 17
	return int(r.state % u64(n))
}

fn test_random_1000_undo_redo_content() {
	mut s := new_history_server(256)
	defer {
		s.close()
	}
	mut rng := Rng{
		state: 0x9E3779B97F4A7C15
	}
	for k in 0 .. 1000 {
		w := &s.engine.world
		alloc := w.entities()
		mut live := []ecs.EntityID{}
		for i in 0 .. alloc.high_water() {
			e := alloc.handle_at(i) or { continue }
			if w.is_alive(e) {
				live << e
			}
		}
		// Valid commands are generated: each one enters the history as a single group.
		op := if live.len == 0 || (live.len < 150 && rng.next(5) == 0) { 0 } else { rng.next(4) + 1 }
		mut line := ''
		if op == 0 {
			x := rng.next(201) - 100
			line = rq(k + 10, '"method":"entity.spawn","params":{"components":{"Transform":{"x":${x}}}}')
		} else {
			e := u64(live[rng.next(live.len)])
			match op {
				1 {
					line = rq(k + 10, '"method":"entity.despawn","params":{"entity":${e}}')
				}
				2 {
					if w.has(ecs.EntityID(e), ecs.sprite_id) {
						line = rq(k + 10, '"method":"component.remove","params":{"entity":${e},"component":"Sprite"}')
					} else {
						line = rq(k + 10, '"method":"component.add","params":{"entity":${e},"component":"Sprite","values":{"size":${rng.next(100) + 1}}}')
					}
				}
				else {
					line = rq(k + 10, '"method":"component.set","params":{"entity":${e},"component":"Transform","field":"x","value":${rng.next(201) - 100}}')
				}
			}
		}
		r := hcall(mut s, line)
		assert herror(r) == -1
	}
	snapshot := content_snapshot(&s)
	assert snapshot != ''
	mut undone := 0
	for hpick(history_op(mut s, 'history.undo'), 'applied').as_bool() {
		undone++
	}
	assert undone == 1000
	assert content_snapshot(&s) == ''
	mut redone := 0
	for hpick(history_op(mut s, 'history.redo'), 'applied').as_bool() {
		redone++
	}
	assert redone == 1000
	assert content_snapshot(&s) == snapshot
}

fn test_stale_handle_mutators_after_slot_reuse() {
	mut s := hist_server()
	defer {
		s.close()
	}
	old := spawn_at(mut s, 0)
	_ = hcall(mut s, rq(2, '"method":"entity.despawn","params":{"entity":${old}}'))
	fresh := spawn_at(mut s, 0)
	assert ecs.EntityID(fresh).index() == ecs.EntityID(old).index()
	assert fresh != old
	assert herror(hcall(mut s, rq(3, '"method":"component.add","params":{"entity":${old},"component":"Body"}'))) == 1001
	assert herror(hcall(mut s, rq(4, '"method":"component.set","params":{"entity":${old},"component":"Transform","field":"x","value":1}'))) == 1001
	assert herror(hcall(mut s, rq(5, '"method":"component.remove","params":{"entity":${old},"component":"Transform"}'))) == 1001
	assert herror(hcall(mut s, rq(6, '"method":"entity.despawn","params":{"entity":${old}}'))) == 1001
}

// Undo in an open editor group is rejected even when the staging area is empty; it works after the group closes.
fn test_undo_refused_while_editor_group_open() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	set_x(mut s, e, 1, .agent)
	s.history_begin_group()
	refused := history_op(mut s, 'history.undo')
	assert !hpick(refused, 'applied').as_bool()
	assert hpick(refused, 'reason').str() == 'editor_group_open'
	// Redo is rejected for the same reason; the stack is not empty, so the reason is not "empty".
	assert hpick(history_op(mut s, 'history.redo'), 'reason').str() == 'editor_group_open'
	assert s.engine.history.undo_len() == 2
	assert s.engine.history.redo_len() == 0
	assert tr_x(mut s, e) == 1
	set_x(mut s, e, 2, .editor)
	assert !hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert s.engine.history.undo_len() == 2
	s.history_end_group()
	// The group is closed: the editor's write is undone first (x = 1), then the agent's write.
	ok := history_op(mut s, 'history.undo')
	assert hpick(ok, 'applied').as_bool()
	// The applied undo carries no reason.
	assert hpick(ok, 'reason').str() == ''
	assert tr_x(mut s, e) == 1
}

// Cancelling with no editor group open does not touch the request-level open group: it returns an error and the group stays as it is.
fn test_cancel_without_editor_group_is_refused() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 1)
	before := s.engine.history.undo_len()
	s.engine.history.begin_group()
	s.commit_one(cmd.Command{
		kind:   .despawn
		source: .agent
		entity: e
	}) or { panic(err) }
	mut refused := false
	s.history_cancel_group() or { refused = err.msg() == 'no editor group open' }
	assert refused
	// The destruction stays in place: cancel must not undo it, and the group must stay open.
	assert !s.engine.world.is_alive(e)
	assert s.engine.history.undo_len() == before
	s.engine.history.end_group()
	assert s.engine.history.undo_len() == before + 1
}

// Cancelling a group whose staging area overflowed applies nothing, returns an error, and leaves the group open.
fn test_cancel_refuses_overflowed_group() {
	mut s := Server.new(sim.Config{
		capacity:         64
		queue_capacity:   64
		record_capacity:  1024
		history_capacity: 4
		history_groups:   8
	}) or { panic(err) }
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	for i in 1 .. 7 {
		set_x(mut s, e, f64(i), .editor)
	}
	assert s.engine.history.stage_overflowed()
	mut refused := false
	s.history_cancel_group() or { refused = true }
	assert refused
	// No partial undo: the value stays at the last written value.
	assert tr_x(mut s, e) == 6
	s.history_end_group()
	assert s.engine.history.dropped_groups() >= 1
}

// Undo commands carry the source of the requester: they must appear as editor in the record.
fn test_undo_records_requester_source() {
	mut s := hist_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_hist_src_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = hcall(mut s, rq(1, '"method":"record.start"'))
	e := spawn_at(mut s, 1)
	// The undone write came from the agent, but the editor asks for the undo. The inverse write must be editor.
	set_x(mut s, e, 5, .agent)
	set_x(mut s, e, 7, .agent)
	_ = s.handle_from(rq(2, '"method":"history.undo"'), .editor)
	_ = hcall(mut s, rq(3, '"method":"record.stop","params":{"path":"${path}"}'))
	rec := cmd.load_recording(path) or { panic(err) }
	n := rec.entries.len
	assert rec.entries[n - 1].cmd.source == .editor
	assert rec.entries[n - 1].cmd.kind == .set_field
	assert rec.entries[n - 2].cmd.source == .agent
}

// Nested editor groups: an inner end does not reset the counter; only the last end reopens undo.
fn test_undo_refused_under_nested_editor_groups() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	set_x(mut s, e, 1, .agent)
	s.history_begin_group()
	s.history_begin_group()
	s.history_end_group()
	assert !hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert s.engine.history.undo_len() == 2
	assert tr_x(mut s, e) == 1
	s.history_end_group()
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 0
}

// sim.reset also ends the open group: afterwards, agent undos are not rejected.
fn test_sim_reset_clears_open_editor_group() {
	mut s := hist_server()
	defer {
		s.close()
	}
	s.history_begin_group()
	_ = hcall(mut s, rq(1, '"method":"sim.reset"'))
	f := spawn_at(mut s, 3)
	set_x(mut s, f, 9, .agent)
	// Undo after a write must be applied (applied true): the stack is not empty and the guard does not reject it.
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, f) == 3
}

// Cancel called outside handle_from (s.source defaults to agent); it must still appear as editor in the record (R4).
fn test_cancel_records_editor_source() {
	mut s := hist_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_hist_cancel_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = hcall(mut s, rq(1, '"method":"record.start"'))
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 2, .editor)
	s.history_cancel_group() or { panic(err) }
	_ = hcall(mut s, rq(2, '"method":"record.stop","params":{"path":"${path}"}'))
	rec := cmd.load_recording(path) or { panic(err) }
	n := rec.entries.len
	// The last record is the inverse write of the cancel (editor); before it, the forward editor write.
	assert rec.entries[n - 1].cmd.source == .editor
	assert rec.entries[n - 1].cmd.kind == .set_field
	assert rec.entries[n - 2].cmd.source == .editor
	assert tr_x(mut s, e) == 0
}

// With no editor group open, end does not touch the engine group: the request group does not close early.
fn test_unbalanced_end_group_keeps_request_group_open() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	// An outer layer (like the request group) is open; editor depth is 0.
	s.engine.history.begin_group()
	set_x(mut s, e, 4, .editor)
	s.history_end_group()
	assert s.engine.history.undo_len() == 1
	assert s.engine.history.staged().block_count() == 1
	s.engine.history.end_group()
	assert s.engine.history.undo_len() == 2
}

// Repeatedly undoing and redoing a Transform+Body spawn must keep the same step size every time: when the inverse block
// is a despawn, the commands of the restore block add nothing to it.
fn test_undo_redo_cycles_keep_step_size() {
	mut s := hist_server()
	defer {
		s.close()
	}
	_ = hcall(mut s, rq(1, '"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}'))
	start := content_snapshot(&s)
	first_undo := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
	first_redo := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
	for turn in 0 .. 20 {
		u := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
		assert u == first_undo, 'turn ${turn}: undo step ${u}, first ${first_undo}'
		r := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
		assert r == first_redo, 'turn ${turn}: redo step ${r}, first ${first_redo}'
	}
	assert content_snapshot(&s) == start
}

// In the component-add undo/redo loop the step must stay constant: the add block's sets are not inverted separately.
fn test_component_add_cycles_keep_step_size() {
	mut s := hist_server()
	defer {
		s.close()
	}
	_ = spawn_at(mut s, 3)
	_ = hcall(mut s, rq(2, '"method":"component.add","params":{"entity":0,"component":"Sprite","values":{"size":2}}'))
	start := content_snapshot(&s)
	first_undo := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
	first_redo := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
	for turn in 0 .. 20 {
		u := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
		assert u == first_undo, 'turn ${turn}: undo step ${u}, first ${first_undo}'
		r := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
		assert r == first_redo, 'turn ${turn}: redo step ${r}, first ${first_redo}'
	}
	assert content_snapshot(&s) == start
}

// Component removal loop: undo puts the component back with its values, redo removes it again; the step stays constant.
fn test_component_remove_cycles_keep_step_size() {
	mut s := hist_server()
	defer {
		s.close()
	}
	_ = spawn_at(mut s, 3)
	_ = hcall(mut s, rq(2, '"method":"component.add","params":{"entity":0,"component":"Sprite","values":{"size":2}}'))
	_ = hcall(mut s, rq(3, '"method":"component.remove","params":{"entity":0,"component":"Sprite"}'))
	start := content_snapshot(&s)
	first_undo := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
	first_redo := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
	for turn in 0 .. 20 {
		u := hpick(history_op(mut s, 'history.undo'), 'commands').f64()
		assert u == first_undo, 'turn ${turn}: undo step ${u}, first ${first_undo}'
		r := hpick(history_op(mut s, 'history.redo'), 'commands').f64()
		assert r == first_redo, 'turn ${turn}: redo step ${r}, first ${first_redo}'
	}
	assert content_snapshot(&s) == start
}

// The agent removes a component and a script adds the same component again; the add performed by the agent's undo
// fails.
// The failed addition must not arm the skip: the sets are captured, and redo puts back the previous content.
fn test_failed_head_add_still_captures_sets() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 3)
	_ = hcall(mut s, rq(2, '"method":"component.add","params":{"entity":${e},"component":"Sprite","values":{"size":2}}'))
	_ = hcall(mut s, rq(3, '"method":"component.remove","params":{"entity":${e},"component":"Sprite"}'))
	// A script command does not enter the history: it is pushed directly onto the Sim queue.
	s.engine.push(cmd.Command{
		kind:   .add_component
		source: .script
		entity: ecs.EntityID(e)
		comp:   ecs.sprite_id
	})
	_ = s.engine.flush()
	before := sprite_size(mut s, e)
	u := history_op(mut s, 'history.undo')
	assert hpick(u, 'applied').as_bool()
	assert hpick(u, 'failed').f64() == 1, 'a failed addition must be counted: ${hstr(u)}'
	assert sprite_size(mut s, e) == 2
	r := history_op(mut s, 'history.redo')
	assert hpick(r, 'applied').as_bool(), 'redo must not be lost: ${hstr(r)}'
	assert sprite_size(mut s, e) == before
}

// Sprite.size value (via entity.get).
fn sprite_size(mut s Server, e u64) f64 {
	resp := hcall(mut s, rq(1, '"method":"entity.get","params":{"entity":${e}}'))
	return hpick(hpick(hpick(hresult(resp), 'components'), 'Sprite'), 'size').f64()
}

fn set_y(mut s Server, e u64, y f64, src cmd.Source) {
	line := rq(1, '"method":"component.set","params":{"entity":${e},"component":"Transform","field":"y","value":${y}}')
	if src == .editor {
		_ = s.handle_from(line, .editor)
		return
	}
	_ = hcall(mut s, line)
}

fn tr_y(mut s Server, e u64) f64 {
	resp := hcall(mut s, rq(1, '"method":"entity.get","params":{"entity":${e}}'))
	return hpick(hpick(hpick(hresult(resp), 'components'), 'Transform'), 'y').f64()
}

// If the agent changes another field during an editor drag, cancel undoes only the editor's x; y stays.
fn test_agent_edit_during_editor_drag_survives_cancel() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 3, .editor)
	set_y(mut s, e, 5, .agent)
	s.history_cancel_group() or { panic(err) }
	assert tr_x(mut s, e) == 0
	assert tr_y(mut s, e) == 5
	// The agent's step stays on the stack as its own undo step.
	assert s.engine.history.undo_len() == 2
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_y(mut s, e) == 0
}

// If both sources change the same field, cancel writes the editor's starting value; the agent's step stays on the
// stack.
fn test_cancel_same_field_restores_editor_start_value() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 3, .editor)
	set_x(mut s, e, 4, .agent)
	s.history_cancel_group() or { panic(err) }
	assert tr_x(mut s, e) == 0
	assert s.engine.history.undo_len() == 2
	// Ordering result: the agent's step returns to the editor's intermediate value (3), not to the starting value (0).
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 3
}

// The agent group is already on the stack when the editor group closes, so the editor group is on top: the editor is
// undone first, then the agent.
fn test_agent_group_separate_during_editor_group() {
	mut s := hist_server()
	defer {
		s.close()
	}
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 3, .editor)
	set_y(mut s, e, 7, .agent)
	s.history_end_group()
	// spawn (1) + agent (1) + editor (1): the editor group is on top, with the agent group under it.
	assert s.engine.history.undo_len() == 3
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_x(mut s, e) == 0
	assert tr_y(mut s, e) == 7
	assert hpick(history_op(mut s, 'history.undo'), 'applied').as_bool()
	assert tr_y(mut s, e) == 0
}

// Cancel record: the inverse writes of the cancel are recorded only as editor-sourced.
fn test_cancel_record_has_only_editor_commands() {
	mut s := hist_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_hist_cancel_only_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = hcall(mut s, rq(1, '"method":"record.start"'))
	e := spawn_at(mut s, 0)
	s.history_begin_group()
	set_x(mut s, e, 3, .editor)
	set_y(mut s, e, 5, .agent)
	s.history_cancel_group() or { panic(err) }
	_ = hcall(mut s, rq(2, '"method":"record.stop","params":{"path":"${path}"}'))
	rec := cmd.load_recording(path) or { panic(err) }
	mut last_agent := -1
	for i, en in rec.entries {
		if en.cmd.source == .agent {
			last_agent = i
		}
	}
	assert last_agent >= 0
	// Cancel undoes only the editor's x write: exactly one record after the agent's, with x's start value (0).
	assert rec.entries.len - last_agent - 1 == 1
	rev := rec.entries[last_agent + 1].cmd
	assert rev.source == .editor
	assert rev.kind == .set_field
	assert rev.field == 0
	assert rev.value == 0
}
