module ui

import math
import memory

// v test compiles each file separately: the frame helpers are the same as in widgets_test.v.
fn wgt_atlas() Atlas {
	return Atlas.build(1.0) or { panic(err) }
}

fn mouse_at(x f32, y f32) Input {
	return Input{
		mouse_x: x
		mouse_y: y
	}
}

fn press_at(x f32, y f32) Input {
	mut inp := mouse_at(x, y)
	inp.down[0] = true
	inp.pressed[0] = true
	return inp
}

fn release_at(x f32, y f32) Input {
	mut inp := mouse_at(x, y)
	inp.released[0] = true
	return inp
}

fn timed(inp Input, t f64) Input {
	mut out := inp
	out.time_ms = t
	return out
}

// Interaction uses the previous frame's layout: each input is processed over two frames; edge events only in the second pass.
fn wgt_frame(mut c Context, inp Input, body fn (mut c Context)) {
	mut warm := inp
	warm.pressed = [3]bool{}
	warm.released = [3]bool{}
	warm.key_count = 0
	warm.char_count = 0
	warm.wheel_y = 0
	c.begin(warm, 400, 300, 1.0)
	body(mut c)
	c.end()
	c.begin(inp, 400, 300, 1.0)
	body(mut c)
	c.end()
}

// Input widget tests; frames are processed in two passes with wgt_frame.
struct InTally {
mut:
	buf     TextBuf
	value   f32
	enter   int
	changed int
	sel     int
	open    bool
	tip     bool
	last    NumberFieldResult
	commits int
	err     string
}

fn in_fmt(v f32, dec int) string {
	mut out := [32]u8{}
	n := format_f32(v, dec, mut out)
	return out[..n].bytestr()
}

fn in_parse(s string) f32 {
	return parse_f32(s) or { f32(-999) }
}

fn in_no_parse(s string) bool {
	_ := parse_f32(s) or { return true }
	return false
}

// Every code point of the text goes in as a separate character; allocation-free (the literal is not sliced).
fn in_text(s string) Input {
	mut inp := Input{}
	mut k := 0
	for k < s.len {
		cp, nx := utf8_next(s, k)
		inp.chars[inp.char_count] = cp
		inp.char_count++
		k = nx
	}
	return inp
}

fn in_key(k Key) Input {
	mut inp := Input{}
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

fn test_format_f32_cases() {
	assert in_fmt(1.5, 2) == '1.50'
	assert in_fmt(-f32(0), 1) == '0.0'
	assert in_fmt(12345.678, 1) == '12345.7'
	assert in_fmt(f32(math.nan()), 0) == 'nan'
	assert in_fmt(f32(math.inf(1)), 0) == 'inf'
	assert in_fmt(-3, 0) == '-3'
}

fn test_parse_f32_cases() {
	assert in_parse('1.5') == 1.5
	assert in_parse('-2') == -2
	assert in_parse('.5') == 0.5
	assert in_parse('1e3') == 1000
	assert in_no_parse('')
	assert in_no_parse('abc')
	assert in_no_parse('1.2.3')
}

fn test_text_field_typing_and_backspace() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('field')
	wgt_frame(mut c, in_text('çay'), body)
	assert t.buf.str() == 'çay'
	assert t.buf.len == 4
	wgt_frame(mut c, in_key(.backspace), body)
	assert t.buf.str() == 'ça'
	assert t.buf.len == 3
}

fn test_text_field_escape_restores() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	t.buf.set('ab')
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	wgt_frame(mut c, in_text('c'), body)
	assert t.buf.str() == 'abc'
	wgt_frame(mut c, in_key(.escape), body)
	assert t.buf.str() == 'ab'
	assert c.focused_id() != c.id('field')
}

fn test_text_field_capacity() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	// 300 'é' (2 bytes each): the last code point that fits in 256 bytes must stay whole.
	for _ in 0 .. 60 {
		wgt_frame(mut c, in_text('ééééé'), body)
	}
	s := t.buf.str()
	assert t.buf.len <= 256
	assert t.buf.len == 256
	mut k := 0
	mut ok := true
	for k < s.len {
		cp, nx := utf8_next(s, k)
		if cp != 0xE9 {
			ok = false
		}
		k = nx
	}
	assert ok && k == 256
}

// A space key in a text field inserts a space (Space produces no click); Enter confirms once.
fn test_text_field_space_and_enter_once() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	mut sp := in_text('a ')
	sp.keys[0] = .space
	sp.key_count = 1
	wgt_frame(mut c, sp, body)
	assert t.buf.str() == 'a '
	assert t.enter == 0
	wgt_frame(mut c, in_key(.enter), body)
	assert t.enter == 1
	wgt_frame(mut c, Input{}, body)
	assert t.enter == 1
}

