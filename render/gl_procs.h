#ifndef VCORE_RENDER_GL_PROCS_H
#define VCORE_RENDER_GL_PROCS_H

// GL 2.0+ function pointers. V module globals need -enable-globals; that is why they are C statics.
// The slots match the slot_* constants in gl.v; there is no bounds check.
#define VCORE_GL_SLOTS 40

static void *vcore_gl_slots[VCORE_GL_SLOTS];
// 1 only when every function is loaded; a partial load state is never left behind.
static int vcore_gl_ready_flag = 0;

static void vcore_gl_set(int slot, void *p) { vcore_gl_slots[slot] = p; }
static void *vcore_gl_get(int slot) { return vcore_gl_slots[slot]; }
static int vcore_gl_ready(void) { return vcore_gl_ready_flag; }
static void vcore_gl_set_ready(int v) { vcore_gl_ready_flag = v; }

// Resets all slots and the ready flag.
static void vcore_gl_clear(void) {
	for (int i = 0; i < VCORE_GL_SLOTS; i++) vcore_gl_slots[i] = 0;
	vcore_gl_ready_flag = 0;
}

#endif
