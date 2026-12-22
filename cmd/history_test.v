module cmd

import ecs
import math
import memory

// Test environment: the world and the history are set up from the same region; the caller releases the region.
fn hist_env(cap u32, groups u32) (&u8, ecs.World, History) {
	reg := ecs.core_registry() or { panic('registry failed') }
	region := memory.reserve(1 << 20) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	w := ecs.World.new(mut a, &reg, 16) or { panic('World.new none') }
	h := History.new(mut a, &reg, cap, groups) or { panic('History.new none') }
	return region, w, h
}

// flush's single-command equivalent: capture, apply, record.
fn hist_step(mut h History, mut w ecs.World, c Command) ApplyResult {
	h.capture_before(&w, c)
	r := apply(mut w, c)
	h.commit_capture(r)
	return r
}

fn set_cmd(e ecs.EntityID, field u16, v f32) Command {
	return Command{
		kind:   .set_field
		source: .agent
		comp:   ecs.transform_id
		field:  field
		entity: e
		value:  hist_bits(v)
	}
}

fn test_set_field_inverse_restores_old_value() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.set_field(e, ecs.transform_id, 0, hist_bits(1.0)) == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 7.0)).status == .ok
	assert h.undo_len() == 1
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 1
	assert b[0].kind == .set_field
	assert b[0].value == hist_bits(1.0)
	for c in b {
		apply(mut w, c)
	}
	assert hist_f32(w.get_field(e, ecs.transform_id, 0) or { panic('get') }) == 1.0
}

fn test_add_inverse_is_remove() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	r := hist_step(mut h, mut w, Command{
		kind:   .add_component
		source: .agent
		comp:   ecs.sprite_id
		entity: e
	})
	assert r.status == .ok
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 1
	assert b[0].kind == .remove_component
	assert b[0].comp == ecs.sprite_id
	assert b[0].entity == e
}

fn test_remove_inverse_restores_fields() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.sprite_id) == .ok
	assert w.set_field(e, ecs.sprite_id, 0, hist_bits(2.0)) == .ok
	assert w.set_field(e, ecs.sprite_id, 1, hist_bits(0.25)) == .ok
	r := hist_step(mut h, mut w, Command{
		kind:   .remove_component
		source: .agent
		comp:   ecs.sprite_id
		entity: e
	})
	assert r.status == .ok
	assert !w.has(e, ecs.sprite_id)
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	// add + set for Sprite's 6 fields.
	assert b.len == 7
	for c in b {
		apply(mut w, c)
	}
	assert w.has(e, ecs.sprite_id)
	assert hist_f32(w.get_field(e, ecs.sprite_id, 0) or { panic('get') }) == 2.0
	assert hist_f32(w.get_field(e, ecs.sprite_id, 1) or { panic('get') }) == 0.25
}

fn test_spawn_inverse_is_despawn_of_new_id() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	r := hist_step(mut h, mut w, Command{
		kind:   .spawn
		source: .agent
	})
	assert r.status == .ok
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 1
	assert b[0].kind == .despawn
	assert b[0].entity == r.entity
}

// Despawn's inverse block: spawn (old id), an add for each component and a set with the old value for each field.
fn test_despawn_inverse_block_restores_all_components() {
	region, mut w, mut h := hist_env(32, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.add_component(e, ecs.sprite_id) == .ok
	assert w.set_field(e, ecs.transform_id, 0, hist_bits(3.5)) == .ok
	assert w.set_field(e, ecs.sprite_id, 0, hist_bits(2.0)) == .ok
	r := hist_step(mut h, mut w, Command{
		kind:   .despawn
		source: .agent
		entity: e
	})
	assert r.status == .ok
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 13
	assert b[0].kind == .spawn
	assert b[0].entity == e
	assert b[1].kind == .add_component
	assert b[1].comp == ecs.transform_id
	assert b[1].entity == e
	assert b[2].kind == .set_field
	assert b[2].field == 0
	assert b[2].value == hist_bits(3.5)
	assert b[6].kind == .add_component
	assert b[6].comp == ecs.sprite_id
	assert b[7].kind == .set_field
	assert b[7].value == hist_bits(2.0)
	for c in b {
		assert c.entity == e || c.kind == .spawn
	}
}

fn test_failed_command_not_captured() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.despawn(e)
	assert h.undo_len() == 0
	r := hist_step(mut h, mut w, set_cmd(e, 0, 1.0))
	assert r.status == .dead_entity
	assert h.undo_len() == 0
}

