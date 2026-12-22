module protocol

import math
import ecs
import cmd
import memory
import os
import sim
import vscript

// An entity id is an integer in JSON and stays below 2^48 (index 32 bits, generation 16 bits).
const entity_id_limit = 281474976710656.0
const max_f32 = 3.4028234663852886e38
const symbol_limit = 4294967296.0

// A verified component write: the field index and the f32 bit pattern.
struct FieldWrite {
	field u16
mut:
	bits u64
}

// A component and its writes; spawn and component.add turn it into a queue entry.
struct Plan {
	comp u16
mut:
	writes []FieldWrite
}

// The schema.commands table: the params and result description for each method.
struct CommandDoc {
	method string
	params string
	result string
}

// The rule shared by the six path-taking methods (scene.load, scene.save, script.load {path}, record.stop, replay.run, capture.screenshot).
const root_rule = 'when --root is given, the path must be inside the root (absolute or plain relative, .. resolved, case-insensitive on Windows), otherwise 1014 path_outside_root; rejected: a drive-relative path (C:x), a drive-less root-relative path (\\x; it is resolved against the current drive and is rejected unless it falls inside the root), a reserved device name on Windows (CON, NUL, COM1 ...), and a path that contains ":" after its first two characters; symbolic links and junction points are not resolved; in a successful result, the returned path, io_error data.path and the compile error file are the normalized absolute path (1014 data.path shows the raw path that was sent); with no root there is no restriction'

// The JSON form of field values; it is shared across the docs lines of the commands that take a value.
const value_forms = 'value: f32 number (must be finite when written; entity.get and .vscene use the text "inf", "-inf", "nan" for infinite and NaN values), i32 integer, bool true/false, entity integer id or null, symbol integer 0..4294967295'