fn in_drag(mut c Context, body fn (mut c Context), shift bool) {
	wgt_frame(mut c, mouse_at(10, 10), body)
	wgt_frame(mut c, press_at(10, 10), body)
	mut mv := mouse_at(50, 10)
	mv.down[0] = true
	mv.shift = shift
	wgt_frame(mut c, mv, body)
	wgt_frame(mut c, release_at(50, 10), body)
}

fn in_drag_value(atl &Atlas, min f32, max f32, shift bool) f32 {
	mut c := Context.new(atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp, min, max] (mut c Context) {
		c.number_field('n', mut &tp.value, 'px', 0, 1, min, max)
	}
	in_drag(mut c, body, shift)
	return t.value
}

// 40 px drag, step 1: 40 / 4 = 10; Shift ×10; max clamps at 50.
fn test_number_field_drag_changes_value() {
	mut atl := wgt_atlas()
	assert in_drag_value(&atl, 0, 0, false) == 10
	assert in_drag_value(&atl, 0, 0, true) == 100
	assert in_drag_value(&atl, 0, 50, true) == 50
}

fn in_typed(atl &Atlas, text string) (f32, int) {
	mut c := Context.new(atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
	}
	wgt_frame(mut c, mouse_at(10, 10), body)
	wgt_frame(mut c, press_at(10, 10), body)
	wgt_frame(mut c, release_at(10, 10), body)
	wgt_frame(mut c, in_text(text), body)
	wgt_frame(mut c, in_key(.enter), body)
	return t.value, t.changed
}

fn test_number_field_typed_entry() {
	mut atl := wgt_atlas()
	v, n := in_typed(&atl, '2.5')
	assert v == 2.5
	assert n == 1
	bad, m := in_typed(&atl, 'x')
	assert bad == 0
	assert m == 0
}

fn test_menu_opens_selects_closes() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel = 1
			}
			if c.menu_item('two') {
				tp.sel = 2
			}
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1000), body)
	assert t.open
	// When the open animation finishes, the first item (y 36..62) is clicked.
	wgt_frame(mut c, timed(mouse_at(10, 45), 1200), body)
	wgt_frame(mut c, timed(press_at(10, 45), 1200), body)
	wgt_frame(mut c, timed(release_at(10, 45), 1200), body)
	assert t.sel == 1
	wgt_frame(mut c, timed(mouse_at(300, 200), 1300), body)
	assert !t.open

	// An outside click closes the menu.
	wgt_frame(mut c, timed(mouse_at(5, 5), 1400), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1400), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1400), body)
	assert t.open
	wgt_frame(mut c, timed(press_at(300, 200), 1500), body)
	assert !t.open
}

fn test_menu_open_animates() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1000), body)
	assert t.open
	assert c.menu_alpha < 1
	wgt_frame(mut c, timed(mouse_at(300, 200), 1100), body)
	assert c.menu_alpha == 1
}

fn test_tooltip_after_delay() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		c.button('x', .secondary)
		c.tooltip('hint')
		tp.tip = c.tip_shown
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(mouse_at(5, 5), 1400), body)
	assert !t.tip
	wgt_frame(mut c, timed(mouse_at(5, 5), 1600), body)
	assert t.tip
}

// Scene: two tabs (x, field), typing, Backspace, number drag, menu opening, hint.
fn in_scenario(mut c Context, body fn (mut c Context), t0 f64) bool {
	wgt_frame(mut c, timed(in_key(.tab), t0), body)
	wgt_frame(mut c, timed(in_key(.tab), t0 + 50), body)
	wgt_frame(mut c, timed(in_text('ab'), t0 + 100), body)
	wgt_frame(mut c, timed(in_key(.backspace), t0 + 200), body)
	wgt_frame(mut c, timed(mouse_at(10, 70), t0 + 300), body)
	wgt_frame(mut c, timed(press_at(10, 70), t0 + 400), body)
	mut mv := mouse_at(50, 70)
	mv.down[0] = true
	wgt_frame(mut c, timed(mv, t0 + 500), body)
	wgt_frame(mut c, timed(release_at(50, 70), t0 + 600), body)
	wgt_frame(mut c, timed(mouse_at(10, 98), t0 + 700), body)
	wgt_frame(mut c, timed(press_at(10, 98), t0 + 800), body)
	wgt_frame(mut c, timed(release_at(10, 98), t0 + 900), body)
	wgt_frame(mut c, timed(mouse_at(10, 10), t0 + 1000), body)
	wgt_frame(mut c, timed(mouse_at(10, 10), t0 + 1300), body)
	wgt_frame(mut c, timed(mouse_at(10, 10), t0 + 1600), body)
	return c.tip_shown
}

// With -d track_heap: typing, dragging, the open menu and hint frames make no V heap allocations.
fn test_input_widgets_zero_heap_allocs() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		c.button('x', .secondary)
		c.tooltip('hint')
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel++
			}
			c.menu_end()
		}
	}
	in_scenario(mut c, body, 1000)
	before := memory.heap_alloc_count()
	shown := in_scenario(mut c, body, 10000)
	assert memory.heap_alloc_count() == before
	assert shown
}

