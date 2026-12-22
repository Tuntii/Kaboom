module ui

import memory

// The showcase makes no allocations per frame in steady state; this only means something with -d track_heap.
fn showcase_step(mut c Context, mut st ShowcaseState, page ShowcasePage, t f64, k int) {
	mut inp := Input{
		mouse_x: f32(100 + (k * 7) % 300)
		mouse_y: f32(60 + (k * 5) % 200)
		time_ms: t
	}
	if k % 9 == 0 {
		inp.pressed[0] = true
		inp.down[0] = true
	} else if k % 9 == 1 {
		inp.released[0] = true
	}
	if k % 13 == 5 {
		inp.chars[0] = u32(0x61)
		inp.char_count = 1
	}
	c.begin(inp, 1440, 900, 1.0)
	showcase(mut c, mut st, page)
	c.end()
}

fn test_showcase_steady_state_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	atlas := Atlas.build(1.0) or { panic(err) }
	mut c := Context.new(&atlas, 4096, 8192) or { panic(err) }
	mut st := ShowcaseState.new()
	for k in 0 .. 10 {
		showcase_step(mut c, mut st, .editor, f64(k) * 16, k)
		showcase_step(mut c, mut st, .widgets, f64(k) * 16, k)
	}
	before := memory.heap_alloc_count()
	for k in 10 .. 110 {
		showcase_step(mut c, mut st, .editor, f64(k) * 16, k)
	}
	for k in 110 .. 210 {
		showcase_step(mut c, mut st, .widgets, f64(k) * 16, k)
	}
	assert memory.heap_alloc_count() - before == 0
}

fn test_showcase_no_dropped_cmds() {
	atlas := Atlas.build(1.0) or { panic(err) }
	mut c := Context.new(&atlas, 4096, 8192) or { panic(err) }
	mut st := ShowcaseState.new()
	for page in [ShowcasePage.editor, ShowcasePage.widgets] {
		for k in 0 .. 3 {
			c.begin(Input{ mouse_x: f32(k), mouse_y: 10 }, 1440, 900, 1.0)
			showcase(mut c, mut st, page)
			l := c.end()
			assert l.dropped() == 0, 'lost command: ${l.dropped()}'
		}
		assert c.node_overflow() == 0, 'node overflow: ${c.node_overflow()}'
	}
}

// Editor scenario: open the Add component menu and press Esc, click the x field and type then press Enter,
// hover Play for a hint. Each loop is 14 frames; the menu, the edit and the hint must really be visible
// in the measured frames (so the test does not pass vacuously).
struct EditorRun {
mut:
	menu_open bool
	editing   bool
	tip       bool
}

fn editor_menu_open(c &Context, label string) bool {
	h := c.probe(c.id(label))
	return h >= 0 && c.states[h].id == c.id(label) && c.states[h].flag(off_open)
}

fn editor_script_input(c &Context, j int, t f64) Input {
	target := match j {
		0, 1, 2, 3 { 'add_component' }
		4, 5, 6, 7, 8 { 'x' }
		else { 'Play' }
	}
	r := c.last_rect(target) or { Rect{} }
	mut inp := Input{
		mouse_x: r.x + r.w / 2
		mouse_y: r.y + r.h / 2
		time_ms: t
	}
	match j {
		1, 5 {
			inp.pressed[0] = true
			inp.down[0] = true
		}
		2, 6 {
			inp.released[0] = true
		}
		3 {
			inp.keys[0] = .escape
			inp.key_count = 1
		}
		7 {
			inp.chars[0] = u32(0x37)
			inp.char_count = 1
		}
		8 {
			inp.keys[0] = .enter
			inp.key_count = 1
		}
		else {}
	}
	return inp
}

fn editor_script_step(mut c Context, mut st ShowcaseState, j int, t f64, mut run EditorRun) {
	inp := editor_script_input(&c, j, t)
	c.begin(inp, 1440, 900, 1.0)
	showcase(mut c, mut st, .editor)
	c.end()
	if j == 2 && editor_menu_open(&c, 'add_component') {
		run.menu_open = true
	}
	if j == 6 && c.num_id != 0 {
		run.editing = true
	}
	if (j == 11 || j == 12) && c.tip_shown {
		run.tip = true
	}
}