const command_docs = [
	CommandDoc{
		method: 'entity.spawn'
		params: '{"components"?: {"<Comp>": {"<field>": value}}}; ${value_forms}'
		result: '{"entity": id}; id values are valid only for the current world; after scene.load/sim.reset, old id values are invalid and may match another entity; Editor equivalent: Hierarchy → Add'
	},
	CommandDoc{
		method: 'entity.clone'
		params: '{"entity": id}'
		result: '{"entity": id}; all component and field values of the template (including prev_*) are copied to a new entity as they are, after the pending script commands are applied; an entity field that points to the template still points to the template in the copy; undone like entity.spawn; errors: -32602 the template is not alive, 1006 capacity; Editor equivalent: Hierarchy → Duplicate (Ctrl+D)'
	},
	CommandDoc{
		method: 'entity.despawn'
		params: '{"entity": id}'
		result: '{}; Editor equivalent: Hierarchy → Delete (Delete)'
	},
	CommandDoc{
		method: 'component.add'
		params: '{"entity": id, "component": "<Comp>", "values"?: {"<field>": value}}; ${value_forms}'
		result: '{}; Editor equivalent: Inspector → Add component'
	},
	CommandDoc{
		method: 'component.remove'
		params: '{"entity": id, "component": "<Comp>"}'
		result: '{}; Editor equivalent: Inspector → component header, trash icon'
	},
	CommandDoc{
		method: 'component.set'
		params: '{"entity": id, "component": "<Comp>", "field": "<field>", "value": value}; ${value_forms}'
		result: '{}; Editor equivalent: Inspector → fields; scene gizmo'
	},
	CommandDoc{
		method: 'entity.get'
		params: '{"entity": id}'
		result: '{"entity": id, "index": n, "generation": n, "components": {"<Comp>": {"<field>": value}}}; ${value_forms}; non-finite f32 values are returned as text; Editor equivalent: Inspector'
	},
	CommandDoc{
		method: 'query.entities'
		params: '{"with": ["<Comp>", ...], "limit"?: n}'
		result: '{"entities": [id, ...], "count": n}; in ascending index order; count is the total before the limit; Editor equivalent: Hierarchy'
	},
	CommandDoc{
		method: 'schema.components'
		params: 'none'
		result: '{"components": [{"id", "name", "script": bool, "fields": [{"name", "type": "f32"|"i32"|"bool"|"entity"|"symbol", "unit", "min", "max", "desc", "readonly"}]}]}; components with script true were defined with component.define; for bool, entity and symbol fields, min and max are null; Editor equivalent: Inspector → component schema'
	},
	CommandDoc{
		method: 'schema.commands'
		params: 'none'
		result: '{"commands": [{"method", "params", "result"}]}; Editor equivalent: Protocol → Command reference'
	},
	CommandDoc{
		method: 'sim.step'
		params: '{"n": 1..1000000}'
		result: '{"tick": n}; Editor equivalent: Toolbar → Step (F10)'
	},
	CommandDoc{
		method: 'sim.reset'
		params: 'none'
		result: '{}; resets the world, the queue, the recording and the history; loaded scripts are kept in the same load order (script_id does not change), and the runtime error ring is emptied; id values are valid only for the current world, after the reset old id values are invalid and may match another entity; 1008 while a recording is active; 1015 if the new world cannot be built while a script component exists (when the component stores exceed the script_component_bytes limit); Editor equivalent: Protocol → Reset world (with the confirmation strip)'
	},
	CommandDoc{
		method: 'component.define'
		params: '{"name": string, "fields": [{"name": string, "type": "f32"|"i32"|"bool"|"entity"|"symbol", "min"?: number, "max"?: number, "unit"?: string, "desc"?: string, "readonly"?: bool}]}'
		result: '{"id": n}; 1..16 fields; min and max only on f32 and i32 fields (an omitted bound defaults to the limit of the type\'s full range); an unknown key, an unknown type or an invalid name gives -32602; redefining with the same layout does nothing and returns the existing id; components are never removed (sim.reset and scene.load keep the definitions); 1008 while a recording is active; 1015 component_budget if the component arena or the 64-component limit is full; redefining with a different layout or a static component name gives 1016 component_conflict. Values in JSON: f32 number (finite when written; entity.get and .vscene use the text "inf", "-inf", "nan"), i32 integer in the i32 range, bool true/false, entity integer id (0..2^48-1) or null, symbol integer 0..4294967295; Editor equivalent: Scripts panel → load a @component script (no separate form)'
	},
	CommandDoc{
		method: 'sim.state_hash'
		params: 'none'
		result: '{"tick": n, "hash": "0x<16 hex>"}; Editor equivalent: Protocol → State hash'
	},
	CommandDoc{
		method: 'sim.physics_stats'
		params: 'none'
		result: '{"contacts", "dropped_contacts", "dynamic", "static_circles", "walls", "dropped_statics", "dropped_events" (contacts that do not fit in the on_collision event buffer), "dropped_spawn_events", "dropped_runtime_errors", "cell_size"}; counters for the last sim.step tick (dropped_spawn_events and dropped_runtime_errors are cumulative); Editor equivalent: Protocol → Physics stats'
	},
	CommandDoc{
		method: 'sim.pause'
		params: 'none'
		result: '{"paused": true}; the simulation stops advancing on its own, sim.step keeps working; Editor equivalent: Toolbar → Pause (F5)'
	},
	CommandDoc{
		method: 'sim.resume'
		params: 'none'
		result: '{"paused": false}; Editor equivalent: Toolbar → Play (F5)'
	},
	CommandDoc{
		method: 'capture.screenshot'
		params: '{"path": string}'
		result: '{"path", "width", "height"}; in a windowed run (vcore run and vcore editor; in the editor, if requested from the menu, the previous frame is written); 1013 in headless mode; ${root_rule}; Editor equivalent: Protocol → Screenshot…'
	},
	CommandDoc{
		method: 'history.undo'
		params: 'none'
		result: '{"applied": bool, "commands": n, "failed": n, "remap": [{"old": id, "new": id}]}; if it was not applied, applied is false and "reason": "empty" (an empty stack, not an error) or "editor_group_open" (rejected inside an open editor group); the reason field is present only when applied is false. Cancelling an open editor group (D1) only undoes editor writes; agent requests are their own undo steps. If two sources changed the same field, the cancel writes the editor\'s starting value and the agent\'s step stays on the stack; the undo order follows the order in which the groups were closed, so undoing an agent step on the same field can write the editor\'s intermediate value; Editor equivalent: Toolbar → Undo (Ctrl+Z)'
	},
	CommandDoc{
		method: 'history.redo'
		params: 'none'
		result: '{"applied": bool, "commands": n, "failed": n, "remap": [{"old": id, "new": id}]}; if it was not applied, applied is false and "reason": "empty" (an empty stack, not an error) or "editor_group_open" (rejected inside an open editor group); the reason field is present only when applied is false; Editor equivalent: Toolbar → Redo (Ctrl+Y)'
	},
	CommandDoc{
		method: 'record.start'
		params: 'none'
		result: '{}; works in any world: an exact snapshot of the current world and the tick are written to the recording; while a recording is active, scene.load and sim.reset are rejected; Editor equivalent: Protocol → Start recording'
	},
	CommandDoc{
		method: 'record.stop'
		params: '{"path": string, "allow_truncated"?: bool}; allow_truncated defaults to false; not a bool gives -32602 and nothing is stopped or written'
		result: '{"path", "commands", "end_tick", "hash"}; without allow_truncated an overflowed recording (the record capacity was full) gives 1010 and is not written, and it is stopped anyway; with allow_truncated true it is written up to the first dropped command: end_tick is that tick, commands counts the entries before it, "truncated" is true and "hash" is absent (the live hash of that tick was not kept, and the current hash would not match replay.run); with allow_truncated true and no overflow the result is the same with "truncated": false; a failed write keeps the recording active so that it can be retried; ${root_rule}; Editor equivalent: Protocol → Stop recording…'
	},
	CommandDoc{
		method: 'replay.run'
		params: '{"path": string}'
		result: '{"end_tick", "hash"}; a recording taken BEFORE a script.reload/script.load migration that changes a component layout may no longer be replayable (if the field counts and sizes in the recording do not match the current layout, 1010); the recording snapshot checks schema compatibility by field counts and sizes, not by field names; a mismatch is io_error (1010); if the number of components in the recording differs from this server\'s, it is also 1010 ("recording has N components, this server has M"): the recording requires the component definitions it was made with to exist in the same order (define them first, or load the script/scene, or use a fresh server); ${root_rule}; Editor equivalent: Protocol → Play recording…'
	},
	CommandDoc{
		method: 'scene.save'
		params: '{"path": string}'
		result: '{"path", "entities": n, "bytes": n}; the .vscene text is written atomically through <path>.tmp; if there is a script component, version 2 and the "components" schema are written; entity fields are written as the entity\'s index in the file (its 0-based position in the entities array), and a reference that is not alive or is null is written as null; on error it is io_error (1010) and the old file stays in place; saving again on a server that has other script components is round-trip safe in meaning but not byte for byte identical; ${root_rule}; Editor equivalent: Toolbar → Save (Ctrl+S)'
	},
	CommandDoc{
		method: 'scene.load'
		params: '{"path": string}'
		result: '{"entities": [id, ...]}; the file is fully validated, then the world is reset and built, and the history is cleared; loaded scripts are kept as in sim.reset, the error ring is emptied; id values are valid only for the current world, after scene.load old id values are invalid and may match another entity; entity fields in the file are entity indexes (0-based positions in the entities array) or null; a version 2 file defines the script components itself (the same name with the same layout is a no-op redefinition, a different layout or a static name gives 1016, the 64-component limit or the component arena gives 1015); errors: -32602 (format, type range, entity index out of range; declared min/max are not applied on load, the value the script wrote is loaded as is; for entity and field errors, data: entity_index, component, field), -32603 (out of memory), 1002 unknown component, 1003 unknown field, 1006 capacity, 1007 queue full, 1008 recording active, 1009 read-only field, 1010 io_error, 1014 path_outside_root; path rule: ${root_rule}; when a root is given, the 1024-byte limit applies to the absolute path; validation errors do not change the world; Editor equivalent: Toolbar → Open'
	},
		CommandDoc{
			method: 'script.load'
			params: '{"name": string, "source": string | "path": string}'
			result: '{"ok": bool, "script_id": n | null, "errors": [{"file", "line", "col", "len", "code", "message", "hint"}], "migrated": ["<Comp>", ...]}; if a script with the same name is already loaded, it is replaced in place through the same atomic path as script.reload and its script_id (the load order index) is kept; on a compile error, ok is false, nothing changes, and the previous version (if any) stays loaded; path follows the same path rule as scene.load (at most 1024 bytes; when a root is given, applied to the absolute path; if it cannot be read, io_error 1010); path rule: ${root_rule}; loading happens outside the tick; new @component definitions in the script are defined before the handlers, and a block with an identical layout is a no-op; when a script with the same name is reloaded, a block that changes the layout of a script component is a migration (migrated: names of the components whose layout changed; a script under a new name, or another script, that declares a different layout gives E_COMPONENT_CONFLICT): the queue is applied first, fields are kept by name+type match, new fields get their defaults (zero / null), new components are built in the same region and if they do not fit, 1015 and nothing changes, the history is cleared, entity ids and the tick are kept; other loaded scripts are recompiled from their stored sources, and if one cannot be compiled, ok is false and the error is returned with that script\'s file value (nothing changes); a core component name and a conflicting declaration in the same file give E_COMPONENT_CONFLICT, and if a component\'s field is used in the same file before its declaration, E_REDEFINE_AFTER_USE; component.define and version 2 scene.load still reject a different layout with 1016; components are never removed; RPC errors: 1008 (a recording is active and the script defines or changes the layout of a component; a load that changes only code is allowed during a recording), 1017 busy (a layout migration is needed while an editor edit is in progress), 1015 (component budget; on migration the old world is kept). Editor equivalent: Scripts panel → load'
		},
		CommandDoc{
			method: 'script.reload'
			params: '{"name": string}'
			result: 'the same result as script.load ({"ok", "script_id", "errors", "migrated"}); rereads the path the script was loaded from and passes it through the same atomic path as script.load {path} (a code change does not change the hash; a layout change is a migration and sim.state_hash may change); for a script loaded from inline source, -32602 ("loaded from source; resend with script.load"); a name that is not loaded gives -32602; an unreadable path gives io_error 1010; while a recording is active, a layout change or a new component definition gives 1008 (only a code change is allowed); 1017 if a layout migration is needed while an editor edit is open; when ok is false, nothing changes. Editor equivalent: Scripts panel → reload (and the file watcher)'
		},
		CommandDoc{
			method: 'script.unload'
			params: '{"name": string}'
			result: '{}; a name that is not loaded gives -32602; Editor equivalent: Scripts panel → unload'
		},
		CommandDoc{
			method: 'script.list'
			params: 'none'
			result: '{"scripts": [{"script_id": n, "name", "handlers": ["on_tick", ...], "source_hash": "0x<16 hex>", "path": string | null, "compile_errors": [{"file", "line", "col", "len", "code", "message", "hint"}], "missing": bool}]}; in load order; source_hash is the 64-bit FNV-1a value of the source; path is present only for a script loaded from a file (null for a script loaded from inline source, where script.reload is not possible); compile_errors are the compile errors of the last failed reload, and are [] after a successful load; missing (bool): the watched file does not exist; the loaded version keeps running; Editor equivalent: Scripts panel → list'
		},
		CommandDoc{
			method: 'script.errors'
			params: '{"since_tick"?: n}'
			result: '{"errors": [{"tick", "script", "kind": "error"|"info", "line", "col", "entity", "code"?, "message", "value"?}], "dropped": n}; records of kind "error" have a code (such as E_FUEL), and log records (kind "info") have a value (a number, bool, null or entity id); non-finite f64 values are returned as the text "inf", "-inf" and "nan" (null means only nil); from oldest to newest; Editor equivalent: Scripts panel → runtime errors'
		},
		CommandDoc{
			method: 'schema.script'
			params: 'none'
			result: '{"events", "statements", "expressions", "types", "builtins": [{"id", "name", "arity", "args", "ret", "desc"}], "error_codes": [{"code", "template", "desc"}], "opcodes": [{"name", "value", "format", "meaning"}]}; from the same tables as docs/vscript.md (vscript/reference.v); Editor equivalent: Scripts panel → error descriptions'
		},
]

// The protocol's method names (in command_docs order); the editor's parity table and the tests use this.
pub fn command_names() []string {
	mut out := []string{cap: command_docs.len}
	for d in command_docs {
		out << d.method
	}
	return out
}