// Click: hover, press, release (three frames).
fn in_tap(mut c Context, body fn (mut c Context), x f32, y f32) {
	wgt_frame(mut c, mouse_at(x, y), body)
	wgt_frame(mut c, press_at(x, y), body)
	wgt_frame(mut c, release_at(x, y), body)
}

// The field's node rectangle and the cursor (1 px box) rectangle inside it.
fn in_field_caret(c &Context, fid u32) (Rect, Rect) {
	mut fi := -1
	for i in 0 .. c.n {
		if c.nodes[i].id == fid && c.nodes[i].kind == .plain {
			fi = i
			break
		}
	}
	assert fi >= 0
	f := c.nodes[fi]
	field := Rect{
		x: f.pos[0]
		y: f.pos[1]
		w: f.sz[0]
		h: f.sz[1]
	}
	mut caret := Rect{}
	for j in 0 .. c.n {
		nd := c.nodes[j]
		if nd.parent == fi && nd.kind == .plain && nd.sz[0] == 1 {
			caret = Rect{
				x: nd.pos[0]
				y: nd.pos[1]
				w: nd.sz[0]
				h: nd.sz[1]
			}
		}
	}
	return field, caret
}

// A number field being edited is committed when it loses focus (clicking the text field).
fn test_number_commits_when_text_field_takes_focus() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	in_tap(mut c, body, 10, 10)
	wgt_frame(mut c, in_text('7'), body)
	assert t.value == 0
	in_tap(mut c, body, 10, 40)
	assert t.value == 7
	assert t.changed == 1
}

// An empty frame does not change the first key: the first typed text replaces the text, later ones are appended.
fn test_number_first_keystroke_replaces_after_idle() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 12
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
	}
	in_tap(mut c, body, 10, 10)
	wgt_frame(mut c, Input{}, body)
	wgt_frame(mut c, in_text('5'), body)
	wgt_frame(mut c, in_key(.enter), body)
	assert t.value == 5
	assert t.changed == 1
}

// Text longer than the text field's width: the cursor stays inside the field; Home resets the offset.
fn test_text_field_scrolls_caret_in_view() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 80) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	// At most 32 characters arrive in one frame (platform limit).
	wgt_frame(mut c, in_text('abcdefghijklmnopqrstuvwxyz'), body)
	wgt_frame(mut c, in_text('0123456789'), body)
	fid := c.id('field')
	assert c.states[c.probe(fid)].scroll > 0
	field, caret := in_field_caret(&c, fid)
	assert caret.x >= field.x && caret.x + caret.w <= field.x + field.w

	wgt_frame(mut c, in_key(.home), body)
	assert c.states[c.probe(fid)].scroll == 0
	field2, caret2 := in_field_caret(&c, fid)
	assert caret2.x >= field2.x && caret2.x + caret2.w <= field2.x + field2.w
}

// Tab leaves a number field and applies the edit; Tab from a text field goes back to the number field.
fn test_tab_leaves_number_field_and_commits() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('n')
	wgt_frame(mut c, in_key(.enter), body)
	wgt_frame(mut c, in_text('7'), body)
	wgt_frame(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('field')
	assert t.value == 7
	assert t.changed == 1
	wgt_frame(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('n')
}

// Space in a number field starts editing (one trigger); Enter applies the value once.
fn test_number_space_starts_enter_commits_once() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, 'px', 0, 1, 0, 0) {
			tp.changed++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	wgt_frame(mut c, in_key(.space), body)
	assert t.changed == 0
	assert c.num_id == c.id('n')
	wgt_frame(mut c, in_text('4'), body)
	wgt_frame(mut c, in_key(.enter), body)
	assert t.value == 4
	assert t.changed == 1
	wgt_frame(mut c, Input{}, body)
	assert t.changed == 1
}

// Esc closes the open menu.
fn test_menu_closes_on_escape() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_end()
		}
	}
	in_tap(mut c, body, 5, 5)
	assert t.open
	wgt_frame(mut c, in_key(.escape), body)
	assert !t.open
}

// The number field always shows its set number of decimals: -4 → "-4.00".
fn test_number_field_fixed_decimals() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: -4
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		c.number_field('n', mut &tp.value, 'm', 2, 0.1, -100, 100)
	}
	wgt_frame(mut c, Input{}, body)
	mut s := ''
	for b in c.num_bufs[0] {
		if b == 0 {
			break
		}
		s += b.ascii_str()
	}
	assert s == '-4.00'
}

