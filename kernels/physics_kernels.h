#ifndef PHYSICS_KERNELS_H
#define PHYSICS_KERNELS_H

#include <stdint.h>

// 1 ise CPU AVX2 destekler (önbellekli).
int pk_has_avx2(void);

void pk_integrate_velocity_scalar(float *vx, float *vy, const float *ax, const float *ay, const float *damp, uint32_t n, float dt);
void pk_integrate_velocity_avx2(float *vx, float *vy, const float *ax, const float *ay, const float *damp, uint32_t n, float dt);

void pk_integrate_position_scalar(float *px, float *py, const float *vx, const float *vy, uint32_t n, float dt);
void pk_integrate_position_avx2(float *px, float *py, const float *vx, const float *vy, uint32_t n, float dt);

void pk_cell_coords_scalar(const float *px, const float *py, uint32_t n, float s, int32_t *cx, int32_t *cy);
void pk_cell_coords_avx2(const float *px, const float *py, uint32_t n, float s, int32_t *cx, int32_t *cy);

#endif