fn test_script_not_captured() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	mut c := set_cmd(e, 0, 1.0)
	c.source = .script
	assert hist_step(mut h, mut w, c).status == .ok
	assert h.undo_len() == 0
}

fn test_groups_and_reverse_block_order() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	assert hist_step(mut h, mut w, set_cmd(e, 0, 1.0)).status == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 2.0)).status == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 3.0)).status == .ok
	h.end_group()
	assert h.undo_len() == 1
	g := h.pop_undo() or { panic('pop') }
	assert g.block_count() == 3
	// Block 0 is the inverse of the last command: x went from 2.0 to 3.0, the old value is 2.0.
	assert g.block(0)[0].value == hist_bits(2.0)
	assert g.block(1)[0].value == hist_bits(1.0)
	assert g.block(2)[0].value == hist_bits(0.0)
}

fn test_new_group_clears_redo() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 5.0)).status == .ok
	g := h.pop_undo() or { panic('pop') }
	h.set_mode(.undoing)
	for c in g.block(0) {
		hist_step(mut h, mut w, c)
	}
	h.set_mode(.normal)
	assert h.redo_len() == 1
	assert h.undo_len() == 0
	assert hist_step(mut h, mut w, set_cmd(e, 0, 9.0)).status == .ok
	assert h.redo_len() == 0
	assert h.undo_len() == 1
}

// The ring holds 8 commands; in 12 single-command groups the oldest 4 groups are dropped.
fn test_ring_drops_oldest_group() {
	region, mut w, mut h := hist_env(8, 64)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	for i in 1 .. 13 {
		assert hist_step(mut h, mut w, set_cmd(e, 0, f32(i))).status == .ok
	}
	assert h.undo_len() == 8
	assert h.dropped_groups() == 4
	g := h.pop_undo() or { panic('pop') }
	// The newest group wrote to 12; the old value is 11.
	assert g.block(0)[0].value == hist_bits(11.0)
}

fn test_group_larger_than_capacity_dropped() {
	region, mut w, mut h := hist_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	for i in 1 .. 21 {
		hist_step(mut h, mut w, set_cmd(e, 0, f32(i)))
	}
	h.end_group()
	assert h.undo_len() == 0
	assert h.dropped_groups() == 1
	// After the overflow, the next small group runs normally.
	assert hist_step(mut h, mut w, set_cmd(e, 0, 99.0)).status == .ok
	assert h.undo_len() == 1
}

// Multi-command blocks do not wrap at the end of the ring: they fit contiguously with padding, and the slice gives the
// right contents.
fn test_block_contents_after_wrap() {
	region, mut w, mut h := hist_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.add_component(e, ecs.sprite_id) == .ok
	assert w.set_field(e, ecs.sprite_id, 0, hist_bits(2.0)) == .ok
	// Transform removal: 5 commands (add + 4 sets), Sprite removal: 7 commands (add + 6 sets). The second one wraps.
	assert hist_step(mut h, mut w, Command{
		kind:   .remove_component
		source: .agent
		comp:   ecs.transform_id
		entity: e
	}).status == .ok
	assert hist_step(mut h, mut w, Command{
		kind:   .remove_component
		source: .agent
		comp:   ecs.sprite_id
		entity: e
	}).status == .ok
	assert h.undo_len() == 1
	assert h.dropped_groups() == 1
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 7
	assert b[0].kind == .add_component
	assert b[0].comp == ecs.sprite_id
	assert b[1].kind == .set_field
	assert b[1].value == hist_bits(2.0)
}

