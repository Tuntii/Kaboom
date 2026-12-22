module physics

import time
import ecs
import kernels
import memory

#flag -ffp-contract=off

// Physics state: all memory is taken from the parent arena in Physics.new; a step does not allocate.
pub struct Stats {
pub:
	contacts         u32
	dropped_contacts u32
	dynamic          u32
	static_circles   u32
	walls            u32
	dropped_statics  u32
	cell_size        f32
	// Contacts that exceed collision_events capacity (when event generation is on).
	dropped_events u32
}

// Component field indices are resolved from the registry once, at setup.
struct Fields {
	tr_x       u16
	tr_y       u16
	body_vx    u16
	body_vy    u16
	dyn_ax     u16
	dyn_ay     u16
	dyn_mass   u16
	dyn_damp   u16
	col_radius u16
	col_rest   u16
	wall_hx    u16
	wall_hy    u16
}

fn Fields.new(reg &ecs.Registry) ?Fields {
	tr := reg.component(ecs.transform_id) or { return none }
	body := reg.component(ecs.body_id) or { return none }
	dy := reg.component(ecs.dynamics_id) or { return none }
	co := reg.component(ecs.collider_id) or { return none }
	wl := reg.component(ecs.wall_id) or { return none }
	return Fields{
		tr_x:       tr.field_index('x') or { return none }
		tr_y:       tr.field_index('y') or { return none }
		body_vx:    body.field_index('vx') or { return none }
		body_vy:    body.field_index('vy') or { return none }
		dyn_ax:     dy.field_index('ax') or { return none }
		dyn_ay:     dy.field_index('ay') or { return none }
		dyn_mass:   dy.field_index('mass') or { return none }
		dyn_damp:   dy.field_index('damping') or { return none }
		col_radius: co.field_index('radius') or { return none }
		col_rest:   co.field_index('restitution') or { return none }
		wall_hx:    wl.field_index('hx') or { return none }
		wall_hy:    wl.field_index('hy') or { return none }
	}
}

// Phase durations (ns), for the last tick; filled while Physics.timing is on.
pub struct Timings {
pub mut:
	gather     u64
	velocity   u64
	grid       u64
	contacts   u64
	solve      u64
	position   u64
	baumgarte  u64
	scatter    u64
}

pub struct Physics {
pub mut:
	timing  bool
	timings Timings
mut:
	f        Fields
	grid     Grid
	bodies   Bodies
	statics  Statics
	contacts &Contact
	prev     &Contact
	prev_n   u32
	ccap     u32
	scap     u32
	tr_row   &u32
	body_row &u32
	last     Stats
}

fn take_f32(mut a memory.LinearArena, n u32) ?&f32 {
	p := a.alloc_aligned(u64(n) * 4, 64) or { return none }
	return unsafe { &f32(p) }
}

fn take_u32(mut a memory.LinearArena, n u32) ?&u32 {
	p := a.alloc_aligned(u64(n) * 4, 64) or { return none }
	return unsafe { &u32(p) }
}

fn take_u8(mut a memory.LinearArena, n u32) ?&u8 {
	p := a.alloc_aligned(u64(n), 64) or { return none }
	return unsafe { &u8(p) }
}

// Upper bound: grid + 53 bytes per body (10 f32, u8, two u32 row indices, entity u32) + contacts + static arrays
// (8 f32, 2 u32); 64-byte pad per allocation.
pub fn Physics.bytes_needed(cap u32, contact_cap u32, static_cap u32) u64 {
	c := u64(cap)
	return Grid.bytes_needed(cap) + c * 53 + 2 * u64(contact_cap) * u64(sizeof(Contact)) +
		u64(static_cap) * 40 + 26 * 64
}

pub fn Physics.new(mut a memory.LinearArena, reg &ecs.Registry, cap u32, contact_cap u32, static_cap u32) ?Physics {
	f := Fields.new(reg) or { return none }
	m := a.mark()
	p := alloc_physics(mut a, f, cap, contact_cap, static_cap) or {
		a.rewind(m)
		return none
	}
	return p
}

fn alloc_physics(mut a memory.LinearArena, f Fields, cap u32, contact_cap u32, static_cap u32) ?Physics {
	grid := Grid.new(mut a, cap)?
	bodies := Bodies{
		px:      take_f32(mut a, cap)?
		py:      take_f32(mut a, cap)?
		vx:      take_f32(mut a, cap)?
		vy:      take_f32(mut a, cap)?
		ax:      take_f32(mut a, cap)?
		ay:      take_f32(mut a, cap)?
		inv_m:   take_f32(mut a, cap)?
		damp:    take_f32(mut a, cap)?
		radius:  take_f32(mut a, cap)?
		rest:    take_f32(mut a, cap)?
		collide: take_u8(mut a, cap)?
		ent:     take_u32(mut a, cap)?
	}
	statics := Statics{
		sx:    take_f32(mut a, static_cap)?
		sy:    take_f32(mut a, static_cap)?
		sr:    take_f32(mut a, static_cap)?
		srest: take_f32(mut a, static_cap)?
		wx:    take_f32(mut a, static_cap)?
		wy:    take_f32(mut a, static_cap)?
		whx:   take_f32(mut a, static_cap)?
		why:   take_f32(mut a, static_cap)?
		sent:  take_u32(mut a, static_cap)?
		went:  take_u32(mut a, static_cap)?
	}
	cp := a.alloc_aligned(u64(contact_cap) * u64(sizeof(Contact)), 64)?
	pv := a.alloc_aligned(u64(contact_cap) * u64(sizeof(Contact)), 64)?
	tr_row := take_u32(mut a, cap)?
	body_row := take_u32(mut a, cap)?
	return Physics{
		f:        f
		grid:     grid
		bodies:   bodies
		statics:  statics
		contacts: unsafe { &Contact(cp) }
		prev:     unsafe { &Contact(pv) }
		ccap:     contact_cap
		scap:     static_cap
		tr_row:   tr_row
		body_row: body_row
	}
}

