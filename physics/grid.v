module physics

import kernels
import memory

#flag -ffp-contract=off

// Uzamsal hash ızgarası: hücre koordinatları -> bucket, sayma sıralamasıyla. Tüm bellek arenadan gelir.
pub const buckets = u32(1 << 17)

// Bucket başına girdi (index) listesi; entries[offsets[h]..offsets[h+1]] aralığı, index sırasında.
pub struct Grid {
mut:
	counts  &u32
	offsets &u32
	entries &u32
	cx      &i32
	cy      &i32
	cap     u32
	n       u32
}

// Hücre (cx,cy) için bucket. u32 sarmalı: taşma yok, tanımsız davranış yok.
pub fn hash_cell(cx i32, cy i32) u32 {
	return (u32(cx) * u32(73856093) ^ u32(cy) * u32(19349663)) & (buckets - 1)
}

// Her tahsis 64 bayt hizalı; hizalama boşluğu için tahsis başına 63 bayt payı 64 ile karşılanır.
pub fn Grid.bytes_needed(cap u32) u64 {
	c := u64(cap)
	b := u64(buckets)
	return b * 4 + (b + 1) * 4 + c * 4 + c * 4 + c * 4 + 5 * 64
}

pub fn Grid.new(mut a memory.LinearArena, cap u32) ?Grid {
	m := a.mark()
	c := u64(cap)
	counts := a.alloc_aligned(u64(buckets) * 4, 64) or {
		a.rewind(m)
		return none
	}
	offsets := a.alloc_aligned((u64(buckets) + 1) * 4, 64) or {
		a.rewind(m)
		return none
	}
	entries := a.alloc_aligned(c * 4, 64) or {
		a.rewind(m)
		return none
	}
	cx := a.alloc_aligned(c * 4, 64) or {
		a.rewind(m)
		return none
	}
	cy := a.alloc_aligned(c * 4, 64) or {
		a.rewind(m)
		return none
	}
	return Grid{
		counts:  unsafe { &u32(counts) }
		offsets: unsafe { &u32(offsets) }
		entries: unsafe { &u32(entries) }
		cx:      unsafe { &i32(cx) }
		cy:      unsafe { &i32(cy) }
		cap:     cap
	}
}

// Yeniden kurar: hücreleri hesaplar, sayar, önek toplamı alır, index sırasında yerleştirir (kararlı).
// n kapasiteyi aşarsa kapasiteye kırpılır. Tahsis yapmaz; counts her seferinde sıfırlanır.
pub fn (mut g Grid) build(mode kernels.Simd, px &f32, py &f32, n u32, s f32) {
	cnt := if n > g.cap { g.cap } else { n }
	g.n = cnt
	kernels.cell_coords(mode, px, py, cnt, s, g.cx, g.cy)
	unsafe {
		for h in 0 .. int(buckets) {
			g.counts[h] = 0
		}
		for i in 0 .. int(cnt) {
			h := hash_cell(g.cx[i], g.cy[i])
			g.counts[h]++
		}
		g.offsets[0] = 0
		for h in 0 .. int(buckets) {
			g.offsets[h + 1] = g.offsets[h] + g.counts[h]
			// counts artık yerleştirme imleci: bucket'ın başlangıcı.
			g.counts[h] = g.offsets[h]
		}
		for i in 0 .. int(cnt) {
			h := hash_cell(g.cx[i], g.cy[i])
			g.entries[g.counts[h]] = u32(i)
			g.counts[h]++
		}
	}
}

// Bucket h'nin entries içindeki [start, end) aralığı. h maskelenir; ızgara dışına çıkmaz.
pub fn (g &Grid) bucket(h u32) (u32, u32) {
	b := h & (buckets - 1)
	return unsafe { g.offsets[b] }, unsafe { g.offsets[b + 1] }
}

// Index i'nin hücre koordinatları. i son build'in n değerinden büyükse (0, 0).
pub fn (g &Grid) cell_of(i u32) (i32, i32) {
	if i >= g.n {
		return 0, 0
	}
	return unsafe { g.cx[i] }, unsafe { g.cy[i] }
}