fn (mut s Server) entity_spawn(p Val) !Val {
	comps := object_param(p, 'components')!
	plans := s.component_plans(s.reg(), comps, false)!
	defer {
		free_plans(plans)
	}
	e := s.spawn_planned(plans)!
	return kv('entity', num(f64(u64(e))))
}

// entity.clone: the same `.clone` command as the script builtin; every component and field bit is copied at the barrier.
fn (mut s Server) entity_clone(p Val) !Val {
	e := entity_param(p)!
	// Pending script commands land first: they can change or delete the template.
	if s.engine.flush() > 0 {
		s.changes++
	}
	if !s.engine.world.is_alive(e) {
		return invalid_params('entity ${u64(e)} is not alive')
	}
	r := s.commit_one(cmd.Command{
		kind:   .clone
		source: s.source
		entity: e
	})!
	return kv('entity', num(f64(u64(r.entity))))
}

// Produces the plans from an entity's component object (the common path of entity.spawn and scene.load); does not touch the world.
// On a duplicate key only the last value is valid. scene: .vscene values are accepted.
fn (s &Server) component_plans(reg &ecs.Registry, comps Val, scene bool) ![]Plan {
	mut plans := []Plan{cap: comps.child_count()}
	mut ok := false
	defer {
		if !ok {
			free_plans(plans)
		}
	}
	mut c := comps.first()
	for !c.is_nil() {
		name := c.key()
		if comps.is_last(c) {
			if !c.is_object() {
				d := hint_data('components.${name} must be an object of field values')
				d.set('component', str_val(name))
				return rpc_error(code_invalid_params, 'invalid params', d)
			}
			mut pl := s.plan_component(reg, name, c, scene)!
			seed_transform_prev(reg, mut pl)
			plans << pl
		}
		c = c.next()
	}
	s.check_queue_slots(plans)!
	ok = true
	return plans
}

// Spawn is one command, each component is an add, each field is a set: all of them must fit in the queue.
fn (s &Server) check_queue_slots(plans []Plan) ! {
	mut need := u64(1)
	for pl in plans {
		need += u64(1 + pl.writes.len)
	}
	if need > u64(s.cfg.queue_capacity) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('spawn needs ${need} queue slots but queue_capacity is ${s.cfg.queue_capacity}; spawn fewer components or start the server with a larger queue_capacity'))
	}
}

// Turns the plans into an entity: first spawn (it takes the id), then each component is an add, each field is a set.
// The caller checks in advance, with check_queue_slots, that the queue has room.
fn (mut s Server) spawn_planned(plans []Plan) !ecs.EntityID {
	// Spawn and component writes form one history block: the inverse is only despawn, and the undo block stays a single piece.
	s.engine.history.begin_block()
	defer {
		s.engine.history.end_block()
	}
	// A single command: commit_one, without allocating an array literal (heap).
	e := s.commit_one(cmd.Command{
		kind:   .spawn
		source: s.source
	})!.entity
	// Capacity up front: a growing array reallocates (the allocation counter counts this as a leak).
	mut slots := 0
	for pl in plans {
		slots += 1 + pl.writes.len
	}
	mut cmds := []cmd.Command{cap: slots}
	defer {
		unsafe { cmds.free() }
	}
	for pl in plans {
		cmds << cmd.Command{
			kind:   .add_component
			source: s.source
			entity: e
			comp:   pl.comp
		}
		for w in pl.writes {
			cmds << cmd.Command{
				kind:   .set_field
				source: s.source
				entity: e
				comp:   pl.comp
				field:  w.field
				value:  w.bits
			}
		}
	}
	if cmds.len > 0 {
		s.commit(cmds)!
	}
	return e
}

fn (mut s Server) entity_despawn(p Val) !Val {
	e := entity_param(p)!
	s.commit_one(cmd.Command{
		kind:   .despawn
		source: s.source
		entity: e
	})!
	return empty_object()
}

fn (mut s Server) component_add(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	values := object_param(p, 'values')!
	plan := s.plan_component(s.reg(), name, values, false)!
	defer {
		unsafe { plan.writes.free() }
	}
	// Rejects an existing component or a non-existent entity, so that sets cannot touch the wrong row.
	if !s.engine.world.is_alive(e) {
		return s.cmd_error(.dead_entity, cmd.Command{
			kind:   .add_component
			entity: e
			comp:   plan.comp
		})
	}
	if s.engine.world.has(e, plan.comp) {
		return s.cmd_error(.already_has, cmd.Command{
			kind:   .add_component
			entity: e
			comp:   plan.comp
		})
	}
	// Add and value writes form one history block: the inverse is only remove_component.
	s.engine.history.begin_block()
	defer {
		s.engine.history.end_block()
	}
	mut cmds := [
		cmd.Command{
			kind:   .add_component
			source: s.source
			entity: e
			comp:   plan.comp
		},
	]
	defer {
		unsafe { cmds.free() }
	}
	for w in plan.writes {
		cmds << cmd.Command{
			kind:   .set_field
			source: s.source
			entity: e
			comp:   plan.comp
			field:  w.field
			value:  w.bits
		}
	}
	s.commit(cmds)!
	return empty_object()
}

fn (mut s Server) component_remove(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	comp := s.component_id(name)!
	s.commit_one(cmd.Command{
		kind:   .remove_component
		source: s.source
		entity: e
		comp:   comp
	})!
	return empty_object()
}

fn (mut s Server) component_set(p Val) !Val {
	e := entity_param(p)!
	name := string_param(p, 'component')!
	fname := string_param(p, 'field')!
	v := p.get('value') or { return invalid_params('value is required: a value of the field\'s type') }
	comp := s.component_id(name)!
	schema := s.reg().component(comp) or {
		return status_error(.unknown_component, kv('component', str_val(name)))
	}
	w := s.field_write(name, schema, fname, v, false)!
	s.commit_one(cmd.Command{
		kind:   .set_field
		source: s.source
		entity: e
		comp:   comp
		field:  w.field
		value:  w.bits
	})!
	return empty_object()
}

fn (s &Server) entity_get(p Val) !Val {
	e := entity_param(p)!
	w := &s.engine.world
	if !w.is_alive(e) {
		return status_error(.dead_entity, kv('entity', num(f64(u64(e)))))
	}
	comps := obj()
	for id in u16(0) .. s.reg().count() {
		if !w.has(e, id) {
			continue
		}
		schema := s.reg().component(id) or { continue }
		fields := obj()
		for fi, f in schema.fields {
			bits := w.get_field(e, id, u16(fi)) or { continue }
			fields.set(f.name, field_json(f, bits))
		}
		comps.set(schema.name, fields)
	}
	out := obj()
	out.set('entity', num(f64(u64(e))))
	out.set('index', num(f64(e.index())))
	out.set('generation', num(f64(e.generation())))
	out.set('components', comps)
	return out
}

fn (s &Server) query_entities(p Val) !Val {
	wv := p.get('with') or { return invalid_params('with is required: an array of component names') }
	if !wv.is_array() {
		return invalid_params('with must be an array of component names')
	}
	mut ids := []u16{}
	defer {
		unsafe { ids.free() }
	}
	mut nc := wv.first()
	for !nc.is_nil() {
		if !nc.is_string() {
			return invalid_params('with must be an array of component names')
		}
		ids << s.component_id(nc.str())!
		nc = nc.next()
	}
	mut limit := max_int
	if _ := p.get('limit') {
		limit = int_param(p, 'limit', 0, max_int)!
	}
	w := &s.engine.world
	alloc := w.entities()
	out := arr()
	mut out_n := 0
	mut total := 0
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		mut all := true
		for cid in ids {
			if !w.has(e, cid) {
				all = false
				break
			}
		}
		if !all {
			continue
		}
		total++
		if out_n < limit {
			out.push(num(f64(u64(e))))
			out_n++
		}
	}
	res := obj()
	res.set('entities', out)
	res.set('count', num(f64(total)))
	return res
}