// Forgets the warm start (R12): called at the starting points of a recording and of a restore.
pub fn (mut p Physics) clear_warm() {
	p.prev_n = 0
}

pub fn (p &Physics) stats() Stats {
	return p.last
}

// One tick: gather, acceleration, grid, contact, solver, position, Baumgarte, write-back. Does not allocate.
pub fn (mut p Physics) step(mut w ecs.World, mode kernels.Simd, iterations u32, dt f32) {
	mut t0 := if p.timing { time.sys_mono_now() } else { u64(0) }
	tr := w.store(ecs.transform_id)
	bd := w.store(ecs.body_id)
	dy := w.store(ecs.dynamics_id)
	co := w.store(ecs.collider_id)
	wl := w.store(ecs.wall_id)
	tx := tr.column_f32(p.f.tr_x)
	ty := tr.column_f32(p.f.tr_y)
	bvx := bd.column_f32(p.f.body_vx)
	bvy := bd.column_f32(p.f.body_vy)
	dax := dy.column_f32(p.f.dyn_ax)
	day := dy.column_f32(p.f.dyn_ay)
	dmass := dy.column_f32(p.f.dyn_mass)
	ddamp := dy.column_f32(p.f.dyn_damp)
	cr := co.column_f32(p.f.col_radius)
	crest := co.column_f32(p.f.col_rest)
	whx := wl.column_f32(p.f.wall_hx)
	why := wl.column_f32(p.f.wall_hy)

	// Gather: Body rows, those with Transform (P3). With no Dynamics, acceleration is -0 and damping 1 (P2).
	mut n := u32(0)
	mut maxr := f32(0)
	neg_zero := -f32(0)
	for row in 0 .. bd.len() {
		e := bd.index_at(row)
		tr_row := tr.row_of(e) or { continue }
		k := n
		n++
		unsafe {
			p.bodies.px[k] = tx[tr_row]
			p.bodies.py[k] = ty[tr_row]
			p.bodies.vx[k] = bvx[row]
			p.bodies.vy[k] = bvy[row]
			p.tr_row[k] = tr_row
			p.body_row[k] = row
			p.bodies.ent[k] = e
		}
		if dr := dy.row_of(e) {
			mut mass := unsafe { dmass[dr] }
			if mass <= 0 {
				mass = 1
			}
			unsafe {
				p.bodies.ax[k] = dax[dr]
				p.bodies.ay[k] = day[dr]
				p.bodies.inv_m[k] = f32(1) / mass
				p.bodies.damp[k] = f32(1) / (f32(1) + ddamp[dr] * dt)
			}
		} else {
			unsafe {
				p.bodies.ax[k] = neg_zero
				p.bodies.ay[k] = neg_zero
				p.bodies.inv_m[k] = 1
				p.bodies.damp[k] = 1
			}
		}
		if cro := co.row_of(e) {
			unsafe {
				p.bodies.radius[k] = cr[cro]
				p.bodies.rest[k] = crest[cro]
				p.bodies.collide[k] = 1
			}
			rad := unsafe { cr[cro] }
			if rad > maxr {
				maxr = rad
			}
		} else {
			unsafe {
				p.bodies.radius[k] = 0
				p.bodies.rest[k] = 0
				p.bodies.collide[k] = 0
			}
		}
	}

	// Static circles (Collider, no Body), then walls; shared budget static_cap (R7).
	mut ns := u32(0)
	mut nw := u32(0)
	mut dropped := u32(0)
	for row in 0 .. co.len() {
		e := co.index_at(row)
		tr_row := tr.row_of(e) or { continue }
		if bd.has(e) {
			continue
		}
		if ns + nw >= p.scap {
			dropped++
			continue
		}
		unsafe {
			p.statics.sx[ns] = tx[tr_row]
			p.statics.sy[ns] = ty[tr_row]
			p.statics.sr[ns] = cr[row]
			p.statics.srest[ns] = crest[row]
			p.statics.sent[ns] = e
		}
		rad := unsafe { cr[row] }
		if rad > maxr {
			maxr = rad
		}
		ns++
	}
	for row in 0 .. wl.len() {
		e := wl.index_at(row)
		tr_row := tr.row_of(e) or { continue }
		if ns + nw >= p.scap {
			dropped++
			continue
		}
		unsafe {
			p.statics.wx[nw] = tx[tr_row]
			p.statics.wy[nw] = ty[tr_row]
			p.statics.whx[nw] = whx[row]
			p.statics.why[nw] = why[row]
			p.statics.went[nw] = e
		}
		nw++
	}
	p.bodies.n = n
	p.statics.n_circles = ns
	p.statics.n_walls = nw

	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.gather = t1 - t0
		t0 = t1
	}
	kernels.integrate_velocity(mode, p.bodies.vx, p.bodies.vy, p.bodies.ax, p.bodies.ay, p.bodies.damp,
		n, dt)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.velocity = t1 - t0
		t0 = t1
	}

	// If the radius is 0 the grid is built with 1.0 and cell_size is reported as 0 (R6). The grid is built with n ==
	// number of Bodies.
	mut s := f32(1)
	mut cell := f32(0)
	if maxr > 0 {
		s = 2 * maxr
		cell = s
	}
	p.grid.build(mode, p.bodies.px, p.bodies.py, n, s)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.grid = t1 - t0
		t0 = t1
	}
	nc, dc := generate(&p.bodies, &p.statics, &p.grid, p.contacts, p.ccap)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.contacts = t1 - t0
		t0 = t1
	}
	solve_velocity(&p.bodies, &p.statics, p.contacts, nc, p.prev, p.prev_n, iterations)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.solve = t1 - t0
		t0 = t1
	}

	kernels.integrate_position(mode, p.bodies.px, p.bodies.py, p.bodies.vx, p.bodies.vy, n, dt)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.position = t1 - t0
		t0 = t1
	}
	correct_positions(&p.bodies, &p.statics, p.contacts, nc, iterations)
	if p.timing {
		t1 := time.sys_mono_now()
		p.timings.baumgarte = t1 - t0
		t0 = t1
	}

	for k in 0 .. n {
		unsafe {
			tx[p.tr_row[k]] = p.bodies.px[k]
			ty[p.tr_row[k]] = p.bodies.py[k]
			bvx[p.body_row[k]] = p.bodies.vx[k]
			bvy[p.body_row[k]] = p.bodies.vy[k]
		}
	}
	if p.timing {
		p.timings.scatter = time.sys_mono_now() - t0
	}
	p.contacts, p.prev = p.prev, p.contacts
	p.prev_n = nc
	p.last = Stats{
		contacts:         nc
		dropped_contacts: dc
		dynamic:          n
		static_circles:   ns
		walls:            nw
		dropped_statics:  dropped
		cell_size:        cell
	}
}

