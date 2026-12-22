module cmd

import ecs

// The only unit that changes the world. A fixed 24-byte binary record; its order and size are part of the recording
// format.
pub enum CommandKind as u8 {
	spawn
	despawn
	add_component
	remove_component
	set_field
	clone
}

// Source class; this is the application order (script < editor < agent).
pub enum Source as u8 {
	script
	editor
	agent
}

pub struct Command {
pub mut:
	kind   CommandKind
	source Source
	comp   u16
	field  u16
	pad    u16
	entity ecs.EntityID
	value  u64
}

pub struct ApplyResult {
pub:
	status ecs.Status
	entity ecs.EntityID
}

// Called on the tick path; does not allocate. For spawn and clone, entity is the new id (for clone, c.entity is the
// template); for other commands, c.entity.
pub fn apply(mut w ecs.World, c Command) ApplyResult {
	if c.kind == .clone {
		if !w.is_alive(c.entity) {
			return ApplyResult{
				status: .dead_entity
				entity: ecs.null_entity
			}
		}
		e := w.clone_entity(c.entity) or {
			return ApplyResult{
				status: .capacity_full
				entity: ecs.null_entity
			}
		}
		return ApplyResult{
			status: .ok
			entity: e
		}
	}
	if c.kind == .spawn {
		e := w.spawn() or {
			return ApplyResult{
				status: .capacity_full
				entity: ecs.null_entity
			}
		}
		return ApplyResult{
			status: .ok
			entity: e
		}
	}
	st := match c.kind {
		.despawn {
			if w.despawn(c.entity) { ecs.Status.ok } else { ecs.Status.dead_entity }
		}
		.add_component {
			w.add_component(c.entity, c.comp)
		}
		.remove_component {
			w.remove_component(c.entity, c.comp)
		}
		.set_field {
			w.set_field(c.entity, c.comp, c.field, c.value)
		}
		// Unknown type in a record read from disk: nothing changes.
		else {
			ecs.Status.invalid_command
		}
	}

	return ApplyResult{
		status: st
		entity: c.entity
	}
}
