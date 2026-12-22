#ifndef VCORE_CMD_MAIN_RUN_CTX_H
#define VCORE_CMD_MAIN_RUN_CTX_H

// Context of the screenshot hook: a pointer to the local state of the run command. V module globals
// require -enable-globals; that is why the single pointer lives in a C static. Only the main thread reads and writes it.
static void *vcore_run_ctx = 0;

static void vcore_run_set(void *p) { vcore_run_ctx = p; }
static void *vcore_run_get(void) { return vcore_run_ctx; }

#endif
