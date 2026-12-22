module ecs

// Registration order determines the id; these constants depend on the order in core_registry.
pub const transform_id = u16(0)
pub const body_id = u16(1)
pub const sprite_id = u16(2)
pub const dynamics_id = u16(3)
pub const collider_id = u16(4)
pub const wall_id = u16(5)

// The prev_* fields are written by the system at the start of each tick for interpolation; users do not edit them.
pub struct Transform {
pub mut:
	x      f32 @[unit: 'm']
	y      f32 @[unit: 'm']
	prev_x f32 @[desc: 'Previous tick position (interpolation)'; readonly; unit: 'm']
	prev_y f32 @[desc: 'Previous tick position (interpolation)'; readonly; unit: 'm']
}

pub struct Body {
pub mut:
	vx f32 @[unit: 'm/s']
	vy f32 @[unit: 'm/s']
}

// Visible entity: drawn together with Transform. Invisible when size is 0.
pub struct Sprite {
pub mut:
	size  f32 @[unit: 'm'; min: '0'; max: '1000']
	r     f32 @[min: '0'; max: '1']
	g     f32 @[min: '0'; max: '1']
	b     f32 @[min: '0'; max: '1']
	h     f32 @[unit: 'm'; min: '0'; max: '1000'; desc: 'square when 0']
	shape f32 @[min: '0'; max: '1'; desc: '0 rectangle, 1 circle']
}

// Motion: acceleration and damping are applied by the system. mass 0 counts as 1 kg.
pub struct Dynamics {
pub mut:
	ax      f32 @[unit: 'm/s²']
	ay      f32 @[unit: 'm/s²']
	mass    f32 @[unit: 'kg'; min: '0'; desc: 'mass 0 counts as 1 kg']
	damping f32 @[unit: '1/s'; min: '0']
}

// Collision: circle shape radius and bounce coefficient.
pub struct Collider {
pub mut:
	radius      f32 @[unit: 'm'; min: '0'; max: '1000']
	restitution f32 @[min: '0'; max: '1']
}

// A static wall given its half sizes (hx, hy).
pub struct Wall {
pub mut:
	hx f32 @[unit: 'm'; min: '0']
	hy f32 @[unit: 'm'; min: '0']
}

// The input component is not a core component (so ids do not shift): it is defined with Sim.define_component, like
// script components. Its layout is the same as the schema the compiler derives from the `@component Input { left bool
// ... }` declaration (same_layout).
pub const input_name = 'Input'

pub fn input_fields() []FieldSchema {
	mut out := []FieldSchema{cap: 6}
	for n in ['left', 'right', 'up', 'down', 'action', 'restart'] {
		out << FieldSchema{
			name: n
			typ:  .bool_
		}
	}
	return out
}

pub fn core_registry() !Registry {
	mut r := Registry{}
	_ = r.register[Transform]()!
	_ = r.register[Body]()!
	_ = r.register[Sprite]()!
	_ = r.register[Dynamics]()!
	_ = r.register[Collider]()!
	_ = r.register[Wall]()!
	return r
}