// The menu width is not narrower than the trigger or menu_min_w; the item fills the menu's inner width.
fn test_menu_min_width() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	mut rw := MenuRects{}
	mut rp := &rw
	// Sizes are read from the previous frame (prev_rect); they fill in on the frames where the menu stays open.
	body := fn [mut tp, mut rp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_item('First')
			c.menu_end()
		}
		c.push_id(1)
		mid := c.id('m')
		c.pop_id()
		c.push_id(2)
		iid := c.id('First')
		c.pop_id()
		if r := c.prev_rect(c.id('m')) {
			rp.trig_w = r.w
		}
		if r := c.prev_rect(mid) {
			rp.menu_w = r.w
		}
		if r := c.prev_rect(iid) {
			rp.item_w = r.w
		}
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1000), body)
	assert t.open
	wgt_frame(mut c, timed(mouse_at(6, 6), 1200), body)
	assert rw.menu_w >= rw.trig_w
	assert rw.menu_w >= menu_min_w
	assert rw.item_w == rw.menu_w - 2 * space_1
}

struct MenuRects {
mut:
	trig_w f32
	menu_w f32
	item_w f32
}

fn in_key_rep(k Key) Input {
	mut inp := in_key(k)
	inp.key_repeat[0] = true
	return inp
}

// When the number field is hidden, its pending edit is dropped; if the agent changes the value, the field shown again does not write the old text.
fn test_hidden_number_edit_is_discarded() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 3
		open:  true
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if tp.open {
			c.push_id(1)
			if c.number_field('x', mut &tp.value, '', 0, 1, 0, 0) {
				tp.changed++
			}
			c.pop_id()
		}
	}
	in_tap(mut c, body, 20, 10)
	wgt_frame(mut c, in_text('9'), body)
	assert c.num_id != 0
	t.open = false
	wgt_frame(mut c, Input{}, body)
	assert c.num_id == 0
	t.value = 5
	t.open = true
	wgt_frame(mut c, Input{}, body)
	in_tap(mut c, body, 20, 10)
	wgt_frame(mut c, in_key(.enter), body)
	assert t.value == 5
	assert t.changed == 0
}

// A press on a panel with an unfocusable id drops focus; the pending number edit is applied on this blur.
fn test_click_on_panel_blurs_number_field() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, '', 0, 1, 0, 0) {
			tp.changed++
		}
		c.open('scene', Box{
			width:  fixed(200)
			height: fixed(100)
		})
		c.close()
	}
	in_tap(mut c, body, 20, 10)
	wgt_frame(mut c, in_text('9'), body)
	wgt_frame(mut c, mouse_at(60, 60), body)
	wgt_frame(mut c, press_at(60, 60), body)
	assert c.focused_id() == 0
	wgt_frame(mut c, release_at(60, 60), body)
	assert t.value == 9
	assert t.changed == 1
}

// A 2 px jitter is not a drag: the value stays the same and editing opens.
fn test_number_jitter_click_enters_edit_without_change() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 5
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, '', 0, 1, 0, 0) {
			tp.changed++
		}
	}
	wgt_frame(mut c, mouse_at(20, 10), body)
	wgt_frame(mut c, press_at(20, 10), body)
	mut mv := mouse_at(22, 10)
	mv.down[0] = true
	wgt_frame(mut c, mv, body)
	wgt_frame(mut c, release_at(22, 10), body)
	assert c.num_id == c.id('n')
	assert t.value == 5
	assert t.changed == 0
}

// A drag past the threshold (3 px): the first delta is measured from the press; 10 px, step 1 → 2.5.
fn test_number_drag_past_threshold_changes_value() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field('n', mut &tp.value, '', 0, 1, 0, 0) {
			tp.changed++
		}
	}
	wgt_frame(mut c, mouse_at(20, 10), body)
	wgt_frame(mut c, press_at(20, 10), body)
	mut mv := mouse_at(30, 10)
	mv.down[0] = true
	wgt_frame(mut c, mv, body)
	wgt_frame(mut c, release_at(30, 10), body)
	assert t.value == 2.5
	assert t.changed == 1
	assert c.num_id == 0
}

// Decimal comma (Turkish keyboard numpad): 2,5 → 2.5; more than one comma is invalid.
fn test_parse_f32_accepts_decimal_comma() {
	assert in_parse('2,5') == 2.5
	assert in_no_parse('1,2,3')
}

// An unfinished property row (no property_row_end) does not stretch the number field in the next frame.
fn test_in_prop_reset_each_frame() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if tp.open {
			c.property_row_begin('row')
		} else {
			if c.number_field('n', mut &tp.value, '', 0, 1, 0, 0) {
				tp.changed++
			}
		}
	}
	t.open = true
	wgt_frame(mut c, Input{}, body)
	t.open = false
	wgt_frame(mut c, Input{}, body)
	mut fi := -1
	for i in 0 .. c.n {
		if c.nodes[i].id == c.id('n') && c.nodes[i].kind == .plain {
			fi = i
		}
	}
	assert fi >= 0
	assert c.nodes[fi].sz[0] == num_field_w
}

