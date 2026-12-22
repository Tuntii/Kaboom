module protocol

import ecs

// JSON-RPC 2.0 standard codes.
pub const code_parse = -32700
pub const code_invalid_request = -32600
pub const code_method_not_found = -32601
pub const code_invalid_params = -32602
// Unexpected internal server error; by design it is not reached on the normal path.
pub const code_internal = -32603

// Engine codes. 1012 is not in the spec table; it was added for ecs.Status.invalid_command.
pub const code_dead_entity = 1001
pub const code_unknown_component = 1002
pub const code_unknown_field = 1003
pub const code_already_has = 1004
pub const code_missing_component = 1005
pub const code_capacity_full = 1006
pub const code_queue_full = 1007
pub const code_record_state = 1008
pub const code_readonly_field = 1009
pub const code_io_error = 1010
pub const code_replay_diverged = 1011
pub const code_invalid_command = 1012
// No window (headless): a screenshot cannot be taken.
pub const code_no_renderer = 1013
// When --root is given, paths outside the root are rejected: scene.load, scene.save, script.load {path}, record.stop, replay.run and capture.screenshot.
pub const code_path_outside_root = 1014
// component.define, script.load (@component), script.reload/script.load layout migration (if it does not fit the new region, the old world is kept), scene.load (version 2 schema) and sim.reset (if the script component stores do not fit the new world):
// the component arena or the 64-component limit is full.
pub const code_component_budget = 1015
// component.define and scene.load (version 2 schema): an attempt to define an existing name with a different layout (or
// to use a static component name).
// script.load/script.reload may change the layout of the component of a script already loaded under the same name (migration); a core name, a conflict within the same file, or a different-layout declaration from another script returns as an E_COMPONENT_CONFLICT compile error, not as 1016.
pub const code_component_conflict = 1016
// script.reload / script.load: a layout migration is not possible while an editor edit (history_begin_group) is open;
// it is retried when the group closes.
pub const code_busy = 1017

// Structured error: it carries a code, a message and data so that the agent can correct its own error.
// data is an object node and lives in the request arena.
pub struct RpcError {
pub:
	err_code int
	message  string
	data     Val
}

pub fn (e RpcError) msg() string {
	return e.message
}

pub fn (e RpcError) code() int {
	return e.err_code
}

// data always contains a hint; if the related entity, component and field exist, they are added too.
pub fn rpc_error(code int, message string, data Val) RpcError {
	return RpcError{
		err_code: code
		message:  message
		data:     data
	}
}

// A data object that carries only the hint field.
fn hint_data(hint string) Val {
	o := obj()
	o.set('hint', str_val(hint))
	return o
}

fn invalid_request(hint string) RpcError {
	return rpc_error(code_invalid_request, 'invalid request', hint_data(hint))
}

fn internal_error(hint string) RpcError {
	return rpc_error(code_internal, 'internal error', hint_data(hint))
}

pub fn invalid_params(hint string) RpcError {
	return rpc_error(code_invalid_params, 'invalid params', hint_data(hint))
}

// ecs.Status -> JSON-RPC code. ok does not reach this path; if it does, it is an internal server error.
fn status_code(st ecs.Status) int {
	return match st {
		.dead_entity { code_dead_entity }
		.unknown_component { code_unknown_component }
		.unknown_field { code_unknown_field }
		.already_has { code_already_has }
		.missing_component { code_missing_component }
		.capacity_full { code_capacity_full }
		.invalid_command { code_invalid_command }
		else { code_internal }
	}
}

fn status_hint(st ecs.Status) string {
	return match st {
		.dead_entity {
			'entity is not alive: it was despawned or the handle is stale; use query.entities for live ids'
		}
		.unknown_component {
			'no component with this name; see schema.components'
		}
		.unknown_field {
			'no field with this name on the component; see schema.components'
		}
		.already_has {
			'entity already has this component; use component.set to change its fields'
		}
		.missing_component {
			'entity does not have this component; add it with component.add first'
		}
		.capacity_full {
			'world capacity is full; despawn entities or start the server with a larger capacity'
		}
		.invalid_command {
			'command kind is not recognized by the engine'
		}
		else {
			'unexpected engine status'
		}
	}
}

// ecs.Status error; refs is the object that carries the entity/component/field context (the hint is added to it).
pub fn status_error(st ecs.Status, refs Val) RpcError {
	refs.set('hint', str_val(status_hint(st)))
	return rpc_error(status_code(st), st.str(), refs)
}
