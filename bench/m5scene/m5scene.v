module m5scene

import math
import ecs
import cmd
import sim
import kernels

// M5 benchmark and demo scene builder: shared by m5_physics.v and m5_scene.v (protocol and benchkit clash on cJSON
// when linked into the same program).
pub const seed = u64(1234)
const disc_count = 100_000
const queue_capacity = u32(131_072)
const spawn_chunk = 5000
const cols_bench = 250
const spacing = f32(0.42)
const box_w_bench = f32(106)
const box_h_bench = f32(200)
// --write-scene: the demo scene (same recipe, smaller).
const disc_count_demo = 5000
const cols_demo = 70
const box_w_demo = f32(30)
const box_h_demo = f32(60)

struct Rng {
mut:
	state u64
}

fn (mut r Rng) next() u64 {
	r.state += u64(0x9E3779B97F4A7C15)
	mut z := r.state
	z = (z ^ (z >> 30)) * u64(0xBF58476D1CE4E5B9)
	z = (z ^ (z >> 27)) * u64(0x94D049BB133111EB)
	return z ^ (z >> 31)
}

// f32 in [lo, hi); top 24 bits.
fn (mut r Rng) f32_in(lo f32, hi f32) f32 {
	x := r.next()
	return lo + (hi - lo) * f32(u32(x >> 40)) / f32(1 << 24)
}

pub struct Scene {
pub:
	discs  int
	cols   int
	box_w  f32
	box_h  f32
}

pub fn bench_scene() Scene {
	return Scene{
		discs: disc_count
		cols:  cols_bench
		box_w: box_w_bench
		box_h: box_h_bench
	}
}

pub fn demo_scene() Scene {
	return Scene{
		discs: disc_count_demo
		cols:  cols_demo
		box_w: box_w_demo
		box_h: box_h_demo
	}
}

pub fn config(sc Scene, mode kernels.Simd) sim.Config {
	return sim.Config{
		capacity:        u32(sc.discs + 4)
		queue_capacity:  queue_capacity
		record_capacity: 1
		simd:            mode
	}
}

// Index of a component field, from the registry.
fn fidx(reg &ecs.Registry, comp u16, name string) u16 {
	c := reg.component(comp) or { panic('no such component') }
	return c.field_index(name) or { panic('no field: ${name}') }
}

fn set_cmd(comp u16, field u16, e ecs.EntityID, v f32) cmd.Command {
	return cmd.Command{
		kind:   .set_field
		source: .editor
		comp:   comp
		field:  field
		entity: e
		value:  u64(math.f32_bits(v))
	}
}

fn add_cmd(comp u16, e ecs.EntityID) cmd.Command {
	return cmd.Command{
		kind:   .add_component
		source: .editor
		comp:   comp
		entity: e
	}
}

pub fn push_batched(mut s sim.Sim, cmds []cmd.Command) {
	for start := 0; start < cmds.len; start += int(queue_capacity) {
		end := if start + int(queue_capacity) < cmds.len { start + int(queue_capacity) } else { cmds.len }
		for i in start .. end {
			if s.push(cmds[i]) != .ok {
				panic('command did not fit in the queue')
			}
		}
		if s.flush() != u32(end - start) {
			panic('command batch: fewer accepted than expected')
		}
	}
}

fn spawn_all(mut s sim.Sim, n int) []ecs.EntityID {
	mut ids := []ecs.EntityID{len: n}
	for base := 0; base < n; base += int(queue_capacity) {
		end := if base + int(queue_capacity) < n { base + int(queue_capacity) } else { n }
		for _ in base .. end {
			if s.push(cmd.Command{ kind: .spawn, source: .editor }) != .ok {
				panic('spawn did not fit in the queue')
			}
		}
		if s.flush() != u32(end - base) {
			panic('spawn: fewer accepted than expected')
		}
		for i in base .. end {
			r := s.queue.result(u32(i - base))
			if r.status != .ok {
				panic('spawn failed')
			}
			ids[i] = r.entity
		}
	}
	return ids
}

