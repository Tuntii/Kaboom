module vscript

import ecs

pub enum Event as u8 {
	on_tick
	on_spawn
	on_collision
}

// Field table entry: (component id, field id) are resolved at load time.
pub struct FieldRef {
pub:
	comp  u16
	field u16
	typ   ecs.FieldType
}

pub struct Handler {
pub:
	event Event
	with  []u16 // runs only for entities that have all of these components
	entry u32   // first instruction in code
	nregs u16   // all 256 registers are usable; u8 would overflow
	line  u32
}

// Arrays are allocated at compile time (the compiler runs outside the tick).
pub struct Chunk {
pub mut:
	code     []u32
	consts   []Value
	fields   []FieldRef
	handlers []Handler
	// @component definitions that are not in the registry, in file order; ids are temporary (reg.count() + k). Names
	// and field strings are V heap copies, separate from the source (own_schema copies them); for new components
	// Server.define_component takes its own copy; on the migration path (reload_script) the proposed registry takes
	// over these strings.
	components []ecs.ComponentSchema
	// Schemas of existing script components whose layout changes in redefine mode (CompileOpts.redefine); the ids
	// are the real ids in the registry.
	redefined []ecs.ComponentSchema
	// Source position of each instruction, parallel to code (for runtime errors)
	lines []u32
	cols  []u32
}
