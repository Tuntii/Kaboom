module render

// The slot table (gl_procs.h) and the name list must have the same size: an extra name would silently write past the array.
fn test_gl_name_table_matches_slot_count() {
	assert gl_fn_names.len == C.VCORE_GL_SLOTS, 'gl_fn_names ${gl_fn_names.len} ad, VCORE_GL_SLOTS ${C.VCORE_GL_SLOTS}'
}
