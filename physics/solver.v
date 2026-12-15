module physics

import math

#flag -ffp-contract=off

const restitution_threshold = f32(1.0)
const baumgarte_beta = f32(0.8)
const slop = f32(0.01)

// Temasın sekme katsayısı (R5): dinamik-dinamik ve dinamik-statik daire max; duvar eA.
fn contact_e(b &Bodies, st &Statics, c Contact) f32 {
	ea := unsafe { b.rest[c.a] }
	eb := if c.kind == 0 {
		unsafe { b.rest[c.b] }
	} else if c.kind == 1 {
		unsafe { st.srest[c.b] }
	} else {
		ea
	}
	return if ea > eb { ea } else { eb }
}

// B'nin hızına göre normal göreli hız (vB - vA)·n; statik taraf hızsız.
fn rel_vn(b &Bodies, c Contact) f32 {
	vax := unsafe { b.vx[c.a] }
	vay := unsafe { b.vy[c.a] }
	mut vbx := f32(0)
	mut vby := f32(0)
	if c.kind == 0 {
		vbx = unsafe { b.vx[c.b] }
		vby = unsafe { b.vy[c.b] }
	}
	return (vbx - vax) * c.nx + (vby - vay) * c.ny
}

// Önceki tick'in temasından ısıtmalı başlangıç (R9): a'ya göre sıralı prev'de ikili arama, sonra koşuda
// b, kind, ea, eb eşleşmesi. Bulunursa birikmiş dürtü verilir.
fn warm_acc(prev &Contact, pn u32, c Contact) ?f32 {
	mut lo := u32(0)
	mut hi := pn
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if unsafe { prev[mid].a } < c.a {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for k := lo; k < pn; k++ {
		p := unsafe { prev[k] }
		if p.a != c.a {
			break
		}
		if p.b == c.b && p.kind == c.kind && p.ea == c.ea && p.eb == c.eb {
			return p.acc
		}
	}
	return none
}

// Hız dürtüsü (R8, R9): vbias ön geçişi; ısıtmalı başlangıç; sonra yinelemeler. Birikmiş dürtü acc ≥ 0 ile kırpılır.
// prev/pn önceki tick'in temasları (pn = 0 ise ısıtma yok). Tek temas, pn = 0 için eski tek-geçiş sonucunu verir.
pub fn solve_velocity(b &Bodies, st &Statics, cs &Contact, n u32, prev &Contact, pn u32, iterations u32) {
	for k := u32(0); k < n; k++ {
		c := unsafe { cs[k] }
		vn0 := rel_vn(b, c)
		mut vb := f32(0)
		if vn0 < -restitution_threshold {
			vb = -contact_e(b, st, c) * vn0
		}
		unsafe {
			cs[k].vbias = vb
			cs[k].acc = 0
		}
	}
	for k := u32(0); k < n; k++ {
		c := unsafe { cs[k] }
		wacc := warm_acc(prev, pn, c) or { continue }
		wa := unsafe { b.inv_m[c.a] }
		mut wb := f32(0)
		if c.kind == 0 {
			wb = unsafe { b.inv_m[c.b] }
		}
		if wa + wb == 0 {
			continue
		}
		unsafe {
			cs[k].acc = wacc
			b.vx[c.a] = b.vx[c.a] - wacc * wa * c.nx
			b.vy[c.a] = b.vy[c.a] - wacc * wa * c.ny
		}
		if c.kind == 0 {
			unsafe {
				b.vx[c.b] = b.vx[c.b] + wacc * wb * c.nx
				b.vy[c.b] = b.vy[c.b] + wacc * wb * c.ny
			}
		}
	}
	for _ in 0 .. iterations {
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
			vn := rel_vn(b, c)
			dl := -(vn - c.vbias) / (wa + wb)
			mut na := c.acc + dl
			if na < 0 {
				na = 0
			}
			d := na - c.acc
			unsafe {
				cs[k].acc = na
				b.vx[a] = b.vx[a] - d * wa * c.nx
				b.vy[a] = b.vy[a] - d * wa * c.ny
			}
			if c.kind == 0 {
				unsafe {
					b.vx[c.b] = b.vx[c.b] + d * wb * c.nx
					b.vy[c.b] = b.vy[c.b] + d * wb * c.ny
				}
			}
		}
	}
}

// Konum düzeltmesi (Baumgarte), iterations kez tekrarlanır; her geçişte δ mevcut konumlarla ve saklı n ile yeniden hesaplanır.
pub fn correct_positions(b &Bodies, st &Statics, cs &Contact, n u32, iterations u32) {
	for _ in 0 .. iterations {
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
}