fn (s &Server) schema_components() !Val {
	list := arr()
	for id in u16(0) .. s.reg().count() {
		c := s.reg().component(id) or { continue }
		fields := arr()
		for f in c.fields {
			fo := obj()
			fo.set('name', str_val(f.name))
			fo.set('type', str_val(f.typ.name()))
			fo.set('unit', str_val(f.unit))
			// bool, entity and symbol fields have no range.
			numeric := f.typ == .f32_ || f.typ == .i32_
			fo.set('min', if numeric { num(f.min) } else { null_val() })
			fo.set('max', if numeric { num(f.max) } else { null_val() })
			fo.set('desc', str_val(f.desc))
			fo.set('readonly', bool_val(f.readonly))
			fields.push(fo)
		}
		co := obj()
		co.set('id', num(f64(int(c.id))))
		co.set('name', str_val(c.name))
		co.set('script', bool_val(c.script))
		co.set('fields', fields)
		list.push(co)
	}
	res := obj()
	res.set('components', list)
	return res
}

fn schema_commands() Val {
	list := arr()
	for d in command_docs {
		o := obj()
		o.set('method', str_val(d.method))
		o.set('params', str_val(d.params))
		o.set('result', str_val(d.result))
		list.push(o)
	}
	res := obj()
	res.set('commands', list)
	return res
}

fn (mut s Server) sim_step(p Val) !Val {
	n := int_param(p, 'n', 1, 1_000_000)!
	for _ in 0 .. n {
		s.engine.step()
	}
	// R6: a simulation step changes the world (it now differs from the saved file).
	s.changes += u64(n)
	return kv('tick', num(f64(u64(s.engine.tick()))))
}

// Builds the new engine without dropping the old one; if there is an error, the old engine stays in place. Peak memory briefly holds two Sim regions (plus script regions).
fn (mut s Server) sim_reset() !Val {
	s.sim_reset_with(s.reg())!
	return empty_object()
}

// Common reset: the new engine is built from the given registry (Sim.new clones it). reg may be the old engine's
// registry; since the old engine is released after the new one is built, the pointer stays valid up to that point.
fn (mut s Server) sim_reset_with(reg &ecs.Registry) ! {
	// A recording starts with a world snapshot, so the world cannot be replaced in the middle of it.
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before sim.reset')
	}
	// Loaded scripts are kept in the new engine (same load order); chunks are on the V heap. The name and chunk arrays
	// are built together (they stay aligned). The new engine is built without dropping the old one: if there is an error, the old engine stays in place.
	// Sim.free does not release chunks, so for a short time the two Sims may look at the same chunk arrays.
	mut names := []string{}
	mut chunks := []vscript.Chunk{}
	for n in s.engine.scripts() {
		ch := s.engine.script_chunk(n) or { continue }
		names << n
		chunks << ch
	}
	need := s.cfg.bytes_needed(reg)
	region := memory.reserve(need) or {
		return internal_error('sim.reset could not reserve ${need} bytes; the previous world is kept')
	}
	mut a := memory.LinearArena.new(region, need)
	mut engine := sim.Sim.new(mut a, reg, s.cfg) or {
		_ = memory.release(region)
		// When a script component exists, the only plausible reason is that its stores did not fit in script_component_bytes.
		if reg.static_count() < reg.count() {
			return rpc_error(code_component_budget, 'component budget', hint_data('script components do not fit script_component_bytes (${s.cfg.script_component_bytes}); the previous world is kept'))
		}
		return internal_error('sim.reset could not build the simulation; the previous world is kept')
	}
	for i, n in names {
		engine.load_script(n, chunks[i]) or {
			engine.free()
			_ = memory.release(region)
			return internal_error('sim.reset could not reload script ${n}: ${err.msg()}; the previous world is kept')
		}
	}
	s.engine.free()
	_ = memory.release(s.region)
	s.region = region
	s.engine = engine
	// The new engine's history is empty and its depth is 0: there is no open editor group any more.
	s.editor_depth = 0
	s.changes++
	s.world_gen++
}

// component.define: {"name", "fields": [{"name", "type", "min"?, "max"?, "unit"?, "desc"?, "readonly"?}]}.
fn (mut s Server) component_define(p Val) !Val {
	only_keys(p, ['name', 'fields'], 'params')!
	name := string_param(p, 'name')!
	fv := p.get('fields') or { return invalid_params('fields is required: an array of field objects') }
	if !fv.is_array() {
		return invalid_params('fields must be an array of field objects')
	}
	mut fields := []ecs.FieldSchema{cap: fv.child_count()}
	defer {
		unsafe { fields.free() }
	}
	mut c := fv.first()
	for !c.is_nil() {
		fields << field_schema_param(c)!
		c = c.next()
	}
	id := s.define_component(name, fields)!
	return kv('id', num(f64(id)))
}

// An unknown key gives -32602 (a typo is not silently ignored).
fn only_keys(v Val, allowed []string, what string) ! {
	mut c := v.first()
	for !c.is_nil() {
		if c.key() !in allowed {
			return invalid_params('unknown key "${c.key()}" in ${what}; allowed: ${allowed.join(', ')}')
		}
		c = c.next()
	}
}

// Constant array: no heap array is allocated on every call (load loop leak test).
const field_schema_keys = ['name', 'type', 'min', 'max', 'unit', 'desc', 'readonly']
const component_schema_keys = ['name', 'fields']

fn field_schema_param(v Val) !ecs.FieldSchema {
	if !v.is_object() {
		return invalid_params('each field must be an object')
	}
	only_keys(v, field_schema_keys, 'field')!
	fname := string_param(v, 'name')!
	tname := string_param(v, 'type')!
	typ := match tname {
		'f32' { ecs.FieldType.f32_ }
		'i32' { ecs.FieldType.i32_ }
		'bool' { ecs.FieldType.bool_ }
		'entity' { ecs.FieldType.entity }
		'symbol' { ecs.FieldType.symbol }
		else { return invalid_params('field type must be one of f32, i32, bool, entity, symbol; got "${tname}"') }
	}
	mut f := ecs.default_field(fname, typ)
	if mv := v.get('min') {
		if !mv.is_number() {
			return invalid_params('field ${fname}: min must be a number')
		}
		f.min = mv.f64()
		f.ranged = true
	}
	if mv := v.get('max') {
		if !mv.is_number() {
			return invalid_params('field ${fname}: max must be a number')
		}
		f.max = mv.f64()
		f.ranged = true
	}
	if uv := v.get('unit') {
		if !uv.is_string() {
			return invalid_params('field ${fname}: unit must be a string')
		}
		f.unit = uv.str()
	}
	if dv := v.get('desc') {
		if !dv.is_string() {
			return invalid_params('field ${fname}: desc must be a string')
		}
		f.desc = dv.str()
	}
	if rv := v.get('readonly') {
		if !rv.is_bool() {
			return invalid_params('field ${fname}: readonly must be true or false')
		}
		f.readonly = rv.as_bool()
	}
	return f
}

// Converts the Sim definition error to an RPC error: code 2 -> 1015, 3 -> 1016, others -32602.
fn define_error(err IError) RpcError {
	return match err.code() {
		sim.err_component_budget {
			rpc_error(code_component_budget, 'component budget', hint_data('${err.msg()}; script components are limited by the component arena and the 64-component cap'))
		}
		sim.err_component_conflict {
			rpc_error(code_component_conflict, 'component conflict', hint_data('${err.msg()}; components are never undefined: use a new name'))
		}
		else {
			invalid_params(err.msg())
		}
	}
}

// The only path for component definition (component.define, components declared by scripts): maps sim error codes to
// 1015/1016. Sim and the registry keep the strings, but the caller's strings live in the request arena: V heap copies
// are given for the definition; if no new component was added (same definition or an error), the copies are released.
fn (mut s Server) define_component(name string, fields []ecs.FieldSchema) !u16 {
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before defining components')
	}
	existed := s.reg().find(name) != none
	cname := name.clone()
	mut cf := fields.clone()
	for i in 0 .. cf.len {
		cf[i].name = cf[i].name.clone()
		cf[i].unit = cf[i].unit.clone()
		cf[i].desc = cf[i].desc.clone()
	}
	mut keep := false
	defer {
		if !keep {
			unsafe { cname.free() }
			for f in cf {
				unsafe {
					f.name.free()
					f.unit.free()
					f.desc.free()
				}
			}
		}
		unsafe { cf.free() }
	}
	id := s.engine.define_component(cname, cf) or { return define_error(err) }
	keep = !existed
	if keep {
		s.changes++
	}
	return id
}