// Scene: discs in a grid layout (radius 0.05-0.2, small velocity, gravity, bounce 0.2, colored disc sprite) and
// four walls with inner size box_w x box_h (rectangle sprites). The walls enclose a box whose corner is at (0,0).
pub fn build_scene(mut s sim.Sim, reg &ecs.Registry, sc Scene) {
	ids := spawn_all(mut s, sc.discs + 4)
	mut rng := Rng{
		state: seed
	}
	tr_x := fidx(reg, ecs.transform_id, 'x')
	tr_y := fidx(reg, ecs.transform_id, 'y')
	b_vx := fidx(reg, ecs.body_id, 'vx')
	b_vy := fidx(reg, ecs.body_id, 'vy')
	d_ay := fidx(reg, ecs.dynamics_id, 'ay')
	c_rad := fidx(reg, ecs.collider_id, 'radius')
	c_rest := fidx(reg, ecs.collider_id, 'restitution')
	s_size := fidx(reg, ecs.sprite_id, 'size')
	s_h := fidx(reg, ecs.sprite_id, 'h')
	s_r := fidx(reg, ecs.sprite_id, 'r')
	s_g := fidx(reg, ecs.sprite_id, 'g')
	s_b := fidx(reg, ecs.sprite_id, 'b')
	s_shape := fidx(reg, ecs.sprite_id, 'shape')
	w_hx := fidx(reg, ecs.wall_id, 'hx')
	w_hy := fidx(reg, ecs.wall_id, 'hy')

	mut cmds := []cmd.Command{cap: spawn_chunk * 17}
	for base := 0; base < sc.discs; base += spawn_chunk {
		cmds.clear()
		end := if base + spawn_chunk < sc.discs { base + spawn_chunk } else { sc.discs }
		for i in base .. end {
			e := ids[i]
			r := rng.f32_in(0.05, 0.2)
			vx := rng.f32_in(-0.5, 0.5)
			vy := rng.f32_in(-0.5, 0.5)
			cr := rng.f32_in(0.3, 1.0)
			cg := rng.f32_in(0.3, 1.0)
			cb := rng.f32_in(0.3, 1.0)
			x := f32(0.25) + f32(i % sc.cols) * spacing
			y := f32(0.25) + f32(i / sc.cols) * spacing
			cmds << add_cmd(ecs.transform_id, e)
			cmds << add_cmd(ecs.body_id, e)
			cmds << add_cmd(ecs.dynamics_id, e)
			cmds << add_cmd(ecs.collider_id, e)
			cmds << add_cmd(ecs.sprite_id, e)
			cmds << set_cmd(ecs.transform_id, tr_x, e, x)
			cmds << set_cmd(ecs.transform_id, tr_y, e, y)
			cmds << set_cmd(ecs.body_id, b_vx, e, vx)
			cmds << set_cmd(ecs.body_id, b_vy, e, vy)
			cmds << set_cmd(ecs.dynamics_id, d_ay, e, f32(-9.81))
			cmds << set_cmd(ecs.collider_id, c_rad, e, r)
			cmds << set_cmd(ecs.collider_id, c_rest, e, f32(0.2))
			cmds << set_cmd(ecs.sprite_id, s_size, e, 2 * r)
			cmds << set_cmd(ecs.sprite_id, s_r, e, cr)
			cmds << set_cmd(ecs.sprite_id, s_g, e, cg)
			cmds << set_cmd(ecs.sprite_id, s_b, e, cb)
			cmds << set_cmd(ecs.sprite_id, s_shape, e, f32(1))
		}
		push_batched(mut s, cmds)
	}

	// Walls: floor, ceiling, left, right; 1 m thick, with the inner faces pointing toward the box.
	hw := sc.box_w / 2
	hh := sc.box_h / 2
	wx := [hw, hw, f32(-0.5), sc.box_w + f32(0.5)]
	wy := [f32(-0.5), sc.box_h + f32(0.5), hh, hh]
	whx := [hw + 1, hw + 1, f32(0.5), f32(0.5)]
	why := [f32(0.5), f32(0.5), hh + 1, hh + 1]
	cmds.clear()
	for k in 0 .. 4 {
		e := ids[sc.discs + k]
		cmds << add_cmd(ecs.transform_id, e)
		cmds << add_cmd(ecs.wall_id, e)
		cmds << add_cmd(ecs.sprite_id, e)
		cmds << set_cmd(ecs.transform_id, tr_x, e, wx[k])
		cmds << set_cmd(ecs.transform_id, tr_y, e, wy[k])
		cmds << set_cmd(ecs.wall_id, w_hx, e, whx[k])
		cmds << set_cmd(ecs.wall_id, w_hy, e, why[k])
		cmds << set_cmd(ecs.sprite_id, s_size, e, 2 * whx[k])
		cmds << set_cmd(ecs.sprite_id, s_h, e, 2 * why[k])
		cmds << set_cmd(ecs.sprite_id, s_r, e, f32(0.45))
		cmds << set_cmd(ecs.sprite_id, s_g, e, f32(0.47))
		cmds << set_cmd(ecs.sprite_id, s_b, e, f32(0.52))
	}
	push_batched(mut s, cmds)
}

