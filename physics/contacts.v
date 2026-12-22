module physics

import math

#flag -ffp-contract=off

// Dynamic bodies (SoA); each array has n elements. The caller owns them; this struct only holds pointers.
pub struct Bodies {
pub mut:
	n       u32
	px      &f32
	py      &f32
	vx      &f32
	vy      &f32
	ax      &f32
	ay      &f32
	inv_m   &f32
	damp    &f32
	radius  &f32
	rest    &f32
	collide &u8
	ent     &u32
}

// Static circles and walls (box: center wx,wy; half-extents whx,why). Array lengths are n_circles / n_walls.
pub struct Statics {
pub mut:
	n_circles u32
	sx        &f32
	sy        &f32
	sr        &f32
	srest     &f32
	n_walls   u32
	wx        &f32
	wy        &f32
	whx       &f32
	why       &f32
	// Entity indices (P1): sent is the static circle, went the wall; filled in the gather phase, used for event
	// generation.
	sent &u32
	went &u32
}

// kind 0 dynamic-dynamic (b = j), 1 dynamic-static circle (b = circle, q = center), 2 dynamic-wall (b = wall, q = the
// point on the box). n is always from A to B.
pub struct Contact {
pub mut:
	a    u32
	b    u32
	kind u8
	nx   f32
	ny   f32
	qx   f32
	qy   f32
	// Accumulated normal impulse within the tick (acc ≥ 0) and bounce target (vbias); filled by solve_velocity (R8).
	acc   f32
	vbias f32
	// Entity indices (R9): ea is A; eb is B (kind 0) or a static index (kind 1/2). For warm-start matching.
	ea u32
	eb u32
}

// Separation direction; (1, 0) at zero distance (P5).
fn unit_or_x(dx f32, dy f32, d2 f32) (f32, f32) {
	if d2 == 0 {
		return 1, 0
	}
	l := math.sqrtf(d2)
	return dx / l, dy / l
}

// Output buffer: when cap is full, the remaining contacts are dropped.
struct Emitter {
mut:
	out     &Contact
	cap     u32
	written u32
	dropped u32
}

fn (mut e Emitter) push(c Contact) {
	if e.written < e.cap {
		unsafe {
			e.out[e.written] = c
		}
		e.written++
	} else {
		e.dropped++
	}
}

// Generates contacts in P3 order: i ascending; neighboring cells dy, dx -1..1; bucket order; then static circles; then
// walls. g must be built with the n bodies in b. Overflowing contacts are dropped and counted. Does not allocate.
pub fn generate(b &Bodies, st &Statics, g &Grid, out &Contact, cap u32) (u32, u32) {
	mut em := Emitter{
		out: unsafe { out }
		cap: cap
	}
	for i := u32(0); i < b.n; i++ {
		if unsafe { b.collide[i] } == 0 {
			continue
		}
		pix := unsafe { b.px[i] }
		piy := unsafe { b.py[i] }
		ri := unsafe { b.radius[i] }
		cx, cy := g.cell_of(i)
		for dy := i32(-1); dy <= 1; dy++ {
			for dx := i32(-1); dx <= 1; dx++ {
				ncx := i32(u32(cx) + u32(dx))
				ncy := i32(u32(cy) + u32(dy))
				start, end := g.bucket(hash_cell(ncx, ncy))
				for k := start; k < end; k++ {
					j := unsafe { g.entries[k] }
					if j <= i || unsafe { b.collide[j] } == 0 {
						continue
					}
					jcx, jcy := g.cell_of(j)
					if jcx != ncx || jcy != ncy {
						continue
					}
					ddx := unsafe { b.px[j] } - pix
					ddy := unsafe { b.py[j] } - piy
					d2 := ddx * ddx + ddy * ddy
					r := ri + unsafe { b.radius[j] }
					if d2 < r * r {
						nx, ny := unit_or_x(ddx, ddy, d2)
						em.push(Contact{
							a:    i
							b:    j
							kind: 0
							ea:   unsafe { b.ent[i] }
							eb:   unsafe { b.ent[j] }
							nx:   nx
							ny:   ny
						})
					}
				}
			}
		}
		for s := u32(0); s < st.n_circles; s++ {
			sx := unsafe { st.sx[s] }
			sy := unsafe { st.sy[s] }
			ddx := sx - pix
			ddy := sy - piy
			d2 := ddx * ddx + ddy * ddy
			r := ri + unsafe { st.sr[s] }
			if d2 < r * r {
				nx, ny := unit_or_x(ddx, ddy, d2)
				em.push(Contact{
					a:    i
					b:    s
					kind: 1
					ea:   unsafe { b.ent[i] }
					eb:   s
					nx:   nx
					ny:   ny
					qx:   sx
					qy:   sy
				})
			}
		}
		for w := u32(0); w < st.n_walls; w++ {
			wx := unsafe { st.wx[w] }
			wy := unsafe { st.wy[w] }
			whx := unsafe { st.whx[w] }
			why := unsafe { st.why[w] }
			x0 := wx - whx
			x1 := wx + whx
			y0 := wy - why
			y1 := wy + why
			if pix >= x0 && pix <= x1 && piy >= y0 && piy <= y1 {
				// The center is inside the box: the nearest face (ties: -x, +x, -y, +y). n points from the face
				// into the box.
				mut best := pix - x0
				mut qx := x0
				mut qy := piy
				mut nx := f32(1)
				mut ny := f32(0)
				if x1 - pix < best {
					best = x1 - pix
					qx = x1
					nx = -1
					ny = 0
				}
				if piy - y0 < best {
					best = piy - y0
					qx = pix
					qy = y0
					nx = 0
					ny = 1
				}
				if y1 - piy < best {
					qx = pix
					qy = y1
					nx = 0
					ny = -1
				}
				em.push(Contact{
					a:    i
					b:    w
					kind: 2
					ea:   unsafe { b.ent[i] }
					eb:   w
					nx:   nx
					ny:   ny
					qx:   qx
					qy:   qy
				})
			} else {
				qx := if pix < x0 { x0 } else if pix > x1 { x1 } else { pix }
				qy := if piy < y0 { y0 } else if piy > y1 { y1 } else { piy }
				ddx := qx - pix
				ddy := qy - piy
				d2 := ddx * ddx + ddy * ddy
				if d2 < ri * ri {
					nx, ny := unit_or_x(ddx, ddy, d2)
					em.push(Contact{
						a:    i
						b:    w
						kind: 2
						ea:   unsafe { b.ent[i] }
						eb:   w
						nx:   nx
						ny:   ny
						qx:   qx
						qy:   qy
					})
				}
			}
		}
	}
	return em.written, em.dropped
}