fn test_remap_rewrites_both_stacks() {
	region, mut w, mut h := hist_env(32, 8)
	defer {
		memory.release(region)
	}
	r1 := hist_step(mut h, mut w, Command{ kind: .spawn, source: .agent })
	r2 := hist_step(mut h, mut w, Command{ kind: .spawn, source: .agent })
	// Undo the last spawn by applying its inverse block: a spawn with id r2 ends up in redo.
	g := h.pop_undo() or { panic('pop') }
	h.set_mode(.undoing)
	for c in g.block(0) {
		hist_step(mut h, mut w, c)
	}
	h.set_mode(.normal)
	new_id := ecs.make_entity(77, 0)
	h.remap(r2.entity, new_id)
	rg := h.pop_redo() or { panic('redo pop') }
	assert rg.block(0)[0].entity == new_id
	ug := h.pop_undo() or { panic('undo pop') }
	assert ug.block(0)[0].entity == r1.entity
}

fn test_clear_empties_both_stacks() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 4.0)).status == .ok
	h.clear()
	assert h.undo_len() == 0
	assert h.redo_len() == 0
}

fn hist_bits(f f32) u64 {
	return u64(math.f32_bits(f))
}

fn hist_f32(b u64) f32 {
	return math.f32_from_bits(u32(b))
}

// A large open group must not delete the previous completed group: G0 survives and can be undone.
fn test_oversized_group_keeps_older_group() {
	region, mut w, mut h := hist_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 1.0)).status == .ok
	h.begin_group()
	for i in 2 .. 22 {
		hist_step(mut h, mut w, set_cmd(e, 0, f32(i)))
	}
	h.end_group()
	assert h.undo_len() == 1
	assert h.dropped_groups() == 1
	g := h.pop_undo() or { panic('pop') }
	// G0 was a single set only: the old value is 0.0.
	assert g.block_count() == 1
	assert g.block(0)[0].value == hist_bits(0.0)
}

fn test_staged_group_readable_and_abandon() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	assert hist_step(mut h, mut w, set_cmd(e, 0, 4.0)).status == .ok
	assert hist_step(mut h, mut w, set_cmd(e, 0, 5.0)).status == .ok
	// The open group is readable: block(0) is the last block (old value 4.0), block(1) is the first (old value 0.0).
	st := h.staged()
	assert st.block_count() == 2
	assert st.block(0)[0].value == hist_bits(4.0)
	assert st.block(1)[0].value == hist_bits(0.0)
	assert !h.stage_overflowed()
	// The discarded group enters no stack and the depth is reset.
	h.abandon_group()
	assert h.undo_len() == 0
	assert h.redo_len() == 0
	assert h.staged().block_count() == 0
	h.end_group()
	// With capture off (off), commands do not enter history.
	h.set_mode(.off)
	assert hist_step(mut h, mut w, set_cmd(e, 0, 6.0)).status == .ok
	h.set_mode(.normal)
	assert h.undo_len() == 0
	assert h.staged().block_count() == 0
}