fn test_backspace_repeat_deletes_again() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.text_field('field', mut tp.buf, 120) {
			tp.enter++
		}
	}
	wgt_frame(mut c, in_key(.tab), body)
	wgt_frame(mut c, in_text('abc'), body)
	wgt_frame(mut c, in_key(.backspace), body)
	assert t.buf.str() == 'ab'
	wgt_frame(mut c, in_key_rep(.backspace), body)
	assert t.buf.str() == 'a'
}

// Single pass: events are only processed in this frame (so it can be measured which frame the drag events arrive in).
fn nf_once(mut c Context, inp Input, body fn (mut c Context)) {
	c.begin(inp, 400, 300, 1.0)
	body(mut c)
	c.end()
}

fn nf_held(x f32, y f32) Input {
	mut inp := mouse_at(x, y)
	inp.down[0] = true
	return inp
}

fn nf_text_nodes(c &Context, s string) int {
	mut n := 0
	for i in 0 .. c.n {
		if c.nodes[i].kind == .text && c.nodes[i].text == s {
			n++
		}
	}
	return n
}

fn nf_glyphs_with(l &DrawList, col u32) int {
	mut n := 0
	for i in 0 .. l.len() {
		cmd := l.at(i)
		if cmd.kind == u32(DrawKind.glyph) && cmd.color == col {
			n++
		}
	}
	return n
}

fn nf_rects_with_border(l &DrawList, col u32) int {
	mut n := 0
	for i in 0 .. l.len() {
		cmd := l.at(i)
		if cmd.kind == u32(DrawKind.rect) && cmd.border_color == col {
			n++
		}
	}
	return n
}

// Drag: the threshold frame is drag_started (and the value changes); a held frame produces no event; the release is drag_ended.
fn test_number_field_drag_events() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{ step: 1 })
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, nf_held(20, 10), body)
	assert t.last.drag_started
	assert t.last.changed
	assert t.value == 2.5
	nf_once(mut c, nf_held(20, 10), body)
	assert !t.last.drag_started
	assert !t.last.changed
	assert !t.last.drag_ended
	nf_once(mut c, release_at(20, 10), body)
	assert t.last.drag_ended
	assert !t.last.drag_started
	nf_once(mut c, Input{}, body)
	assert !t.last.drag_ended
	assert !t.last.drag_started
	assert !t.last.changed
	assert !t.last.drag_cancelled
}

// Esc during a drag: the value returns to the start, drag_cancelled is reported; the release does not produce drag_ended.
fn test_number_field_drag_cancel_reports() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 5
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{ step: 1 })
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, nf_held(20, 10), body)
	assert t.value == 7.5
	mut esc := nf_held(20, 10)
	esc.keys[0] = .escape
	esc.key_count = 1
	nf_once(mut c, esc, body)
	assert t.last.drag_cancelled
	assert !t.last.drag_ended
	assert t.last.changed
	assert t.value == 5
	nf_once(mut c, release_at(20, 10), body)
	assert !t.last.drag_ended
	assert !t.last.drag_cancelled
	assert c.num_id == 0
	assert t.value == 5
}

// After click and release, "3" + Enter: committed and changed are reported together.
fn test_number_field_typed_commit_reports() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.num_id != 0
	nf_once(mut c, in_text('3'), body)
	assert !t.last.committed
	nf_once(mut c, in_key(.enter), body)
	assert t.last.committed
	assert t.last.changed
	assert t.value == 3
	nf_once(mut c, Input{}, body)
	assert !t.last.committed
	assert !t.last.changed
}

// Read-only: click, drag and typing do not change the value and do not take focus; the text is drawn in text_muted.
fn test_number_field_readonly_ignores_input() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 4
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			readonly: true
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	assert c.focused_id() == 0
	nf_once(mut c, nf_held(60, 10), body)
	nf_once(mut c, release_at(60, 10), body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.num_id == 0
	nf_once(mut c, in_text('9'), body)
	nf_once(mut c, in_key(.enter), body)
	assert t.value == 4
	assert !t.last.changed
	assert !t.last.drag_started
	assert !t.last.committed
	assert nf_glyphs_with(c.list, u32(text_muted)) > 0
	assert nf_glyphs_with(c.list, u32(text_primary)) == 0
}

// Error: the border is danger, and the danger-colored error text (glyphs) is drawn as one row.
fn test_number_field_error_draws_hint() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 2
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			error: 'Sprite.r must be in [0, 1]'
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, Input{}, body)
	assert nf_rects_with_border(c.list, u32(danger)) > 0
	assert nf_text_nodes(&c, 'Sprite.r must be in [0, 1]') == 1
	assert nf_glyphs_with(c.list, u32(danger)) > 0
}

