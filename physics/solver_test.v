module physics

import memory

// Test owners: arrays live here; Bodies/Statics only hold pointers to these arrays.
struct BodyArrays {
mut:
	px      []f32
	py      []f32
	vx      []f32
	vy      []f32
	ax      []f32
	ay      []f32
	inv_m   []f32
	damp    []f32
	radius  []f32
	rest    []f32
	collide []u8
	ent     []u32
}

// Default: mass 1 (inv_m 1), radius 0.1, collide 1; position/velocity/e are set in the test.
fn new_body_arrays(n int) BodyArrays {
	return BodyArrays{
		px:      []f32{len: n}
		py:      []f32{len: n}
		vx:      []f32{len: n}
		vy:      []f32{len: n}
		ax:      []f32{len: n}
		ay:      []f32{len: n}
		inv_m:   []f32{len: n, init: 1}
		damp:    []f32{len: n}
		radius:  []f32{len: n, init: 0.1}
		rest:    []f32{len: n}
		collide: []u8{len: n, init: 1}
		ent:     []u32{len: n, init: index}
	}
}

fn (a &BodyArrays) bodies() Bodies {
	return unsafe {
		Bodies{
			n:       u32(a.px.len)
			px:      &f32(a.px.data)
			py:      &f32(a.py.data)
			vx:      &f32(a.vx.data)
			vy:      &f32(a.vy.data)
			ax:      &f32(a.ax.data)
			ay:      &f32(a.ay.data)
			inv_m:   &f32(a.inv_m.data)
			damp:    &f32(a.damp.data)
			radius:  &f32(a.radius.data)
			rest:    &f32(a.rest.data)
			collide: &u8(a.collide.data)
			ent:     &u32(a.ent.data)
		}
	}
}

struct StaticArrays {
mut:
	sx    []f32
	sy    []f32
	sr    []f32
	srest []f32
	wx    []f32
	wy    []f32
	whx   []f32
	why   []f32
}

fn (a &StaticArrays) statics() Statics {
	return unsafe {
		Statics{
			n_circles: u32(a.sx.len)
			sx:        &f32(a.sx.data)
			sy:        &f32(a.sy.data)
			sr:        &f32(a.sr.data)
			srest:     &f32(a.srest.data)
			n_walls:   u32(a.wx.len)
			wx:        &f32(a.wx.data)
			wy:        &f32(a.wy.data)
			whx:       &f32(a.whx.data)
			why:       &f32(a.why.data)
			sent:      nil // event generation is not used in these tests
			went:      nil
		}
	}
}

fn near(a f32, b f32) bool {
	d := a - b
	return d < 1e-6 && d > -1e-6
}

// Memory for the grid (same as open_grid in grid_test.v; test files are compiled separately).
fn solver_open_grid(cap u32) (Grid, &u8) {
	need := Grid.bytes_needed(cap)
	region := memory.reserve(need) or { panic('reserve failed') }
	mut a := memory.LinearArena.new(region, need)
	g := Grid.new(mut a, cap) or { panic('Grid.new none') }
	return g, region
}

// Builds the grid and generates contacts; returns only the ones written.
fn gen_contacts(b Bodies, st Statics, cap u32) ([]Contact, u32, u32) {
	mut s := f32(0)
	for i in 0 .. int(b.n) {
		r := 2 * unsafe { b.radius[i] }
		if r > s {
			s = r
		}
	}
	mut g, region := solver_open_grid(b.n)
	defer {
		memory.release(region)
	}
	g.build(.scalar, b.px, b.py, b.n, s)
	mut out := []Contact{len: int(cap)}
	written, dropped := generate(&b, &st, &g, &Contact(out.data), cap)
	return out[..int(written)], written, dropped
}

fn contact_ptr(cs []Contact) &Contact {
	return unsafe { &Contact(cs.data) }
}

fn test_head_on_elastic_swap() {
	mut a := new_body_arrays(2)
	a.px[1] = 0.19
	a.vx[0] = 1
	a.vx[1] = -1
	a.rest[0] = 1
	a.rest[1] = 1
	b := a.bodies()
	st := StaticArrays{}.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	solve_velocity(&b, &st, contact_ptr(cs), u32(cs.len), unsafe { nil }, 0, 1)
	assert near(a.vx[0], -1)
	assert near(a.vx[1], 1)
	assert near(a.vx[0] + a.vx[1], 0)
}

