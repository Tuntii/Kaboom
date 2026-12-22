#ifndef VCORE_CJ_ARENA_H
#define VCORE_CJ_ARENA_H

// cJSON's memory hooks and node accessors. V globals need -enable-globals; the cursor
// therefore lives here, in a single TU. Only one Server uses these hooks at a time.
#include <stddef.h>

static unsigned char *vcore_cj_base = NULL;
static unsigned long long vcore_cj_cap = 0;
static unsigned long long vcore_cj_off = 0;
static int vcore_cj_failed = 0;

// Bump allocation, aligned to 16 bytes. Returns NULL and sets the failure flag when it does not fit; free is a no-op.
static void *vcore_cj_malloc(size_t sz) {
	unsigned long long start = vcore_cj_off + ((16 - (vcore_cj_off & 15)) & 15);
	if (vcore_cj_base == NULL || start > vcore_cj_cap || sz > vcore_cj_cap - start) {
		vcore_cj_failed = 1;
		return NULL;
	}
	vcore_cj_off = start + sz;
	return vcore_cj_base + start;
}

static void vcore_cj_free(void *p) {
	(void)p;
}

// Binds the region; if base is NULL, every allocation returns NULL.
void vcore_cj_set(unsigned char *base, unsigned long long cap) {
	vcore_cj_base = base;
	vcore_cj_cap = cap;
	vcore_cj_off = 0;
	vcore_cj_failed = 0;
}

// Called on every request: all nodes and buffers of the previous request are reclaimed.
void vcore_cj_reset(void) {
	vcore_cj_off = 0;
	vcore_cj_failed = 0;
}

unsigned long long vcore_cj_used(void) {
	return vcore_cj_off;
}

int vcore_cj_exhausted(void) {
	return vcore_cj_failed;
}

// Switches the region and sets the counter to off; returns the number of bytes used in the old region (for restore).
unsigned long long vcore_cj_switch(unsigned char *base, unsigned long long cap, unsigned long long off) {
	unsigned long long old = vcore_cj_off;
	vcore_cj_base = base;
	vcore_cj_cap = cap;
	vcore_cj_off = off;
	vcore_cj_failed = 0;
	return old;
}

// Changes the value of a number node in place; allocates no memory (for pre-built array placeholders).
void vcore_cj_set_num(cJSON *item, double x) {
	cJSON_SetNumberValue(item, x);
}

void vcore_cj_install(void) {
	cJSON_Hooks h;
	h.malloc_fn = vcore_cj_malloc;
	h.free_fn = vcore_cj_free;
	cJSON_InitHooks(&h);
}

cJSON *vcore_cj_child(const cJSON *item) {
	return item ? item->child : NULL;
}

cJSON *vcore_cj_next(const cJSON *item) {
	return item ? item->next : NULL;
}

const char *vcore_cj_key(const cJSON *item) {
	return item ? item->string : NULL;
}

#endif
