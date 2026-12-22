module kernels

// Physics kernels: the scalar and AVX2 paths produce the same result, bit-equal. FMA disabled.
#flag -ffp-contract=off
#include "@VMODROOT/kernels/physics_kernels.c"

pub enum Simd {
	auto
	scalar
	avx2
}

fn C.pk_has_avx2() int

fn C.pk_integrate_velocity_scalar(vx &f32, vy &f32, ax &f32, ay &f32, damp &f32, n u32, dt f32)
fn C.pk_integrate_velocity_avx2(vx &f32, vy &f32, ax &f32, ay &f32, damp &f32, n u32, dt f32)
fn C.pk_integrate_position_scalar(px &f32, py &f32, vx &f32, vy &f32, n u32, dt f32)
fn C.pk_integrate_position_avx2(px &f32, py &f32, vx &f32, vy &f32, n u32, dt f32)
fn C.pk_cell_coords_scalar(px &f32, py &f32, n u32, s f32, cx &i32, cy &i32)
fn C.pk_cell_coords_avx2(px &f32, py &f32, n u32, s f32, cx &i32, cy &i32)

pub fn has_avx2() bool {
	return C.pk_has_avx2() != 0
}

// With .avx2 or .auto requested and no AVX2 on the CPU, the scalar path is returned.
pub fn resolve(mode Simd) Simd {
	if mode == .scalar || !has_avx2() {
		return .scalar
	}
	return .avx2
}

// v = (v + a*dt) * damp
pub fn integrate_velocity(mode Simd, vx &f32, vy &f32, ax &f32, ay &f32, damp &f32, n u32, dt f32) {
	if resolve(mode) == .avx2 {
		C.pk_integrate_velocity_avx2(vx, vy, ax, ay, damp, n, dt)
	} else {
		C.pk_integrate_velocity_scalar(vx, vy, ax, ay, damp, n, dt)
	}
}

// p = p + v*dt
pub fn integrate_position(mode Simd, px &f32, py &f32, vx &f32, vy &f32, n u32, dt f32) {
	if resolve(mode) == .avx2 {
		C.pk_integrate_position_avx2(px, py, vx, vy, n, dt)
	} else {
		C.pk_integrate_position_scalar(px, py, vx, vy, n, dt)
	}
}

// cx = floor(px/s), cy = floor(py/s); out-of-range or NaN -> i32.min
pub fn cell_coords(mode Simd, px &f32, py &f32, n u32, s f32, cx &i32, cy &i32) {
	if resolve(mode) == .avx2 {
		C.pk_cell_coords_avx2(px, py, n, s, cx, cy)
	} else {
		C.pk_cell_coords_scalar(px, py, n, s, cx, cy)
	}
}