fn test_showcase_editor_interactions_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	atlas := Atlas.build(1.0) or { panic(err) }
	mut c := Context.new(&atlas, 4096, 8192) or { panic(err) }
	mut st := ShowcaseState.new()
	mut warm := EditorRun{}
	for k in 0 .. 14 {
		editor_script_step(mut c, mut st, k, f64(k) * 600, mut warm)
	}
	mut run := EditorRun{}
	before := memory.heap_alloc_count()
	for k in 14 .. 28 {
		editor_script_step(mut c, mut st, k % 14, f64(k) * 600, mut run)
	}
	assert memory.heap_alloc_count() - before == 0
	assert run.menu_open, 'add component menu did not open'
	assert run.editing, 'x field did not enter editing'
	assert run.tip, 'Play hint was not shown'
}
// Error row path: the field is drawn with the explicit error text; when idle, these frames make 0 allocations
// and exactly one hint node.
const alloc_r_err = 'Sprite.r must be in [0, 1]'

fn number_error_page(mut c Context, mut st ShowcaseState) {
	c.property_row_begin('r')
	c.number_field_ex('r', mut &st.r, NumberFieldOpts{
		decimals: 2
		step:     f32(0.01)
		min:      0
		max:      1
		error:    alloc_r_err
	})
	c.property_row_end()
}

fn test_number_field_error_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	atlas := Atlas.build(1.0) or { panic(err) }
	mut c := Context.new(&atlas, 4096, 8192) or { panic(err) }
	mut st := ShowcaseState.new()
	st.r = 2
	for k in 0 .. 5 {
		c.begin(Input{ time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		number_error_page(mut c, mut st)
		c.end()
	}
	before := memory.heap_alloc_count()
	for k in 5 .. 65 {
		c.begin(Input{ time_ms: f64(k) * 16 }, 1440, 900, 1.0)
		number_error_page(mut c, mut st)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	mut hints := 0
	for i in 0 .. c.n {
		if c.nodes[i].kind == .text && c.nodes[i].text == alloc_r_err {
			hints++
		}
	}
	assert hints == 1, 'error row count: ${hints}'
}

struct VlRun {
mut:
	menu_open bool
}

// Virtual list, text truncation, section, and a menu navigated with the keyboard: 0 allocations in steady state.
fn vl_page(mut c Context, mut run VlRun) {
	r := c.section_ex('vl_sec', 'Rows', SectionOpts{
		trailing_icon: Icon.trash
		trailing_tip:  'Remove'
	})
	if r.open {
		vl := c.virtual_list_begin('vl_list', 10000, row_h, Box{
			dir:    .column
			width:  fixed(200)
			height: fixed(200)
		})
		for k in vl.first .. vl.first + vl.count {
			c.push_id(k)
			c.list_row('vl_row', 'Unsaved changes', k == 3)
			c.pop_id()
		}
		c.virtual_list_end()
	}
	c.text_trunc('Unsaved changes', .body, text_primary, 80)
	if c.menu_button('vl_menu', 'Menu') {
		c.menu_item('One')
		c.menu_item('Two')
		c.menu_item('Three')
		c.menu_end()
	}
	run.menu_open = editor_menu_open(&c, 'vl_menu')
}

// Frame 0: the trigger position is not known yet. Frame 1: the mouse is over the trigger (position from the previous frame),
// 2: press, 3: release (the menu opens). Then on even frames the Down arrow is pressed (the menu stays open, the highlight moves).
fn vl_script_input(c &Context, k int) Input {
	mut inp := Input{
		time_ms: f64(k) * 16
	}
	if k >= 1 && k <= 3 {
		r := c.last_rect('vl_menu') or { Rect{} }
		inp.mouse_x = r.x + r.w / 2
		inp.mouse_y = r.y + r.h / 2
		inp.pressed[0] = k == 2
		inp.down[0] = k == 2
		inp.released[0] = k == 3
	} else if k >= 4 && k % 2 == 0 {
		inp.keys[0] = .down
		inp.key_count = 1
	}
	return inp
}

fn test_virtual_list_text_trunc_menu_zero_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	atlas := Atlas.build(1.0) or { panic(err) }
	mut c := Context.new(&atlas, 4096, 8192) or { panic(err) }
	mut run := VlRun{}
	for k in 0 .. 20 {
		c.begin(vl_script_input(&c, k), 1440, 900, 1.0)
		vl_page(mut c, mut run)
		c.end()
	}
	before := memory.heap_alloc_count()
	for k in 20 .. 120 {
		c.begin(vl_script_input(&c, k), 1440, 900, 1.0)
		vl_page(mut c, mut run)
		c.end()
	}
	assert memory.heap_alloc_count() - before == 0
	assert run.menu_open, 'menu did not stay open'
	assert c.node_overflow() == 0
}