// Whether the registered Input component is exactly the same as the layout of ecs.input_fields() (key() depends on the field order).
fn (s &Server) input_layout_ok(id u16) bool {
	old := s.reg().component(id) or { return false }
	return old.script && ecs.same_layout(old, ecs.ComponentSchema{
		name:   ecs.input_name
		fields: ecs.input_fields()
	})
}

// Wraps Sim.ensure_input: an undefined Input cannot be added while a recording is active (the define_component rule).
pub fn (mut s Server) ensure_input() !u16 {
	// If it is already defined with the same layout, it is a no-op (idempotent) even while a recording is active.
	if id := s.reg().find(ecs.input_name) {
		if s.input_layout_ok(id) {
			return id
		}
	}
	return s.define_component(ecs.input_name, ecs.input_fields())
}

fn (mut s Server) sim_pause() Val {
	s.is_paused = true
	return kv('paused', bool_val(true))
}

fn (mut s Server) sim_resume() Val {
	s.is_paused = false
	return kv('paused', bool_val(false))
}

// The hook comes from the window; in headless mode it does not exist and returns 1013.
fn (s &Server) capture_screenshot(p Val) !Val {
	path := s.path_param(p)!
	hook := s.capture or {
		return rpc_error(code_no_renderer, 'no renderer', hint_data('screenshots need a window: start vcore run'))
	}
	w, h := hook(path) or { return io_error(path, err.msg()) }
	res := obj()
	res.set('path', str_val(path))
	res.set('width', num(f64(w)))
	res.set('height', num(f64(h)))
	return res
}

fn (s &Server) sim_state_hash() Val {
	res := obj()
	res.set('tick', num(f64(u64(s.engine.tick()))))
	res.set('hash', hash_val(s.engine.state_hash()))
	return res
}

fn (s &Server) sim_physics_stats() Val {
	st := s.engine.physics_stats()
	res := obj()
	res.set('contacts', num(f64(st.contacts)))
	res.set('dropped_contacts', num(f64(st.dropped_contacts)))
	res.set('dynamic', num(f64(st.dynamic)))
	res.set('static_circles', num(f64(st.static_circles)))
	res.set('walls', num(f64(st.walls)))
	res.set('dropped_statics', num(f64(st.dropped_statics)))
	res.set('dropped_events', num(f64(st.dropped_events)))
	res.set('dropped_spawn_events', num(f64(s.engine.spawn_events_dropped())))
	res.set('dropped_runtime_errors', num(f64(s.engine.runtime_errors_dropped())))
	res.set('cell_size', num(f64(st.cell_size)))
	return res
}

fn (mut s Server) record_start() !Val {
	if s.engine.recorder.is_active() {
		return record_error('a recording is already active; call record.stop first')
	}
	s.engine.start_recording()
	return empty_object()
}

fn (mut s Server) record_stop(p Val) !Val {
	path := s.path_param(p)!
	mut allow_truncated := false
	if av := p.get('allow_truncated') {
		if !av.is_bool() {
			return invalid_params('allow_truncated must be true or false')
		}
		allow_truncated = av.as_bool()
	}
	if !s.engine.recorder.is_active() {
		return record_error('no recording is active; call record.start first')
	}
	tick := s.engine.tick()
	overflowed := s.engine.recorder.overflowed()
	// An overflowed recording is not written unless allow_truncated; it is stopped anyway so that the next record.start can run.
	if overflowed && !allow_truncated {
		s.engine.recorder.stop()
		return io_error(path, 'recording buffer overflowed; restart with a larger record capacity')
	}
	// The recording is not stopped without a successful write: on an I/O error the recording stays active and can be retried.
	end_tick := s.engine.recorder.save_truncated(path, s.cfg.capacity, tick) or {
		return io_error(path, 'could not write file; retry record.stop with another path')
	}
	s.engine.recorder.stop()
	res := obj()
	res.set('path', str_val(path))
	res.set('commands', num(f64(s.engine.recorder.saved_len())))
	res.set('end_tick', num(f64(end_tick)))
	if allow_truncated {
		res.set('truncated', bool_val(overflowed))
	}
	// A truncated recording has no hash: the live hash of the overflow tick was not kept.
	if !overflowed {
		res.set('hash', hash_val(s.engine.state_hash()))
	}
	return res
}

fn (s &Server) replay_run(p Val) !Val {
	path := s.path_param(p)!
	rec := cmd.load_recording(path) or {
		return io_error(path, 'recording could not be read or is malformed; record it again with record.start and record.stop')
	}
	if rec.capacity > s.cfg.capacity {
		return io_error(path, 'recording needs capacity ${rec.capacity}; start vcore with --capacity >= ${rec.capacity}')
	}
	// The snapshot's store count (header, offset 12) must match this server's: components are not deleted, only added.
	if rec.snapshot.len >= 16 {
		have := u32(rec.snapshot[12]) | u32(rec.snapshot[13]) << 8 | u32(rec.snapshot[14]) << 16 | u32(rec.snapshot[15]) << 24
		if have != u32(s.reg().count()) {
			return io_error(path, 'recording has ${have} components, this server has ${s.reg().count()}; replay needs the same component definitions in the same order (define them or load the script/scene first, or use a fresh server)')
		}
	}
	res := sim.replay(rec, s.reg()) or {
		msg := err.msg()
		// Only errors with the "replay diverged: " prefix show that the recording diverged; the others are internal server errors.
		// The snapshot could not be restored: from another build or a corrupt recording; it must be recorded again (1010).
		if msg.starts_with('replay snapshot rejected: ') {
			return io_error(path, 'recording from an incompatible build or corrupted; record it again with record.start and record.stop')
		}
		if msg.starts_with('replay diverged: ') {
			d := obj()
			d.set('path', str_val(path))
			d.set('hint', str_val(msg))
			return rpc_error(code_replay_diverged, 'replay diverged', d)
		}
		return internal_error(msg)
	}
	out := obj()
	out.set('end_tick', num(f64(u64(res.end_tick))))
	out.set('hash', hash_val(res.hash))
	return out
}

// Writes the world as .vscene text; the write is atomic (scene.v). It does not touch sim state and is outside the tick.
fn (s &Server) scene_save(p Val) !Val {
	path := s.path_param(p)!
	text := scene_text(s.world(), s.registry())
	defer {
		unsafe { text.free() }
	}
	save_scene_atomic(path, text) or {
		return io_error(path, 'could not write file; check that the folder exists and is writable, then retry scene.save')
	}
	res := obj()
	res.set('path', str_val(path))
	res.set('entities', num(f64(s.world().alive_count())))
	res.set('bytes', num(f64(text.len)))
	return res
}

