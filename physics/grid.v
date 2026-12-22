module physics

import kernels
import memory

#flag -ffp-contract=off

// Spatial hash grid: cell coordinates -> bucket, via counting sort. All memory comes from the arena.
pub const buckets = u32(1 << 17)

// Entry (index) list per bucket: the range entries[offsets[h]..offsets[h+1]], in index order.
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

// Bucket for cell (cx,cy). u32 wraparound: no overflow, no undefined behavior.
pub fn hash_cell(cx i32, cy i32) u32 {
	return (u32(cx) * u32(73856093) ^ u32(cy) * u32(19349663)) & (buckets - 1)
}

// Each allocation is 64-byte aligned; the alignment gap is at most 63 bytes per allocation, covered by budgeting 64.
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

// Rebuilds: computes cells, counts, takes a prefix sum, places in index order (stable).
// If n exceeds capacity it is clamped to capacity. Does not allocate; counts is reset every time.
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
			// counts is now the placement cursor: the start of the bucket.
			g.counts[h] = g.offsets[h]
		}
		for i in 0 .. int(cnt) {
			h := hash_cell(g.cx[i], g.cy[i])
			g.entries[g.counts[h]] = u32(i)
			g.counts[h]++
		}
	}
}

// The [start, end) range of bucket h in entries. h is masked; it does not go outside the grid.
pub fn (g &Grid) bucket(h u32) (u32, u32) {
	b := h & (buckets - 1)
	return unsafe { g.offsets[b] }, unsafe { g.offsets[b + 1] }
}

// Cell coordinates of index i. (0, 0) if i >= the n of the last build.
pub fn (g &Grid) cell_of(i u32) (i32, i32) {
	if i >= g.n {
		return 0, 0
	}
	return unsafe { g.cx[i] }, unsafe { g.cy[i] }
}