// Collision events (spec §8): index pairs of entities from the last step's contact list, key (min << 32 | max),
// ascending and unique. Contacts exceeding capacity are dropped in contact order (the first cap are kept) and counted
// in dropped_events. out and tmp have at least cap elements. Does not allocate; does not change physics state.
pub fn (mut p Physics) collision_events(out &u64, tmp &u64, cap u32) u32 {
	mut n := u32(0)
	mut dropped := u32(0)
	for i in 0 .. p.prev_n {
		c := unsafe { p.prev[i] }
		if n >= cap {
			dropped++
			continue
		}
		eb := match c.kind {
			0 { c.eb }
			1 { unsafe { p.statics.sent[c.eb] } }
			else { unsafe { p.statics.went[c.eb] } }
		}
		lo := if c.ea < eb { c.ea } else { eb }
		hi := if c.ea < eb { eb } else { c.ea }
		unsafe {
			out[n] = (u64(lo) << 32) | u64(hi)
		}
		n++
	}
	radix_sort_u64(out, tmp, n)
	// Dedup: if the same entity is both a static circle and a wall, the pair arrives twice.
	mut m := u32(0)
	for i in 0 .. n {
		k := unsafe { out[i] }
		if m == 0 || unsafe { out[m - 1] } != k {
			unsafe {
				out[m] = k
			}
			m++
		}
	}
	p.last = Stats{
		...p.last
		dropped_events: dropped
	}
	return m
}

// LSD radix sort, 8 passes × 8 bits; stable and deterministic. The result is in a; tmp is n elements of scratch.
pub fn radix_sort_u64(a &u64, tmp &u64, n u32) {
	if n < 2 {
		return
	}
	mut src := unsafe { a }
	mut dst := unsafe { tmp }
	for shift := u64(0); shift < 64; shift += 8 {
		mut count := [257]u32{}
		for i in 0 .. n {
			count[((unsafe { src[i] } >> shift) & 0xFF) + 1]++
		}
		for d in 0 .. 256 {
			count[d + 1] += count[d]
		}
		for i in 0 .. n {
			k := unsafe { src[i] }
			d := (k >> shift) & 0xFF
			unsafe {
				dst[count[d]] = k
			}
			count[d]++
		}
		src, dst = dst, src
	}
}