// Loads a .vscene file: it is first fully validated, then the world is reset and built with commands.
// Parsing and validation run in their own arena, sized from the file size; the request arena holds the result array.
// The result array is built before the world is reset, so memory cannot run out after the reset.
fn (mut s Server) scene_load(p Val) !Val {
	path := s.path_param(p)!
	if path.len > last_path_cap {
		return invalid_params('scene path is longer than ${last_path_cap} bytes')
	}
	text := load_scene_text(path) or {
		return io_error(path, 'could not read file; check that the path exists and is readable, then retry scene.load')
	}
	defer {
		unsafe { text.free() }
	}
	req_off := arena_used()
	need := scene_arena_bytes(text.len)
	region := memory.reserve(need) or {
		return internal_error('scene.load could not reserve ${need} bytes for parsing; free memory and retry')
	}
	defer {
		_ = memory.release(region)
	}
	_ = arena_switch(region, need, 0)
	ents, mut sr := s.scene_parse(text) or {
		_ = arena_switch(s.req_region, request_arena_bytes(s.cfg), req_off)
		return rehome(err)
	}
	// Until the reset succeeds, the schema strings and the temporary registry belong to this function.
	mut reset_done := false
	defer {
		sr.release(reset_done)
	}
	// From here on the request arena is active; the parse region is read-only (it lives until release).
	_ = arena_switch(s.req_region, request_arena_bytes(s.cfg), req_off)
	n := ents.len()
	out := arr()
	for _ in 0 .. n {
		out.push(num(0))
	}
	if exhausted() {
		return invalid_params('scene has ${n} entities and the response does not fit the request arena; start the server with a larger capacity')
	}
	if s.engine.recorder.is_active() {
		return record_error('a recording is active; call record.stop before scene.load')
	}
	// The world is reset: tick 0, empty history and editor_depth 0 (same internal path as sim.reset); the new engine is
	// built from the temporary registry.
	s.sim_reset_with(&sr.reg)!
	reset_done = true
	// The reset builds a new engine (depth 0): the build is written inside a group, and its history is cleared at the end.
	s.engine.history.begin_group()
	defer {
		s.engine.history.end_group()
	}
	mut node := out.first()
	for i in 0 .. n {
		ent := ents.at(i) or { break }
		plans := s.scene_entity_plans(s.reg(), ent, i)!
		resolve_entity_refs(s.reg(), plans, n) or {
			free_plans(plans)
			return err
		}
		e := s.spawn_planned(plans) or {
			free_plans(plans)
			return err
		}
		free_plans(plans)
		// A placeholder node's value is changed in place: no memory is allocated, so the response arena cannot run short.
		node.set_num(f64(u64(e)))
		node = node.next()
	}
	// The setup commands may have been written to the history: the loaded scene is not a single undo step.
	s.engine.history.clear()
	s.loads++
	// An agent load is also adopted as a path by the editor (last_load_path).
	s.last_path_len = path.len
	for i in 0 .. path.len {
		s.last_path[i] = path[i]
	}
	res := obj()
	res.set('entities', out)
	return res
}

// Parse region size: cJSON nodes and keys are several times larger than the text; a factor of 32 and a 1 MiB base are enough.
fn scene_arena_bytes(text_len int) u64 {
	return u64(text_len) * 32 + u64(1) << 20
}

// Temporary registry built during loading: a copy of the engine's registry plus the new components from the file's
// schema. The strings of the new components are V heap copies (Registry.define stores the strings); owned holds their
// pointers. If the reset succeeds, the new engine points to them and they are permanent; otherwise release(false)
// releases them.
struct SceneRegistry {
mut:
	reg   ecs.Registry
	owned []voidptr
}

fn (mut sr SceneRegistry) release(kept bool) {
	if !kept {
		for p in sr.owned {
			unsafe { free(p) }
		}
	}
	unsafe { sr.owned.free() }
	sr.reg.free()
}

// V heap copy of the string; the empty string stays constant (it cannot be released).
fn (mut sr SceneRegistry) own(s string) string {
	c := s.clone()
	if c.len > 0 {
		// Growing does not release the old buffer (V leaks it without a GC): it is grown manually.
		if sr.owned.len == sr.owned.cap {
			mut bigger := []voidptr{cap: sr.owned.cap * 2 + 16}
			bigger << sr.owned
			unsafe { sr.owned.free() }
			sr.owned = bigger
		}
		sr.owned << voidptr(c.str)
	}
	return c
}

// Parses the text and fully validates it; does not touch the world. Returns: the entity array (in the parse region) and
// the temporary registry the entities are planned against (the caller owns it).
fn (s &Server) scene_parse(text string) !(Val, SceneRegistry) {
	doc := parse(text) or {
		if exhausted() {
			return invalid_params('scene file is too large to parse; split it or start the server with a larger capacity')
		}
		return invalid_params('file is not valid JSON; check the file or save it again with scene.save')
	}
	return s.scene_validate(doc)
}

// Moves the error into the request arena: when the parse region is released, the old nodes become invalid.
// The caller must have activated the request arena.
fn rehome(err IError) IError {
	if err is RpcError {
		return rpc_error(err.err_code, err.message, dup(err.data))
	}
	return err
}

// Validates the document; does not touch the world. In version 2 the "components" schema is defined in the temporary
// registry and entities are planned against that registry (the file also opens with components that are not yet
// defined). On error, the temporary registry is released.
fn (s &Server) scene_validate(doc Val) !(Val, SceneRegistry) {
	if !doc.is_object() {
		return invalid_params('scene must be a JSON object')
	}
	format := doc.get('format') or { null_val() }
	if !format.is_string() || format.str() != 'vscene' {
		return invalid_params('format must be "vscene"')
	}
	version := doc.get('version') or { null_val() }
	if !version.is_number() || (version.f64() != 1 && version.f64() != 2) {
		return invalid_params('version must be 1 or 2')
	}
	ents := doc.get('entities') or { null_val() }
	if !ents.is_array() {
		return invalid_params('entities must be an array of entity objects')
	}
	if u64(ents.len()) > u64(s.cfg.capacity) {
		return rpc_error(code_capacity_full, 'world capacity is full', hint_data('scene has ${ents.len()} entities but world capacity is ${s.cfg.capacity}; start the server with a larger capacity'))
	}
	mut sr := SceneRegistry{
		reg: s.reg().clone()
	}
	mut ok := false
	defer {
		if !ok {
			sr.release(false)
		}
	}
	if version.f64() == 2 {
		if cv := doc.get('components') {
			sr.define_schema(cv)!
		}
	}
	for i in 0 .. ents.len() {
		ent := ents.at(i) or { break }
		plans := s.scene_entity_plans(&sr.reg, ent, i)!
		resolve_entity_refs(&sr.reg, plans, ents.len()) or {
			free_plans(plans)
			return scene_error(i, err)
		}
		free_plans(plans)
	}
	ok = true
	return ents, sr
}

// Adds the schema array to the registry: an existing name must have the same layout (1016); a new name is defined with
// V heap copies.
fn (mut sr SceneRegistry) define_schema(cv Val) ! {
	if !cv.is_array() {
		return invalid_params('components must be an array of {"name", "fields"} objects')
	}
	mut seen := []string{}
	defer {
		unsafe { seen.free() }
	}
	for ci in 0 .. cv.len() {
		c := cv.at(ci) or { break }
		sr.define_one(c, mut seen)!
	}
}

fn (mut sr SceneRegistry) define_one(c Val, mut seen []string) ! {
	if !c.is_object() {
		return invalid_params('each entry of components must be an object')
	}
	only_keys(c, component_schema_keys, 'component schema')!
	name := string_param(c, 'name')!
	fv := c.get('fields') or { return invalid_params('component ${name}: fields is required') }
	if !fv.is_array() {
		return invalid_params('component ${name}: fields must be an array of field objects')
	}
	if name in seen {
		return invalid_params('component ${name} is defined twice in components')
	}
	seen << name
	mut fields := []ecs.FieldSchema{cap: fv.child_count()}
	defer {
		unsafe { fields.free() }
	}
	mut f := fv.first()
	for !f.is_nil() {
		fields << field_schema_param(f)!
		f = f.next()
	}
	if id := sr.reg.find(name) {
		old := sr.reg.component(id) or { return }
		cand := ecs.ComponentSchema{
			name:   name
			fields: fields
		}
		if !old.script || !ecs.same_layout(old, cand) {
			d := hint_data('scene defines component ${name} with a layout that differs from the registered one (or the name belongs to a built-in component); components are never redefined: load into a fresh server or rename it')
			d.set('component', str_val(name))
			return rpc_error(code_component_conflict, 'component conflict', d)
		}
		return
	}
	if sr.reg.count() >= ecs.max_components {
		return rpc_error(code_component_budget, 'component budget', hint_data('scene needs more than ${ecs.max_components} components in total; script components are limited by the 64-component cap'))
	}
	cname := sr.own(name)
	mut cf := fields.clone()
	defer {
		unsafe { cf.free() }
	}
	for i in 0 .. cf.len {
		cf[i].name = sr.own(cf[i].name)
		cf[i].unit = sr.own(cf[i].unit)
		cf[i].desc = sr.own(cf[i].desc)
	}
	sr.reg.define(cname, cf) or { return invalid_params(err.msg()) }
}

