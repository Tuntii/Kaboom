module main

// --screenshot-after-eof is only meaningful with --screenshot: on its own it is a usage error (not a silent no-op).
fn test_screenshot_after_eof_requires_screenshot() {
	assert editor_opts_invalid(EditorOpts{ screenshot_after_eof: true }), 'usage error without a screenshot path'
	assert !editor_opts_invalid(EditorOpts{ screenshot_after_eof: true, screenshot: 'a.png' }), 'valid when a path is given'
	assert !editor_opts_invalid(EditorOpts{ screenshot: 'a.png' }), '--screenshot alone is valid'
}