// If the focused field changes from outside, the user's text stays visible until editing ends; after Esc, the new value.
fn test_number_field_external_change_while_editing() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 3
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			decimals: 0
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.num_id != 0
	t.value = 7
	nf_once(mut c, Input{}, body)
	assert c.num_id != 0
	assert nf_text_nodes(&c, '3') == 1
	assert nf_text_nodes(&c, '7') == 0
	assert t.value == 7
	nf_once(mut c, in_key(.escape), body)
	assert c.num_id == 0
	assert t.value == 7
	nf_once(mut c, Input{}, body)
	assert nf_text_nodes(&c, '7') == 1
	assert nf_text_nodes(&c, '3') == 0
}

// In edit mode the keyboard is captured (number and text field); it is released when editing ends.
fn test_keyboard_captured_while_editing() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t

	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{})
		c.text_field('field', mut tp.buf, 120)
	}
	nf_once(mut c, Input{}, body)
	assert !c.keyboard_captured()
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.keyboard_captured()
	nf_once(mut c, in_key(.enter), body)
	assert !c.keyboard_captured()
	nf_once(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('n')
	nf_once(mut c, in_key(.tab), body)
	assert c.focused_id() == c.id('field')
	nf_once(mut c, Input{}, body)
	assert c.keyboard_captured()
}

// When focus moves to another element (a panel) by a click, the pending edit is committed once; it does not repeat in later frames.
fn test_number_field_blur_commits_once() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		r := c.number_field_ex('n', mut &tp.value, NumberFieldOpts{})
		if r.committed {
			tp.commits++
		}
		if r.changed {
			tp.changed++
		}
		c.open('scene', Box{
			width:  fixed(200)
			height: fixed(100)
		})
		c.close()
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.num_id != 0
	nf_once(mut c, in_text('5'), body)
	assert t.commits == 0
	nf_once(mut c, press_at(60, 60), body)
	assert t.commits == 1
	assert t.value == 5
	assert c.num_id == 0
	nf_once(mut c, release_at(60, 60), body)
	nf_once(mut c, Input{}, body)
	nf_once(mut c, Input{}, body)
	assert t.commits == 1
	assert t.changed == 1
}

// Unparseable text (abc) + Enter: no commit, the value does not change.
fn test_number_field_unparseable_not_committed() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 4
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	nf_once(mut c, in_text('abc'), body)
	nf_once(mut c, in_key(.enter), body)
	assert !t.last.committed
	assert !t.last.changed
	assert t.value == 4
	assert c.num_id == 0
}

// While editing, the external value becomes 7; the user types "3" + Enter: value 3, commit and changed.
fn test_number_field_external_change_then_enter_commits() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 1
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			decimals: 0
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	assert c.num_id != 0
	t.value = 7
	nf_once(mut c, in_text('3'), body)
	nf_once(mut c, in_key(.enter), body)
	assert t.value == 3
	assert t.last.committed
	assert t.last.changed
	assert c.num_id == 0
}

struct MenuKbProbe {
mut:
	open bool
	sel  int
}

fn menu_key_at(k Key, t f64) Input {
	mut inp := Input{
		time_ms: t
	}
	inp.keys[0] = k
	inp.key_count = 1
	return inp
}

// In a menu opened with the mouse, Down ×2 highlights the second item, Enter selects it; Esc closes the menu.
fn test_menu_keyboard_navigation() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := MenuKbProbe{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel = 1
			}
			if c.menu_item('two') {
				tp.sel = 2
			}
			if c.menu_item('three') {
				tp.sel = 3
			}
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1000), body)
	assert t.open
	wgt_frame(mut c, timed(menu_key_at(.down, 1200), 1200), body)
	wgt_frame(mut c, timed(menu_key_at(.down, 1200), 1200), body)
	wgt_frame(mut c, timed(menu_key_at(.enter, 1200), 1200), body)
	assert t.sel == 2
	wgt_frame(mut c, timed(mouse_at(300, 200), 1300), body)
	assert !t.open

	// Reopen; Down moves the highlight, Esc closes the menu (no selection).
	wgt_frame(mut c, timed(mouse_at(5, 5), 1400), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1400), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1400), body)
	assert t.open
	wgt_frame(mut c, timed(menu_key_at(.down, 1500), 1500), body)
	wgt_frame(mut c, timed(menu_key_at(.escape, 1500), 1500), body)
	assert !t.open
	assert t.sel == 2
}

// Menu opened with the keyboard: Tab to the trigger, Enter opens it (first item highlighted), Down, Enter selects the second item.
fn test_keyboard_opened_menu_selects_second_item() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := MenuKbProbe{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel = 1
			}
			if c.menu_item('two') {
				tp.sel = 2
			}
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(300, 200), 1000), body)
	wgt_frame(mut c, timed(menu_key_at(.tab, 1000), 1000), body)
	wgt_frame(mut c, timed(menu_key_at(.enter, 1100), 1100), body)
	assert t.open
	assert t.sel == 0
	wgt_frame(mut c, timed(menu_key_at(.down, 1200), 1200), body)
	wgt_frame(mut c, timed(menu_key_at(.enter, 1300), 1300), body)
	assert t.sel == 2
	wgt_frame(mut c, timed(mouse_at(300, 200), 1400), body)
	assert !t.open
}