// In .vscene an entity field is the entity's index in the file (0 <= k < n) or null. Loading spawns in order in the
// fresh world (id = index, generation 0): the index is converted to that entity's id. An out-of-range index gives
// -32602.
fn resolve_entity_refs(reg &ecs.Registry, plans []Plan, n int) ! {
	for pl in plans {
		schema := reg.component(pl.comp) or { continue }
		for i in 0 .. pl.writes.len {
			if schema.fields[pl.writes[i].field].typ != .entity || pl.writes[i].bits == u64(ecs.null_entity) {
				continue
			}
			k := pl.writes[i].bits
			if k >= u64(n) {
				d := component_field_ref(schema.name, schema.fields[pl.writes[i].field].name)
				d.set('hint', str_val('entity fields in a .vscene are the 0-based position of an entity in the file (0..${n - 1}) or null'))
				return rpc_error(code_invalid_params, 'invalid params', d)
			}
			unsafe {
				pl.writes[i].bits = u64(ecs.make_entity(u32(k), 0))
			}
		}
	}
}

// Plans of a single entity; does not touch the world. An error carries the entity index.
fn (s &Server) scene_entity_plans(reg &ecs.Registry, ent Val, index int) ![]Plan {
	comps := ent.get('components') or {
		return scene_error(index, invalid_params('components is required: an object of component values'))
	}
	if !comps.is_object() {
		return scene_error(index, invalid_params('components must be an object of component values'))
	}
	return s.component_plans(reg, comps, true) or { return scene_error(index, err) }
}

// Adds the entity index to the error data.
fn scene_error(index int, err IError) IError {
	if err is RpcError {
		d := err.data
		d.set('entity_index', num(f64(index)))
		return rpc_error(err.err_code, err.message, d)
	}
	return err
}

// Converts a component name to its registry id; 1002 if there is none.
fn (s &Server) component_id(name string) !u16 {
	return s.reg().find(name) or { return status_error(.unknown_component, kv('component', str_val(name))) }
}

// Validates the values and produces a Plan without touching the world. Order: name, field name, readonly, type, value.
// On a duplicate key only the last value is taken. scene_values: .vscene values (text such as "nan") are accepted.
fn (s &Server) plan_component(reg &ecs.Registry, name string, values Val, scene_values bool) !Plan {
	id := reg.find(name) or { return status_error(.unknown_component, kv('component', str_val(name))) }
	schema := reg.component(id) or {
		return status_error(.unknown_component, kv('component', str_val(name)))
	}
	// +2: the Transform's prev_x/prev_y seed (seed_transform_prev) adds at most two writes.
	mut writes := []FieldWrite{cap: values.child_count() + 2}
	mut ok := false
	defer {
		if !ok {
			unsafe { writes.free() }
		}
	}
	mut c := values.first()
	for !c.is_nil() {
		if values.is_last(c) {
			writes << s.field_write(name, schema, c.key(), c, scene_values)!
		}
		c = c.next()
	}
	ok = true
	return Plan{
		comp:   id
		writes: writes
	}
}

// On a spawn that is given a Transform, seeds prev_x/prev_y from x/y: interpolation does not jump on the first frame.
// Internal write: the prev fields are readonly at the protocol entry, but this path does not go through field_write.
fn seed_transform_prev(reg &ecs.Registry, mut pl Plan) {
	if pl.comp != ecs.transform_id {
		return
	}
	schema := reg.component(pl.comp) or { return }
	xi := schema.field_index('x') or { return }
	yi := schema.field_index('y') or { return }
	pxi := schema.field_index('prev_x') or { return }
	pyi := schema.field_index('prev_y') or { return }
	// Omitted x/y stay 0: the component default is also the 0 bit pattern.
	mut xb := u64(0)
	mut yb := u64(0)
	for w in pl.writes {
		if w.field == xi {
			xb = w.bits
		} else if w.field == yi {
			yb = w.bits
		}
	}
	pl.writes << FieldWrite{ field: pxi, bits: xb }
	pl.writes << FieldWrite{ field: pyi, bits: yb }
}

// Validates a single field write: field name, readonly, type, range.
// scene: .vscene values. A declared min/max is enforced only on protocol writes; in a scene every value that matches
// its type (including an i32 out of range and a non-finite f32) is accepted, because a script can write out of range
// and a saved scene must stay loadable.
fn (s &Server) field_write(name string, schema ecs.ComponentSchema, fname string, v Val, scene bool) !FieldWrite {
	fi := schema.field_index(fname) or {
		return status_error(.unknown_field, component_field_ref(name, fname))
	}
	f := schema.fields[fi]
	if f.readonly {
		d := component_field_ref(name, fname)
		d.set('hint', str_val('${name}.${fname} is maintained by the system and cannot be set'))
		return rpc_error(code_readonly_field, 'readonly field', d)
	}
	match f.typ {
		.f32_ {
			if scene && v.is_string() {
				special := scene_nonfinite(v) or { return finite_error(name, fname) }
				return FieldWrite{
					field: u16(fi)
					bits:  u64(math.f32_bits(f32(special)))
				}
			}
			bits := f32_bits(v) or { return finite_error(name, fname) }
			x := v.f64()
			if !scene && ((f.ranged && x != x) || x < f.min || x > f.max) {
				return range_error(name, fname, f)
			}
			return FieldWrite{
				field: u16(fi)
				bits:  bits
			}
		}
		.i32_ {
			if !v.is_number() {
				return type_error(name, fname, 'an integer')
			}
			x := v.f64()
			// NaN and infinity are also rejected here (x != floor(x) or out of range).
			if x != math.floor(x) {
				return type_error(name, fname, 'an integer')
			}
			// Regardless of the declared bound: a value outside i32 is not silently truncated.
			if (!scene && (x < f.min || x > f.max)) || x < -2147483648.0 || x > 2147483647.0 {
				return range_error(name, fname, f)
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(u32(i32(x)))
			}
		}
		.bool_ {
			if !v.is_bool() {
				return type_error(name, fname, 'true or false')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  if v.as_bool() { u64(1) } else { u64(0) }
			}
		}
		.entity {
			if v.is_null() {
				return FieldWrite{
					field: u16(fi)
					bits:  u64(ecs.null_entity)
				}
			}
			if !v.is_number() {
				return type_error(name, fname, 'an entity id (integer below 2^48) or null')
			}
			x := v.f64()
			if x < 0 || x >= entity_id_limit || x != math.floor(x) {
				return type_error(name, fname, 'an entity id (integer below 2^48) or null')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(x)
			}
		}
		.symbol {
			if !v.is_number() {
				return type_error(name, fname, 'an integer from 0 to 4294967295')
			}
			x := v.f64()
			if x < 0 || x >= symbol_limit || x != math.floor(x) {
				return type_error(name, fname, 'an integer from 0 to 4294967295')
			}
			return FieldWrite{
				field: u16(fi)
				bits:  u64(x)
			}
		}
	}
}

// Type mismatch or format error: -32602, with the component and field name.
fn type_error(name string, fname string, want string) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be ${want}'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

// The JSON form of a field's bits: f32 number ("inf"/"nan" text), i32 integer, bool true/false,
// entity integer id or null (null_entity), symbol integer. Every reader uses this.
fn field_json(f ecs.FieldSchema, bits u64) Val {
	return match f.typ {
		.f32_ { f32_json(bits) }
		.i32_ { num(f64(i32(u32(bits)))) }
		.bool_ { bool_val(u32(bits) != 0) }
		.entity { if bits == u64(ecs.null_entity) { null_val() } else { num(f64(bits)) } }
		.symbol { num(f64(u32(bits))) }
	}
}

// A non-finite or non-numeric value: -32602, with the component and field name (in the scene path the entity index is added with scene_error).
fn finite_error(name string, fname string) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be a finite number'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

fn range_error(name string, fname string, f ecs.FieldSchema) RpcError {
	d := component_field_ref(name, fname)
	d.set('hint', str_val('${name}.${fname} must be in [${range_text(f.min)}, ${range_text(f.max)}]'))
	return rpc_error(code_invalid_params, 'invalid params', d)
}

// Infinity and NaN values are written as text in .vscene; the three known texts are converted to f64.
fn scene_nonfinite(v Val) ?f64 {
	if !v.is_string() {
		return none
	}
	if v.str() == 'nan' {
		return math.nan()
	}
	if v.str() == 'inf' {
		return math.inf(1)
	}
	if v.str() == '-inf' {
		return math.inf(-1)
	}
	return none
}

