// Both paths use the same f32 operation order (multiply and sum separate, no FMA). Compiled with -ffp-contract=off;
// AVX2 bodies are compiled only with target("avx2"). tcc does not support <immintrin.h> or target("avx2"): in a tcc
// build AVX2 entry points are forwarded to the scalar path.
#include "physics_kernels.h"
#include <math.h>
#if !defined(__TINYC__)
#include <immintrin.h>
#endif

int pk_has_avx2(void) {
#if defined(__TINYC__)
	return 0;
#else
	static int cached = -1;
	if (cached < 0) {
		__builtin_cpu_init();
		cached = __builtin_cpu_supports("avx2") ? 1 : 0;
	}
	return cached;
#endif
}

void pk_integrate_velocity_scalar(float *vx, float *vy, const float *ax, const float *ay, const float *damp, uint32_t n, float dt) {
	// Bit-equality assumes canonical NaN inputs: if two different NaN payloads meet in one operation, the paths may
	// give different results.
	for (uint32_t i = 0; i < n; i++) {
		vx[i] = (vx[i] + ax[i] * dt) * damp[i];
		vy[i] = (vy[i] + ay[i] * dt) * damp[i];
	}
}

#if defined(__TINYC__)
void pk_integrate_velocity_avx2(float *vx, float *vy, const float *ax, const float *ay, const float *damp, uint32_t n, float dt) {
	pk_integrate_velocity_scalar(vx, vy, ax, ay, damp, n, dt);
}
#else
__attribute__((target("avx2")))
void pk_integrate_velocity_avx2(float *vx, float *vy, const float *ax, const float *ay, const float *damp, uint32_t n, float dt) {
	const __m256 vdt = _mm256_set1_ps(dt);
	uint32_t i = 0;
	for (; i + 8 <= n; i += 8) {
		__m256 d = _mm256_loadu_ps(damp + i);
		__m256 x = _mm256_mul_ps(_mm256_add_ps(_mm256_loadu_ps(vx + i), _mm256_mul_ps(_mm256_loadu_ps(ax + i), vdt)), d);
		__m256 y = _mm256_mul_ps(_mm256_add_ps(_mm256_loadu_ps(vy + i), _mm256_mul_ps(_mm256_loadu_ps(ay + i), vdt)), d);
		_mm256_storeu_ps(vx + i, x);
		_mm256_storeu_ps(vy + i, y);
	}
	pk_integrate_velocity_scalar(vx + i, vy + i, ax + i, ay + i, damp + i, n - i, dt);
}
#endif

void pk_integrate_position_scalar(float *px, float *py, const float *vx, const float *vy, uint32_t n, float dt) {
	for (uint32_t i = 0; i < n; i++) {
		px[i] = px[i] + vx[i] * dt;
		py[i] = py[i] + vy[i] * dt;
	}
}

#if defined(__TINYC__)
void pk_integrate_position_avx2(float *px, float *py, const float *vx, const float *vy, uint32_t n, float dt) {
	pk_integrate_position_scalar(px, py, vx, vy, n, dt);
}
#else
__attribute__((target("avx2")))
void pk_integrate_position_avx2(float *px, float *py, const float *vx, const float *vy, uint32_t n, float dt) {
	const __m256 vdt = _mm256_set1_ps(dt);
	uint32_t i = 0;
	for (; i + 8 <= n; i += 8) {
		__m256 x = _mm256_add_ps(_mm256_loadu_ps(px + i), _mm256_mul_ps(_mm256_loadu_ps(vx + i), vdt));
		__m256 y = _mm256_add_ps(_mm256_loadu_ps(py + i), _mm256_mul_ps(_mm256_loadu_ps(vy + i), vdt));
		_mm256_storeu_ps(px + i, x);
		_mm256_storeu_ps(py + i, y);
	}
	pk_integrate_position_scalar(px + i, py + i, vx + i, vy + i, n - i, dt);
}
#endif

// floor(p/s) into i32; out-of-range or NaN -> INT32_MIN (same as _mm256_cvttps_epi32).
static int32_t pk_floor_to_i32(float q) {
	float f = floorf(q);
	if (!(f >= -2147483648.0f && f < 2147483648.0f)) {
		return INT32_MIN;
	}
	return (int32_t)f;
}

void pk_cell_coords_scalar(const float *px, const float *py, uint32_t n, float s, int32_t *cx, int32_t *cy) {
	for (uint32_t i = 0; i < n; i++) {
		cx[i] = pk_floor_to_i32(px[i] / s);
		cy[i] = pk_floor_to_i32(py[i] / s);
	}
}

#if defined(__TINYC__)
void pk_cell_coords_avx2(const float *px, const float *py, uint32_t n, float s, int32_t *cx, int32_t *cy) {
	pk_cell_coords_scalar(px, py, n, s, cx, cy);
}
#else
__attribute__((target("avx2")))
void pk_cell_coords_avx2(const float *px, const float *py, uint32_t n, float s, int32_t *cx, int32_t *cy) {
	const __m256 vs = _mm256_set1_ps(s);
	uint32_t i = 0;
	for (; i + 8 <= n; i += 8) {
		__m256 qx = _mm256_floor_ps(_mm256_div_ps(_mm256_loadu_ps(px + i), vs));
		__m256 qy = _mm256_floor_ps(_mm256_div_ps(_mm256_loadu_ps(py + i), vs));
		_mm256_storeu_si256((__m256i *)(cx + i), _mm256_cvttps_epi32(qx));
		_mm256_storeu_si256((__m256i *)(cy + i), _mm256_cvttps_epi32(qy));
	}
	pk_cell_coords_scalar(px + i, py + i, n - i, s, cx + i, cy + i);
}
#endif
