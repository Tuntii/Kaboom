module physics

#flag -ffp-contract=off

const restitution_threshold = f32(1.0)
const baumgarte_beta = f32(0.8)
const slop = f32(0.01)

// Hız dürtüsü: her yinelemede temaslar sırayla. Yalnızca yaklaşan temaslar (vn < 0) çözülür.
pub fn solve_velocity(b &Bodies, st &Statics, cs &Contact, n u32, iterations u32) {
	for it := u32(0); it < iterations; it++ {
		for k := u32(0); k < n; k++ {
			c := unsafe { cs[k] }
			a := c.a
			wa := unsafe { b.inv_m[a] }
			ea := unsafe { b.rest[a] }
			mut wb := f32(0)
			mut vbx := f32(0)
			mut vby := f32(0)
			mut eb := ea
			if c.kind == 0 {
				wb = unsafe { b.inv_m[c.b] }
				vbx = unsafe { b.vx[c.b] }
				vby = unsafe { b.vy[c.b] }
				eb = unsafe { b.rest[c.b] }
			} else if c.kind == 1 {
				eb = unsafe { st.srest[c.b] }
			}
			if wa + wb == 0 {
				continue
			}
			vax := unsafe { b.vx[a] }
			vay := unsafe { b.vy[a] }
			vn := (vbx - vax) * c.nx + (vby - vay) * c.ny
			if vn >= 0 {
				continue
			}
			mut e := f32(0)
			if vn < -restitution_threshold {
				e = if ea > eb { ea } else { eb }
			}
			j := -(1 + e) * vn / (wa + wb)
			ja := j * wa
			unsafe {
				b.vx[a] = vax - ja * c.nx
				b.vy[a] = vay - ja * c.ny
			}
			if c.kind == 0 {
				jb := j * wb
				unsafe {
					b.vx[c.b] = vbx + jb * c.nx
					b.vy[c.b] = vby + jb * c.ny
				}
			}
		}
	}
}

// Konum düzeltmesi (Baumgarte): tek geçiş; δ mevcut konumlarla ve saklı n ile yeniden hesaplanır.
pub fn correct_positions(b &Bodies, st &Statics, cs &Contact, n u32) {
	for k := u32(0); k < n; k++ {
		c := unsafe { cs[k] }
		a := c.a
		wa := unsafe { b.inv_m[a] }
		mut wb := f32(0)
		if c.kind == 0 {
			wb = unsafe { b.inv_m[c.b] }
		}
		if wa + wb == 0 {
			continue
		}
		pax := unsafe { b.px[a] }
		pay := unsafe { b.py[a] }
		ra := unsafe { b.radius[a] }
		mut delta := f32(0)
		if c.kind == 0 {
			pbx := unsafe { b.px[c.b] }
			pby := unsafe { b.py[c.b] }
			rb := unsafe { b.radius[c.b] }
			delta = ra + rb - ((pbx - pax) * c.nx + (pby - pay) * c.ny)
		} else if c.kind == 1 {
			rb := unsafe { st.sr[c.b] }
			delta = ra + rb - ((c.qx - pax) * c.nx + (c.qy - pay) * c.ny)
		} else {
			delta = ra - ((c.qx - pax) * c.nx + (c.qy - pay) * c.ny)
		}
		mut s := delta - slop
		if s < 0 {
			s = 0
		}
		scale := s / (wa + wb) * baumgarte_beta
		pcx := scale * c.nx
		pcy := scale * c.ny
		unsafe {
			b.px[a] = pax - wa * pcx
			b.py[a] = pay - wa * pcy
		}
		if c.kind == 0 {
			unsafe {
				b.px[c.b] = b.px[c.b] + wb * pcx
				b.py[c.b] = b.py[c.b] + wb * pcy
			}
		}
	}
}