// Queues the commands and applies them with a single flush. The first result that is not ok becomes the error.
// Capacity is checked before the commands: a half-finished queue does not leak into the next request.
// Pending script commands are flushed first; the mark() base is still read (it is 0 but stays correct).
fn (mut s Server) commit(cmds []cmd.Command) ! {
	// Pending script commands are applied first (they are already the first ones applied): a full queue must not lock writes.
	if s.engine.flush() > 0 {
		s.changes++
	}
	base := s.engine.queue.mark()
	if i64(cmds.len) > i64(s.cfg.queue_capacity) - i64(base) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('request needs ${cmds.len} queue slots but queue_capacity is ${s.cfg.queue_capacity} (${base} pending script commands)'))
	}
	for c in cmds {
		match s.engine.push(c) {
			.ok {}
			.full {
				return rpc_error(code_queue_full, 'command queue is full', hint_data('command queue rejected a command; retry the request'))
			}
			.bad_source {
				return rpc_error(code_invalid_command, 'invalid command', hint_data('command source is not valid'))
			}
		}
	}
	_ = s.engine.flush()
	// The queue applies each command: every successful result is counted, and the error comes from the first failing
	// command.
	mut first := -1
	for i in 0 .. cmds.len {
		if s.engine.queue.result(base + u32(i)).status == .ok {
			s.changes++
		} else if first < 0 {
			first = i
		}
	}
	if first >= 0 {
		return s.cmd_error(s.engine.queue.result(base + u32(first)).status, cmds[first])
	}
}

// The single-command form of commit: it does no array allocation; its checks are the same as commit's. It returns the command's result.
fn (mut s Server) commit_one(c cmd.Command) !cmd.ApplyResult {
	if 1 > int(s.cfg.queue_capacity) {
		return rpc_error(code_queue_full, 'command queue is full', hint_data('request needs 1 queue slots but queue_capacity is ${s.cfg.queue_capacity}'))
	}
	// see commit
	if s.engine.flush() > 0 {
		s.changes++
	}
	base := s.engine.queue.mark()
	match s.engine.push(c) {
		.ok {}
		.full {
			return rpc_error(code_queue_full, 'command queue is full', hint_data('command queue rejected a command; retry the request'))
		}
		.bad_source {
			return rpc_error(code_invalid_command, 'invalid command', hint_data('command source is not valid'))
		}
	}
	_ = s.engine.flush()
	r := s.engine.queue.result(base)
	if r.status != .ok {
		return s.cmd_error(r.status, c)
	}
	s.changes++
	return r
}

// Encodes a command error with the entity, component and field context.
fn (s &Server) cmd_error(st ecs.Status, c cmd.Command) RpcError {
	refs := obj()
	if c.kind != .spawn {
		refs.set('entity', num(f64(u64(c.entity))))
	}
	if c.kind in [.add_component, .remove_component, .set_field] {
		if schema := s.reg().component(c.comp) {
			refs.set('component', str_val(schema.name))
			if c.kind == .set_field && int(c.field) < schema.fields.len {
				refs.set('field', str_val(schema.fields[c.field].name))
			}
		}
	}
	return status_error(st, refs)
}

// An object-type parameter; nil if absent (read as an empty object). A wrong type gives -32602.
fn object_param(p Val, key string) !Val {
	v := p.get(key) or { return Val{} }
	if !v.is_object() {
		return invalid_params('${key} must be an object')
	}
	return v
}

fn string_param(p Val, key string) !string {
	v := p.get(key) or { return invalid_params('${key} is required') }
	if !v.is_string() {
		return invalid_params('${key} must be a string')
	}
	return v.str()
}

// Entity id: a JSON integer, 0 <= x < 2^48.
fn entity_param(p Val) !ecs.EntityID {
	v := p.get('entity') or { return invalid_params('entity is required: a non-negative integer id') }
	if !v.is_number() {
		return invalid_params('entity must be a non-negative integer id')
	}
	x := v.f64()
	if x < 0 || x >= entity_id_limit || x != math.floor(x) {
		return invalid_params('entity must be a non-negative integer id below 2^48')
	}
	return ecs.EntityID(u64(x))
}

// Integer parameter; it must be in the range [lo, hi].
fn int_param(p Val, key string, lo int, hi int) !int {
	v := p.get(key) or { return invalid_params('${key} is required') }
	if !v.is_number() {
		return invalid_params('${key} must be an integer')
	}
	x := v.f64()
	if x != math.floor(x) || x < f64(lo) || x > f64(hi) {
		return invalid_params('${key} must be an integer from ${lo} to ${hi}')
	}
	return int(x)
}

// If the JSON number is within the f32 range and finite, returns its bit pattern.
fn f32_bits(v Val) ?u64 {
	if !v.is_number() {
		return none
	}
	x := v.f64()
	if x > max_f32 || x < -max_f32 {
		return none
	}
	return u64(math.f32_bits(f32(x)))
}

// The JSON value of an f32 bit pattern: a finite number as a number, infinity and NaN as text ("inf", "-inf", "nan").
// JSON has no inf/NaN; a field overflow (for example after movement) leaves through this path.
fn f32_json(bits u64) Val {
	x := f64(math.f32_from_bits(u32(bits)))
	if x != x {
		return str_val('nan')
	}
	if x > max_f32 {
		return str_val('inf')
	}
	if x < -max_f32 {
		return str_val('-inf')
	}
	return num(x)
}

// Integer limits are written in the "0" form; fractional values are written as they are.
fn range_text(x f64) string {
	if x == math.floor(x) {
		return '${i64(x)}'
	}
	return '${x}'
}

// "0x" + 16 hex: the buffer is built on the stack and copied to the arena (string interpolation allocates).
fn hash_val(h u64) Val {
	mut buf := [19]u8{}
	digits := '0123456789abcdef'
	buf[0] = `0`
	buf[1] = `x`
	for i in 0 .. 16 {
		buf[2 + i] = digits[int((h >> u64(60 - 4 * i)) & 0xf)]
	}
	// buf[18] stays NUL: cJSON_CreateString finds the length with strlen.
	return str_val(unsafe { tos(&u8(&buf[0]), 18) })
}

fn empty_object() Val {
	return obj()
}

// A single-key object; for the error context (entity, component ...).
fn kv(key string, x Val) Val {
	o := obj()
	o.set(key, x)
	return o
}

fn component_field_ref(name string, fname string) Val {
	o := obj()
	o.set('component', str_val(name))
	o.set('field', str_val(fname))
	return o
}

fn record_error(hint string) RpcError {
	return rpc_error(code_record_state, 'record state', hint_data(hint))
}

// Sets the path root (empty: no restriction). The root is stored absolute and normalized; it is called once.
// A drive-relative path or a directory that does not exist is rejected (a misspelled root must not silently turn every path into 1014).
pub fn (mut s Server) set_root(dir string) ! {
	if dir == '' {
		s.root = ''
		return
	}
	if is_drive_relative(dir) {
		return error('--root ${dir}: a drive-relative path is not allowed (C:x); give an absolute or plain relative path')
	}
	abs := os.abs_path(dir)
	if !os.is_dir(abs) {
		return error('--root ${dir}: directory does not exist')
	}
	s.root = abs
}

// The single path reader for every method that takes a path: it reads the "path" parameter; if there is no root it is returned as is; if there is one,
// it must be inside the root and the file call gets the NORMAL ABSOLUTE path (checked path = opened path); otherwise 1014.
fn (s &Server) path_param(p Val) !string {
	path := string_param(p, 'path')!
	if s.root == '' {
		return path
	}
	return resolve_in_root(s.root, path) or {
		d := obj()
		d.set('path', str_val(path))
		d.set('root', str_val(s.root))
		d.set('hint', str_val('path must be inside the server root as an absolute or plain relative path (not drive-relative like C:x or drive-less like \\x, no reserved device names, no colon after the drive); give a path under the root directory'))
		return rpc_error(code_path_outside_root, 'path outside root', d)
	}
}

// File error: the path and a hint.
fn io_error(path string, hint string) RpcError {
	d := obj()
	d.set('path', str_val(path))
	d.set('hint', str_val(hint))
	return rpc_error(code_io_error, 'io error', d)
}

// Frees the arrays of the allocated plans (called at the end of the request).
fn free_plans(plans []Plan) {
	for pl in plans {
		unsafe { pl.writes.free() }
	}
	unsafe { plans.free() }
}