fn test_resting_contact_no_bounce() {
	mut a := new_body_arrays(2)
	a.px[1] = 0.19
	a.vx[0] = 0.25
	a.vx[1] = -0.25
	a.rest[0] = 1
	a.rest[1] = 1
	b := a.bodies()
	st := StaticArrays{}.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	solve_velocity(&b, &st, contact_ptr(cs), u32(cs.len), unsafe { nil }, 0, 1)
	// vn = -0.5 > -1: e = 0, the impulse zeroes vn, no bounce.
	assert near(a.vx[0], 0)
	assert near(a.vx[1], 0)
}

fn test_wall_bounce() {
	mut a := new_body_arrays(1)
	a.py[0] = 0.05
	a.vy[0] = -2
	a.rest[0] = 0.5
	b := a.bodies()
	w := StaticArrays{
		wx:  []f32{len: 1}
		wy:  []f32{len: 1, init: -0.5}
		whx: []f32{len: 1, init: 1}
		why: []f32{len: 1, init: 0.5}
	}
	st := w.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	assert cs[0].kind == 2
	solve_velocity(&b, &st, contact_ptr(cs), u32(cs.len), unsafe { nil }, 0, 1)
	assert a.vy[0] == 1.0
}

fn test_inside_box_exit_axis() {
	mut a := new_body_arrays(1)
	a.py[0] = -0.1
	b := a.bodies()
	w := StaticArrays{
		wx:  []f32{len: 1}
		wy:  []f32{len: 1, init: -0.5}
		whx: []f32{len: 1, init: 1}
		why: []f32{len: 1, init: 0.5}
	}
	st := w.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	// The center is nearest to the +y face (y=0): n points into the box, in the -y direction.
	assert cs[0].nx == 0
	assert cs[0].ny == -1
	assert cs[0].qy == 0
	correct_positions(&b, &st, contact_ptr(cs), u32(cs.len), 1)
	// δ = 0.1 + 0.1 = 0.2; p_corr = 0.19 · 0.8 · n = 0.152 · n; A is pushed in +y.
	assert near(a.py[0], 0.052)
}

fn test_inside_tie_order_minus_x() {
	mut a := new_body_arrays(1)
	b := a.bodies()
	w := StaticArrays{
		wx:  []f32{len: 1}
		wy:  []f32{len: 1}
		whx: []f32{len: 1, init: 1}
		why: []f32{len: 1, init: 1}
	}
	st := w.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	// Four faces at equal distance: order −x, +x, −y, +y; −x is chosen, n = (+1, 0).
	assert cs[0].nx == 1
	assert cs[0].ny == 0
	assert cs[0].qx == -1
	assert cs[0].qy == 0
}

fn test_coincident_centers_normal() {
	mut a := new_body_arrays(2)
	b := a.bodies()
	st := StaticArrays{}.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	assert cs[0].nx == 1
	assert cs[0].ny == 0
	correct_positions(&b, &st, contact_ptr(cs), u32(cs.len), 1)
	// δ = R = 0.2; each body moves apart by (0.2 − 0.01)/2 · 0.8 = 0.076.
	assert near(a.px[0], -0.076)
	assert near(a.px[1], 0.076)
}

fn test_baumgarte_values() {
	mut a := new_body_arrays(2)
	a.px[1] = 0.15
	b := a.bodies()
	st := StaticArrays{}.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 1
	// δ = 0.2 − 0.15 = 0.05; (0.05 − 0.01)/2 · 0.8 = 0.016.
	correct_positions(&b, &st, contact_ptr(cs), u32(cs.len), 1)
	assert near(a.px[0], -0.016)
	assert near(a.px[1], 0.15 + 0.016)
}

fn test_collide_zero_skipped() {
	mut a := new_body_arrays(2)
	a.px[1] = 0.15
	a.collide[1] = 0
	b := a.bodies()
	st := StaticArrays{}.statics()
	cs, _, _ := gen_contacts(b, st, 8)
	assert cs.len == 0
}