// When a restore block (spawn + add + set) is executed as one block, the captured inverse is only the despawn.
fn test_restore_block_inverse_is_single_despawn() {
	region, mut w, mut h := hist_env(32, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.add_component(e, ecs.sprite_id) == .ok
	assert w.set_field(e, ecs.transform_id, 0, hist_bits(3.5)) == .ok
	assert w.set_field(e, ecs.sprite_id, 0, hist_bits(2.0)) == .ok
	r := hist_step(mut h, mut w, Command{
		kind:   .despawn
		source: .agent
		entity: e
	})
	assert r.status == .ok
	// The ring view is copied before writing: the restore block runs on the copy.
	g := h.pop_undo() or { panic('pop') }
	mut restore := []Command{}
	for c in g.block(0) {
		restore << c
	}
	assert restore[0].kind == .spawn
	h.set_mode(.undoing)
	h.begin_group()
	h.begin_block()
	first := hist_step(mut h, mut w, restore[0])
	assert first.status == .ok
	for i in 1 .. restore.len {
		mut c := restore[i]
		if c.entity == restore[0].entity {
			c.entity = first.entity
		}
		_ = hist_step(mut h, mut w, c)
	}
	h.end_block()
	h.end_group()
	h.set_mode(.normal)
	redo := h.pop_redo() or { panic('redo pop') }
	assert redo.block_count() == 1
	b := redo.block(0)
	assert b.len == 1
	assert b[0].kind == .despawn
	assert b[0].entity == first.entity
}

// The inverse of each command in a block enters one block, applied in reverse order: two sets make one block, values 5
// then 1.
fn test_block_inverse_is_single_block() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	assert w.set_field(e, ecs.transform_id, 0, hist_bits(1)) == .ok
	h.begin_group()
	h.begin_block()
	_ = hist_step(mut h, mut w, set_cmd(e, 0, 5))
	_ = hist_step(mut h, mut w, set_cmd(e, 0, 7))
	h.end_block()
	h.end_group()
	g := h.pop_undo() or { panic('pop') }
	assert g.block_count() == 1
	b := g.block(0)
	assert b.len == 2
	assert b[0].value == hist_bits(5)
	assert b[1].value == hist_bits(1)
}

fn field_cmd(e ecs.EntityID, field u16, v f32, src Source) Command {
	return Command{
		kind:   .set_field
		source: src
		comp:   ecs.transform_id
		field:  field
		entity: e
		value:  hist_bits(v)
	}
}

// When an agent request is inside an open editor group, it sets up its own group: when the editor closes, the editor is
// on top of the stack and the agent below.
fn test_agent_group_separate_during_editor_group() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	assert hist_step(mut h, mut w, field_cmd(e, 0, 4.0, .editor)).status == .ok
	h.begin_request(true)
	assert hist_step(mut h, mut w, field_cmd(e, 1, 9.0, .agent)).status == .ok
	h.end_request()
	// The agent group is on the stack immediately; the editor group is still in the staging area.
	assert h.undo_len() == 1
	assert h.staged().block_count() == 1
	h.end_group()
	assert h.undo_len() == 2
	top := h.pop_undo() or { panic('pop top') }
	assert top.block(0)[0].field == 0
	bottom := h.pop_undo() or { panic('pop bottom') }
	assert bottom.block(0)[0].field == 1
}