// While the menu is open, a focused button (behind the menu) is not fired by Enter; the menu owns the keyboard.
fn test_open_menu_blocks_focused_button_enter() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := MenuKbProbe{}
	mut tp := &t
	mut clicks := 0
	mut cp := &clicks
	body := fn [mut tp, mut cp] (mut c Context) {
		if c.button('behind', .secondary) {
			unsafe {
				*cp = *cp + 1
			}
		}
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel = 1
			}
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(press_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(release_at(10, 42), 1000), body)
	assert t.open
	// Focus on the button (focus assigned outside the frame); while the menu is open, Enter does not fire the button.
	c.focus = c.id('behind')
	c.focus_visible = true
	wgt_frame(mut c, timed(menu_key_at(.enter, 1300), 1300), body)
	assert clicks == 0
	assert t.open
}

// While the menu is open, Tab does not move focus behind the menu: the menu owns Tab.
fn test_open_menu_tab_does_not_leave_menu() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := MenuKbProbe{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		c.button('behind', .secondary)
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_item('one')
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(press_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(release_at(10, 42), 1000), body)
	assert t.open
	wgt_frame(mut c, timed(menu_key_at(.tab, 1200), 1200), body)
	assert c.focused_id() == 0
	assert t.open
}

struct KbFieldProbe {
mut:
	v    f32
	sel  int
	open bool
}

// A number field being edited (focus is assigned directly: a mouse press would drop both the focus and the edit) and an
// open menu.
// Down highlights the first item; later keys go to the menu or the field.
fn kb_field_body(mut tp &KbFieldProbe) fn (mut c Context) {
	return fn [mut tp] (mut c Context) {
		c.number_field('n', mut &tp.v, '', 2, 0.1, 0, 0)
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			if c.menu_item('one') {
				tp.sel = 1
			}
			c.menu_end()
		}
	}
}

fn kb_field_setup(mut c Context, body fn (mut c Context)) {
	wgt_frame(mut c, timed(mouse_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(press_at(10, 42), 1000), body)
	wgt_frame(mut c, timed(release_at(10, 42), 1000), body)
	c.focus = c.id('n')
	c.focus_visible = false
	c.begin_num(c.id('n'), 5, 2)
}

// Menu open over the edited field: Enter selects a menu item; the field is not committed and editing continues.
fn test_open_menu_enter_does_not_commit_field() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := KbFieldProbe{v: 5}
	mut tp := &t
	body := kb_field_body(mut tp)
	kb_field_setup(mut c, body)
	assert t.open
	wgt_frame(mut c, timed(menu_key_at(.down, 1200), 1200), body)
	wgt_frame(mut c, timed(menu_key_at(.enter, 1300), 1300), body)
	assert t.sel == 1
	wgt_frame(mut c, timed(mouse_at(300, 200), 1400), body)
	assert !t.open
	assert t.v == 5
	assert c.num_id == c.id('n')
}

// Menu open over the edited field: Esc closes the menu; the field text and the edit do not change.
fn test_open_menu_esc_keeps_field_editing() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := KbFieldProbe{v: 5}
	mut tp := &t
	body := kb_field_body(mut tp)
	kb_field_setup(mut c, body)
	assert t.open
	wgt_frame(mut c, timed(menu_key_at(.escape, 1200), 1200), body)
	assert !t.open
	assert t.v == 5
	assert c.num_id == c.id('n')
	assert c.num_buf.str() == '5.00'
}

// If the menu is drawn open in one frame and not drawn in the next, the frame after that takes the keyboard back.
// Frames are driven by hand (wgt_frame inserts intermediate frames and clears the state).
fn test_menu_gone_releases_keyboard_next_frame() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := MenuKbProbe{}
	mut tp := &t
	mut clicks := 0
	mut cp := &clicks
	with_menu := fn [mut tp, mut cp] (mut c Context) {
		if c.button('behind', .secondary) {
			unsafe {
				*cp = *cp + 1
			}
		}
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_end()
		}
	}
	without_menu := fn [mut cp] (mut c Context) {
		if c.button('behind', .secondary) {
			unsafe {
				*cp = *cp + 1
			}
		}
	}
	c.begin(timed(mouse_at(10, 42), 1000), 400, 300, 1.0)
	with_menu(mut c)
	c.end()
	c.begin(timed(press_at(10, 42), 1000), 400, 300, 1.0)
	with_menu(mut c)
	c.end()
	c.begin(timed(release_at(10, 42), 1000), 400, 300, 1.0)
	with_menu(mut c)
	c.end()
	assert t.open
	c.focus = c.id('behind')
	c.focus_visible = true
	// First frame where the menu is not drawn (F+1): the frame's keys still count as the menu's (one frame of delay);
	// the button does not fire.
	c.begin(Input{}, 400, 300, 1.0)
	without_menu(mut c)
	c.end()
	// F+2: no menu; Enter goes to the button.
	c.begin(menu_key_at(.enter, 1200), 400, 300, 1.0)
	without_menu(mut c)
	c.end()
	assert clicks == 1
}

