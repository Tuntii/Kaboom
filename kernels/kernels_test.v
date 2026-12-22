module kernels

import math

const i32_min = i32(-2147483648)

// Local xorshift32; the global rand state is not used.
fn xs_next(s0 u32) u32 {
	mut st := s0
	st ^= st << 13
	st ^= st >> 17
	st ^= st << 5
	return st
}

// Produces deterministic f32 values in [-scale, scale] and places special values at fixed indices.
fn gen_values(seed u32, n int, scale f32) []f32 {
	mut st := seed
	mut out := []f32{len: n}
	for i in 0 .. n {
		st = xs_next(st)
		r := st % 2000001
		out[i] = (f32(r) / f32(1000000.0) - f32(1.0)) * scale
	}
	out[0] = f32(0.0)
	out[1] = f32(-0.0)
	out[2] = f32(1e-40)
	out[3] = f32(3e38)
	out[4] = f32(-3e38)
	out[5] = math.f32_from_bits(0x7fc00000)
	out[6] = f32(-0.0)
	return out
}

fn bits_equal(a []f32, b []f32) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		if math.f32_bits(a[i]) != math.f32_bits(b[i]) {
			return false
		}
	}
	return true
}

fn test_integrate_velocity_bit_equal() {
	n := 1003
	vx := gen_values(0x1234567, n, f32(50.0))
	vy := gen_values(0x89abcde, n, f32(50.0))
	ax := gen_values(0x2468ace, n, f32(3e38))
	ay := gen_values(0x13579bd, n, f32(10.0))
	mut dpm := []f32{len: n}
	for i in 0 .. n {
		dpm[i] = f32(0.5) + f32(0.5) * f32(i % 2)
	}
	dpm[7] = math.f32_from_bits(0x7fc00000)
	dt := f32(1.0) / f32(120.0)
	mut sx := vx.clone()
	mut sy := vy.clone()
	integrate_velocity(.scalar, unsafe { &sx[0] }, unsafe { &sy[0] }, unsafe { &ax[0] }, unsafe { &ay[0] }, unsafe { &dpm[0] }, u32(n), dt)
	if has_avx2() {
		mut vx2 := vx.clone()
		mut vy2 := vy.clone()
		integrate_velocity(.avx2, unsafe { &vx2[0] }, unsafe { &vy2[0] }, unsafe { &ax[0] }, unsafe { &ay[0] }, unsafe { &dpm[0] }, u32(n), dt)
		assert bits_equal(sx, vx2)
		assert bits_equal(sy, vy2)
	}
	assert true
}

fn test_integrate_position_bit_equal() {
	n := 1003
	px := gen_values(0x0badf00, n, f32(500.0))
	py := gen_values(0x0c0ffee, n, f32(500.0))
	vx := gen_values(0x7777777, n, f32(3e38))
	vy := gen_values(0x5555555, n, f32(20.0))
	dt := f32(1.0) / f32(120.0)
	mut spx := px.clone()
	mut spy := py.clone()
	integrate_position(.scalar, unsafe { &spx[0] }, unsafe { &spy[0] }, unsafe { &vx[0] }, unsafe { &vy[0] }, u32(n), dt)
	if has_avx2() {
		mut apx := px.clone()
		mut apy := py.clone()
		integrate_position(.avx2, unsafe { &apx[0] }, unsafe { &apy[0] }, unsafe { &vx[0] }, unsafe { &vy[0] }, u32(n), dt)
		assert bits_equal(spx, apx)
		assert bits_equal(spy, apy)
	}
	assert true
}

fn test_cell_coords_bit_equal() {
	n := 1003
	px := gen_values(0x31415926, n, f32(200.0))
	py := gen_values(0x27182818, n, f32(200.0))
	mut scx := []i32{len: n}
	mut scy := []i32{len: n}
	cell_coords(.scalar, unsafe { &px[0] }, unsafe { &py[0] }, u32(n), f32(0.4), unsafe { &scx[0] }, unsafe { &scy[0] })
	if has_avx2() {
		mut acx := []i32{len: n}
		mut acy := []i32{len: n}
		cell_coords(.avx2, unsafe { &px[0] }, unsafe { &py[0] }, u32(n), f32(0.4), unsafe { &acx[0] }, unsafe { &acy[0] })
		for i in 0 .. n {
			assert acx[i] == scx[i]
			assert acy[i] == scy[i]
		}
	}
	assert true
}

// 16 elements: two AVX2 vector blocks (8 each); every index is checked against the same expected values in both modes.
fn test_cell_coords_values() {
	base := [f32(1.0), f32(-0.1), f32(-0.0), f32(0.49)]
	want_base := [i32(2), -1, 0, 0]
	mut xs := []f32{len: 16}
	mut want := []i32{len: 16}
	for i in 0 .. 16 {
		xs[i] = base[i % 4]
		want[i] = want_base[i % 4]
	}
	for mode in [Simd.scalar, Simd.avx2] {
		mut cx := []i32{len: xs.len}
		mut cy := []i32{len: xs.len}
		cell_coords(mode, unsafe { &xs[0] }, unsafe { &xs[0] }, u32(xs.len), f32(0.5), unsafe { &cx[0] }, unsafe { &cy[0] })
		for i in 0 .. xs.len {
			assert cx[i] == want[i]
			assert cy[i] == want[i]
		}
	}
}

fn test_cell_coords_out_of_range() {
	base := [f32(1e30), f32(-1e30), math.f32_from_bits(0x7fc00000), math.f32_from_bits(0x7f800000)]
	mut xs := []f32{len: 16}
	for i in 0 .. 16 {
		xs[i] = base[i % 4]
	}
	for mode in [Simd.scalar, Simd.avx2] {
		mut cx := []i32{len: xs.len}
		mut cy := []i32{len: xs.len}
		cell_coords(mode, unsafe { &xs[0] }, unsafe { &xs[0] }, u32(xs.len), f32(1.0), unsafe { &cx[0] }, unsafe { &cy[0] })
		for i in 0 .. xs.len {
			assert cx[i] == i32_min
			assert cy[i] == i32_min
		}
	}
}

fn test_velocity_negative_zero_identity() {
	base := [f32(-0.0), f32(0.0), f32(1.5), math.f32_from_bits(0x7fc00000)]
	mut inputs := []f32{len: 16}
	mut ones := []f32{len: 16}
	mut zeros := []f32{len: 16}
	for i in 0 .. 16 {
		inputs[i] = base[i % 4]
		ones[i] = f32(1.0)
		zeros[i] = f32(-0.0)
	}
	for mode in [Simd.scalar, Simd.avx2] {
		mut vx := inputs.clone()
		mut vy := inputs.clone()
		integrate_velocity(mode, unsafe { &vx[0] }, unsafe { &vy[0] }, unsafe { &zeros[0] }, unsafe { &zeros[0] }, unsafe { &ones[0] }, u32(inputs.len), f32(1.0) / f32(120.0))
		for i in 0 .. inputs.len {
			assert math.f32_bits(vx[i]) == math.f32_bits(inputs[i])
			assert math.f32_bits(vy[i]) == math.f32_bits(inputs[i])
		}
	}
}