// Overflow of the request group drops only its own staging area; the editor group stays intact.
fn test_request_overflow_does_not_touch_editor_group() {
	region, mut w, mut h := hist_env(4, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	assert hist_step(mut h, mut w, field_cmd(e, 0, 1.0, .editor)).status == .ok
	h.begin_request(true)
	for i in 0 .. 5 {
		assert hist_step(mut h, mut w, field_cmd(e, 1, f32(i + 1), .agent)).status == .ok
	}
	h.end_request()
	assert h.dropped_groups() == 1
	assert h.undo_len() == 0
	assert !h.stage_overflowed()
	assert h.staged().block_count() == 1
	h.end_group()
	assert h.undo_len() == 1
}

// With no editor group, the request group is a plain group (old behavior): the agent step enters the stack and the
// staging area is emptied.
fn test_request_group_without_editor_is_plain_group() {
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_request(true)
	assert hist_step(mut h, mut w, field_cmd(e, 0, 3.0, .agent)).status == .ok
	assert h.staged().block_count() == 1
	h.end_request()
	assert h.undo_len() == 1
	assert h.staged().block_count() == 0
}

// On the tick path the request group does not allocate (runs with track_heap; otherwise it is skipped).
fn test_request_group_capture_does_not_allocate() {
	if !memory.heap_tracking_enabled() {
		return
	}
	region, mut w, mut h := hist_env(16, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	h.begin_group()
	assert hist_step(mut h, mut w, field_cmd(e, 0, 1.0, .editor)).status == .ok
	before := memory.heap_alloc_count()
	for i in 0 .. 100 {
		h.begin_request(true)
		_ = hist_step(mut h, mut w, field_cmd(e, 1, f32(i), .agent))
		h.end_request()
	}
	assert memory.heap_alloc_count() == before
	h.end_group()
}

// A script component can go up to 16 fields; despawn's inverse block must fit the scratch upper bound.
fn test_despawn_undo_with_wide_script_component() {
	mut reg := ecs.core_registry() or { panic('registry failed') }
	mut fields := []ecs.FieldSchema{}
	for i in 0 .. ecs.max_fields {
		typ := match i % 4 {
			0 { ecs.FieldType.f32_ }
			1 { ecs.FieldType.i32_ }
			2 { ecs.FieldType.bool_ }
			else { ecs.FieldType.entity }
		}
		fields << ecs.default_field('f${i}', typ)
	}
	cid := reg.define('Wide', fields) or { panic(err) }
	region := memory.reserve(4 << 20) or { panic('reserve failed') }
	defer {
		memory.release(region)
	}
	mut a := memory.LinearArena.new(region, 4 << 20)
	mut w := ecs.World.new(mut a, &reg, 16) or { panic('World.new none') }
	assert (w.add_store(mut a, fields.map(it.typ)) or { panic(err) }) == cid
	mut h := History.new(mut a, &reg, 64, 8) or { panic('History.new none') }
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, cid) == .ok
	for i in 0 .. ecs.max_fields {
		assert w.set_field(e, cid, u16(i), u64(100 + i)) == .ok
	}
	assert hist_step(mut h, mut w, Command{
		kind:   .despawn
		source: .agent
		entity: e
	}).status == .ok
	g := h.pop_undo() or { panic('pop') }
	b := g.block(0)
	assert b.len == 2 + ecs.max_fields
	mut seen := 0
	for c in b {
		if c.kind == .set_field {
			assert c.comp == cid
			assert c.value == u64(100 + int(c.field))
			seen++
		}
	}
	assert seen == ecs.max_fields
}

// Editor-originated clone: undo deletes the clone, redo brings back a new entity with the same component values.
fn test_clone_undo_redo_roundtrip() {
	region, mut w, mut h := hist_env(32, 8)
	defer {
		memory.release(region)
	}
	t := w.spawn() or { panic('spawn') }
	assert w.add_component(t, ecs.transform_id) == .ok
	assert w.add_component(t, ecs.sprite_id) == .ok
	assert w.set_field(t, ecs.transform_id, 0, hist_bits(3.5)) == .ok
	assert w.set_field(t, ecs.sprite_id, 0, hist_bits(2.0)) == .ok
	r := hist_step(mut h, mut w, Command{ kind: .clone, source: .editor, entity: t })
	assert r.status == .ok && r.entity != t
	n := w.alive_count()
	// Undo: the inverse block is the clone's despawn.
	g := h.pop_undo() or { panic('pop') }
	mut inv := []Command{}
	for c in g.block(0) {
		inv << c
	}
	assert inv.len == 1 && inv[0].kind == .despawn && inv[0].entity == r.entity
	h.set_mode(.undoing)
	for c in inv {
		assert hist_step(mut h, mut w, c).status == .ok
	}
	h.set_mode(.normal)
	assert !w.is_alive(r.entity) && w.alive_count() == n - 1
	// Redo: the restore block (spawn + add + set), the inverse of despawn, is applied with the new id.
	rg := h.pop_redo() or { panic('redo pop') }
	mut restore := []Command{}
	for c in rg.block(0) {
		restore << c
	}
	assert restore[0].kind == .spawn
	first := apply(mut w, restore[0])
	assert first.status == .ok
	for i in 1 .. restore.len {
		mut c := restore[i]
		if c.entity == restore[0].entity {
			c.entity = first.entity
		}
		assert apply(mut w, c).status == .ok
	}
	assert w.alive_count() == n
	for comp in [ecs.transform_id, ecs.sprite_id] {
		for f in u16(0) .. w.store(comp).field_count() {
			assert w.get_field(first.entity, comp, f)? == w.get_field(t, comp, f)?
		}
	}
	assert w.get_field(first.entity, ecs.transform_id, 0)? == hist_bits(3.5)
}