fn test_contact_order_deterministic() {
	n := 30
	mut a := new_body_arrays(n)
	mut seed := u32(12345)
	for i in 0 .. n {
		seed ^= seed << 13
		seed ^= seed >> 17
		seed ^= seed << 5
		a.px[i] = f32(seed % 400) / 100.0 - 2.0
		seed ^= seed << 13
		seed ^= seed >> 17
		seed ^= seed << 5
		a.py[i] = f32(seed % 400) / 100.0 - 2.0
	}
	b := a.bodies()
	st := StaticArrays{}.statics()
	first, wf, _ := gen_contacts(b, st, 8 * u32(n))
	second, ws, _ := gen_contacts(b, st, 8 * u32(n))
	assert wf == ws
	assert first.len == second.len
	for k in 0 .. first.len {
		assert first[k].a == second[k].a
		assert first[k].b == second[k].b
		assert first[k].kind == second[k].kind
		assert first[k].nx == second[k].nx
		assert first[k].ny == second[k].ny
	}
	// Brute force: each overlapping pair must be found exactly once, with a < b.
	mut expected := 0
	for i in 0 .. n {
		for j in i + 1 .. n {
			dx := a.px[j] - a.px[i]
			dy := a.py[j] - a.py[i]
			if dx * dx + dy * dy < 0.04 {
				expected++
			}
		}
	}
	mut seen := []bool{len: n * n}
	mut got := 0
	for c in first {
		if c.kind != 0 {
			continue
		}
		assert c.a < c.b
		assert !seen[c.a * u32(n) + c.b]
		seen[c.a * u32(n) + c.b] = true
		got++
	}
	assert got == expected
}

fn test_contact_cap_drops_tail() {
	mut a := new_body_arrays(1)
	b := a.bodies()
	// One dynamic disk, 5 overlapping static circles at the center.
	s := StaticArrays{
		sx:    []f32{len: 5}
		sy:    []f32{len: 5}
		sr:    []f32{len: 5, init: 0.1}
		srest: []f32{len: 5}
	}
	st := s.statics()
	cs, written, dropped := gen_contacts(b, st, 3)
	assert written == 3
	assert dropped == 2
	assert cs.len == 3
	for k in 0 .. 3 {
		assert cs[k].kind == 1
		assert cs[k].b == u32(k)
	}
}

// The circle resting on the ground: the accumulated impulse of the previous tick is re-applied in the pre-pass of the
// new tick (R9).
fn test_warm_start_carries_acc() {
	mut a := new_body_arrays(1)
	a.py[0] = 0.09
	a.vy[0] = -2
	w := StaticArrays{
		wx:  []f32{len: 1}
		wy:  []f32{len: 1, init: -0.5}
		whx: []f32{len: 1, init: 1}
		why: []f32{len: 1, init: 0.5}
	}
	b := a.bodies()
	st := w.statics()
	mut cs1, _, _ := gen_contacts(b, st, 8)
	solve_velocity(&b, &st, contact_ptr(cs1), u32(cs1.len), unsafe { nil }, 0, 4)
	acc1 := cs1[0].acc
	assert acc1 > 0
	// Second tick: same geometry, velocity again -2; with iterations 0 only the pre-pass is measured.
	a.vy[0] = -2
	mut cs2, _, _ := gen_contacts(b, st, 8)
	solve_velocity(&b, &st, contact_ptr(cs2), u32(cs2.len), contact_ptr(cs1), u32(cs1.len), 0)
	assert near(cs2[0].acc, acc1)
	assert near(a.vy[0], -2 + acc1)
	// Non-matching previous contact (different ea): no warm start, acc 0.
	mut pv := cs1.clone()
	pv[0].ea = 77
	a.vy[0] = -2
	mut cs3, _, _ := gen_contacts(b, st, 8)
	solve_velocity(&b, &st, contact_ptr(cs3), u32(cs3.len), contact_ptr(pv), u32(pv.len), 0)
	assert cs3[0].acc == 0
	assert near(a.vy[0], -2)
}