// drag_clamp: the drag stays within [drag_min, drag_max] in every frame (including the shown value); also on the threshold and limit frames.
fn test_drag_clamp_holds_range_every_frame() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 0.5
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			step:       1
			drag_clamp: true
			drag_min:   0
			drag_max:   1
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	for k in 1 .. 6 {
		nf_once(mut c, nf_held(10 + f32(k) * 10, 10), body)
		assert t.value == 1, 'frame ${k}: ${t.value}'
		assert in_fmt(t.value, 2) == '1.00'
	}
	nf_once(mut c, release_at(60, 10), body)
	assert t.value == 1
}

// drag_clamp does not clamp a typed value: out-of-range text is returned as is (the caller reports it).
fn test_typed_value_unclamped_with_drag_clamp() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		if c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			step:       1
			drag_clamp: true
			drag_min:   0
			drag_max:   1
		}).committed {
			tp.enter++
		}
	}
	wgt_frame(mut c, mouse_at(10, 10), body)
	wgt_frame(mut c, press_at(10, 10), body)
	wgt_frame(mut c, release_at(10, 10), body)
	wgt_frame(mut c, in_text('5'), body)
	wgt_frame(mut c, in_key(.enter), body)
	assert t.enter == 1
	assert t.value == 5
}

// A rejected typed value (reject): the field stays in edit mode, the text is kept, the value does not change, and no
// change is reported.
fn test_number_field_reject_keeps_editing() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 0
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			min:    0
			max:    1
			reject: true
			error:  tp.err
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	id := c.num_id
	assert id != 0
	nf_once(mut c, in_text('2'), body)
	nf_once(mut c, in_key(.enter), body)
	assert t.last.rejected
	assert !t.last.committed
	assert !t.last.changed
	assert t.value == 0
	assert c.num_id == id, 'editing must continue on a rejected value'
	assert c.num_buf.str() == '2'
	// When the error text is given by the caller, the border is danger and the text stays in edit mode.
	tp.err = 'Sprite.r must be in [0, 1]'
	nf_once(mut c, Input{}, body)
	assert c.num_id == id
	assert nf_rects_with_border(c.list, u32(danger)) > 0
	assert nf_glyphs_with(c.list, u32(text_primary)) > 0
	// Esc ends the edit, the value is kept, and the result reports escaped.
	nf_once(mut c, in_key(.escape), body)
	assert c.num_id == 0
	assert t.last.escaped
	assert t.value == 0
}

// Focus loss with an out-of-range value: the value is reverted, the edit ends, and there is no commit.
fn test_number_field_reject_blur_reverts() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{
		value: 0.5
	}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.last = c.number_field_ex('n', mut &tp.value, NumberFieldOpts{
			min:    0
			max:    1
			reject: true
		})
	}
	nf_once(mut c, Input{}, body)
	nf_once(mut c, mouse_at(10, 10), body)
	nf_once(mut c, press_at(10, 10), body)
	nf_once(mut c, release_at(10, 10), body)
	nf_once(mut c, in_text('7'), body)
	nf_once(mut c, mouse_at(300, 200), body)
	nf_once(mut c, press_at(300, 200), body)
	nf_once(mut c, release_at(300, 200), body)
	assert c.num_id == 0
	assert !t.last.committed
	assert !t.last.changed
	assert t.value == 0.5
}

// Once the dropdown has settled, the item text is text_primary at full opacity (the opening fade is done).
fn test_menu_item_text_primary() {
	mut atl := wgt_atlas()
	mut c := Context.new(&atl, 1024, 4096) or { panic(err) }
	mut t := InTally{}
	mut tp := &t
	body := fn [mut tp] (mut c Context) {
		tp.open = c.menu_button('m', 'Menu')
		if tp.open {
			c.menu_item('Body')
			c.menu_end()
		}
	}
	wgt_frame(mut c, timed(mouse_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(press_at(5, 5), 1000), body)
	wgt_frame(mut c, timed(release_at(5, 5), 1000), body)
	assert t.open
	wgt_frame(mut c, timed(mouse_at(300, 200), 1200), body)
	assert c.menu_alpha == 1
	assert nf_glyphs_with(c.list, u32(text_primary)) > 0
	assert nf_glyphs_with(c.list, u32(text_muted)) == 0
}
