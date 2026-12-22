module ui

import math

// While dragging, one step per 4 logical px (Shift ×10).
const drag_px_div = f32(4)

// UTF-8 text buffer; fixed capacity, no allocation. The length is in bytes.
pub struct TextBuf {
pub mut:
	data [256]u8
	len  int
}

// Allocation-free view: it looks into the buffer and does not copy (the caller must not change the buffer in the frame).
pub fn (b &TextBuf) str() string {
	return unsafe { tos(&b.data[0], b.len) }
}

// A last code point that does not fit is skipped; the buffer is never cut in the middle of a code point.
pub fn (mut b TextBuf) set(s string) {
	mut n := if s.len < b.data.len { s.len } else { b.data.len }
	for n > 0 && n < s.len && (s[n] & 0xC0) == 0x80 {
		n--
	}
	for i in 0 .. n {
		b.data[i] = s[i]
	}
	b.len = n
}

fn (b &TextBuf) prev(cur int) int {
	mut p := cur - 1
	for p > 0 && (b.data[p] & 0xC0) == 0x80 {
		p--
	}
	return p
}

fn (b &TextBuf) next(cur int) int {
	mut n := cur + 1
	for n < b.len && (b.data[n] & 0xC0) == 0x80 {
		n++
	}
	return n
}

// Deletes the range [from, to).
fn (mut b TextBuf) cut(from int, to int) {
	for i in to .. b.len {
		b.data[from + i - to] = b.data[i]
	}
	b.len -= to - from
}

// Inserts a code point at the cursor position; if it does not fit, returns (false, cur) and the buffer does not change.
fn (mut b TextBuf) insert(cur int, cp u32) (bool, int) {
	mut tmp := [4]u8{}
	n := utf8_put(cp, mut tmp)
	if b.len + n > b.data.len {
		return false, cur
	}
	for i := b.len - 1; i >= cur; i-- {
		b.data[i + n] = b.data[i]
	}
	for i in 0 .. n {
		b.data[cur + i] = tmp[i]
	}
	b.len += n
	return true, cur + n
}

fn utf8_put(cp u32, mut out [4]u8) int {
	if cp < 0x80 {
		out[0] = u8(cp)
		return 1
	}
	if cp < 0x800 {
		out[0] = u8(0xC0 | (cp >> 6))
		out[1] = u8(0x80 | (cp & 0x3F))
		return 2
	}
	if cp < 0x10000 {
		out[0] = u8(0xE0 | (cp >> 12))
		out[1] = u8(0x80 | ((cp >> 6) & 0x3F))
		out[2] = u8(0x80 | (cp & 0x3F))
		return 3
	}
	out[0] = u8(0xF0 | (cp >> 18))
	out[1] = u8(0x80 | ((cp >> 12) & 0x3F))
	out[2] = u8(0x80 | ((cp >> 6) & 0x3F))
	out[3] = u8(0x80 | (cp & 0x3F))
	return 4
}

// Byte format of a decimal number: nan, inf, -inf; zero has no sign. No allocation.
// shortcut: an integer part that does not fit in 32 bytes (above 1e31) is cut from the front; add exponent format if it is needed
pub fn format_f32(v f32, decimals int, mut out [32]u8) int {
	x := f64(v)
	if x != x {
		return put_lit(mut out, 'nan')
	}
	if x > 3.4028235e38 {
		return put_lit(mut out, 'inf')
	}
	if x < -3.4028235e38 {
		return put_lit(mut out, '-inf')
	}
	d := if decimals < 0 { 0 } else if decimals > 9 { 9 } else { decimals }
	scale := f64(u64(1)) * math.pow(10, f64(d))
	a := math.abs(x)
	mut ip := math.floor(a)
	mut fr := u64(math.round((a - ip) * scale))
	if f64(fr) >= scale {
		ip += 1
		fr = 0
	}
	neg := x < 0 && (ip > 0 || fr > 0)
	mut digits := [32]u8{}
	mut k := 0
	mut q := ip
	for {
		dg := q - math.floor(q / 10) * 10
		digits[k] = u8(48 + int(dg))
		k++
		q = math.floor(q / 10)
		if q < 1 || k == digits.len {
			break
		}
	}
	mut n := 0
	if neg {
		out[n] = `-`
		n++
	}
	for j := k - 1; j >= 0 && n < out.len; j-- {
		out[n] = digits[j]
		n++
	}
	if d > 0 && n + 1 + d <= out.len {
		out[n] = `.`
		n++
		mut f := fr
		mut j := d - 1
		for j >= 0 {
			out[n + j] = u8(48 + int(f % 10))
			f /= 10
			j--
		}
		n += d
	}
	return n
}

fn put_lit(mut out [32]u8, s string) int {
	for i in 0 .. s.len {
		out[i] = s[i]
	}
	return s.len
}

// Parsing: [+-] digits [. digits] [eE [+-] digits]; anything else gives none. No allocation.
pub fn parse_f32(s string) ?f32 {
	mut i := 0
	mut neg := false
	if i < s.len && (s[i] == `-` || s[i] == `+`) {
		neg = s[i] == `-`
		i++
	}
	mut mant := f64(0)
	mut digits := 0
	mut frac := 0
	for i < s.len && s[i] >= `0` && s[i] <= `9` {
		mant = mant * 10 + f64(s[i] - `0`)
		digits++
		i++
	}
	if i < s.len && (s[i] == `.` || s[i] == `,`) { // Turkish numpad decimal comma
		i++
		for i < s.len && s[i] >= `0` && s[i] <= `9` {
			mant = mant * 10 + f64(s[i] - `0`)
			digits++
			frac++
			i++
		}
	}
	if digits == 0 {
		return none
	}
	mut exp := 0
	if i < s.len && (s[i] == `e` || s[i] == `E`) {
		i++
		mut eneg := false
		if i < s.len && (s[i] == `-` || s[i] == `+`) {
			eneg = s[i] == `-`
			i++
		}
		mut ed := 0
		for i < s.len && s[i] >= `0` && s[i] <= `9` {
			exp = exp * 10 + int(s[i] - `0`)
			ed++
			i++
		}
		if ed == 0 {
			return none
		}
		if eneg {
			exp = -exp
		}
	}
	if i != s.len {
		return none
	}
	e := exp - frac
	v := if e >= 0 { mant * math.pow(10, f64(e)) } else { mant / math.pow(10, f64(-e)) }
	r := f32(if neg { -v } else { v })
	return r
}

// The result of an edit key or character.
struct EditOut {
mut:
	changed bool
	enter   bool
	esc     bool
}

// Applies characters and keys to the buffer; the cursor's byte position stays on a code point boundary.
// menu: an open menu owns the keyboard; the field does not see Enter/Esc or the typed characters (kb_menu).
fn edit_keys(mut buf TextBuf, cur0 int, inp Input, menu bool) (EditOut, int) {
	mut out := EditOut{}
	mut cur := cur0
	if cur > buf.len {
		cur = buf.len
	}
	for i in 0 .. inp.char_count {
		cp := inp.chars[i]
		if menu || cp < 32 || cp == 127 {
			continue
		}
		ok, nc := buf.insert(cur, cp)
		if ok {
			out.changed = true
			cur = nc
		}
	}
	for i in 0 .. inp.key_count {
		// Auto-repeat only takes effect on editing keys (arrows, Backspace, Delete, Home, End).
		if inp.key_repeat[i] && (inp.keys[i] == .enter || inp.keys[i] == .escape) {
			continue
		}
		if menu && (inp.keys[i] == .enter || inp.keys[i] == .escape) {
			continue
		}
		match inp.keys[i] {
			.enter {
				out.enter = true
			}
			.escape {
				out.esc = true
			}
			.backspace {
				if cur > 0 {
					p := buf.prev(cur)
					buf.cut(p, cur)
					cur = p
					out.changed = true
				}
			}
			.delete {
				if cur < buf.len {
					n := buf.next(cur)
					buf.cut(cur, n)
					out.changed = true
				}
			}
			.left {
				if cur > 0 {
					cur = buf.prev(cur)
				}
			}
			.right {
				if cur < buf.len {
					cur = buf.next(cur)
				}
			}
			.home {
				cur = 0
			}
			.end {
				cur = buf.len
			}
			else {}
		}
	}
	return out, cur
}

// Whether there is an input that changes the text (a typeable character, Backspace, Delete).
fn edit_hits(inp Input, menu bool) bool {
	for i in 0 .. inp.char_count {
		if !menu && inp.chars[i] >= 32 && inp.chars[i] != 127 {
			return true
		}
	}
	for i in 0 .. inp.key_count {
		if inp.keys[i] == .backspace || inp.keys[i] == .delete {
			return true
		}
	}
	return false
}

// The focused field: the cursor splits the text; the cursor is 1 px text_primary. Unfocused, it is one piece.
fn (mut c Context) field_text(buf &TextBuf, cur int, role TextRole, color Color, caret bool) {
	if !caret {
		c.text(buf.str(), role, color)
		return
	}
	c.text(unsafe { tos(&buf.data[0], cur) }, role, color)
	lh := c.atl.line_height(role)
	c.leaf(.plain, Box{
		width:  fixed(1)
		height: fixed(lh)
		bg:     text_primary
	})
	after := if cur < buf.len { unsafe { tos(&buf.data[cur], buf.len - cur) } } else { '' }
	c.text(after, role, color)
}

// Inner width of the text field: edge spacing and the 1 px cursor are removed.
fn text_inner(width f32) f32 {
	return width - 2 * space_2 - 1
}

fn (mut c Context) begin_num(id u32, v f32, decimals int) {
	mut tmp := [32]u8{}
	n := format_f32(v, decimals, mut tmp)
	c.num_buf.set(unsafe { tos(&tmp[0], n) })
	c.num_cur = c.num_buf.len
	c.num_fresh = true
	c.num_id = id
}

// When editing ends, the number field also leaves focus (Enter, Esc, or focus loss).
fn (mut c Context) end_num(id u32) {
	c.num_id = 0
	if c.focus == id {
		c.focus = 0
	}
}

// Range check: min == max == 0 means unlimited (same rule as num_clamp).
fn num_in_range(v f32, min f32, max f32) bool {
	if min == 0 && max == 0 {
		return true
	}
	return v >= min && v <= max
}

// min == max == 0 means unlimited.
fn num_clamp(v f32, min f32, max f32) f32 {
	if min == 0 && max == 0 {
		return v
	}
	if v < min {
		return min
	}
	if v > max {
		return max
	}
	return v
}

// Text field: typed into while focused; Enter confirms (true), Esc returns to the text at focus time.
// Horizontal scroll: the cursor stays within the inner width (persistent offset, applied by the box through scroll_x).
pub fn (mut c Context) text_field(label string, mut buf TextBuf, width f32) bool {
	id := c.id(label)
	it := c.interact_kb(id, true, false, true)
	if it.focused {
		if c.txt_id != id {
			c.txt_id = id
			c.txt_snap = buf
			c.txt_cur = buf.len
		}
	} else if c.txt_id == id {
		c.txt_id = 0
	}
	mut enter := false
	if it.focused {
		r, nc := edit_keys(mut buf, c.txt_cur, c.inp, c.kb_menu)
		c.txt_cur = nc
		enter = r.enter
		if r.esc {
			buf = c.txt_snap
			c.txt_cur = buf.len
			c.txt_id = 0
			if c.focus == id {
				c.focus = 0
			}
		}
	}
	// Scroll offset, before the layout pass: if the cursor overflows on the left or right, it is snapped to the edge.
	h := c.touch(id)
	if h >= 0 {
		mut sc := f32(0)
		if c.txt_id == id {
			cx := c.atl.measure(unsafe { tos(&buf.data[0], c.txt_cur) }, .body)
			inner := text_inner(width)
			sc = c.states[h].scroll
			if cx - sc < 0 {
				sc = cx
			}
			if cx - sc > inner {
				sc = cx - inner
			}
		}
		c.states[h].scroll = sc
	}
	c.open(label, Box{
		dir:         .row
		width:       fixed(width)
		height:      fixed(control_h)
		padding:     pad_xy(space_2, 0)
		align_cross: .center
		bg:          surface_2
		border:      if it.focused { accent } else { border_strong }
		border_w:    1
		radius:      radius_control
		clip:        true
		scroll_x:    true
	})
	c.field_text(&buf, c.txt_cur, .body, text_primary, c.txt_id == id)
	c.close()
	return enter
}

// Number field events: what happened this frame (drag events in their frame, changes in every frame).
pub struct NumberFieldResult {
pub mut:
	changed        bool // value changed in this frame (each drag frame, or a committed typed value)
	drag_started   bool // frame where the threshold was crossed
	drag_ended     bool // drag ended normally (mouse released)
	drag_cancelled bool // Esc during a drag: the value returned to the drag start
	committed      bool // typed edit applied with Enter or on focus loss
	rejected       bool // typed value out of range on Enter (reject): stayed in edit, value unchanged
	escaped        bool // edit dropped with Esc, or focus lost with an out-of-range value: the pending error must be cleared
}

// Number field options. min == max == 0 means unlimited; if error is set, the field is drawn with a danger border and an error row below it.
pub struct NumberFieldOpts {
pub:
	unit     string
	decimals int = 2
	step     f32 = f32(0.1)
	min      f32
	max      f32
	readonly bool   // not focusable, not draggable, not editable; the text is text_muted
	error    string // text owned by the caller; no allocation per frame
	invalid  bool   // only the red edge: fields that share a row show their error text below the row
	prefix   string // short field name inside the box, before the value (fields that share a row)
	// drag_clamp: only the drag output and the Esc start are clamped to [drag_min, drag_max] (including the shown value).
	// A typed value is not clamped: the caller can report that it is outside the range.
	drag_clamp bool
	drag_min   f32
	drag_max   f32
	// reject: if the typed value is outside [min, max], Enter does not apply it; the field stays in edit mode (rejected). min and max must be given.
	reject bool
}

// Number field: horizontal drag changes the value; click and release enter edit mode.
// The value is always shown with `decimals` digits ("-4.00").
// The label is drawn outside the field (property_row_begin).
// Enter parses and applies it; if parsing fails the old value stays. Returns true if the value changed.
// If focus moves to another field, the pending edit is applied in the same frame (commit on blur).
pub fn (mut c Context) number_field(label string, mut value &f32, unit string, decimals int, step f32, min f32, max f32) bool {
	return c.number_field_ex(label, mut value, NumberFieldOpts{
		unit:     unit
		decimals: decimals
		step:     step
		min:      min
		max:      max
	}).changed
}

// The event-reporting form of number_field; the drag start and the Esc cancel are kept in the field state.
pub fn (mut c Context) number_field_ex(label string, mut value &f32, o NumberFieldOpts) NumberFieldResult {
	id := c.id(label)
	h := c.touch(id)
	mut r := NumberFieldResult{}
	mut it := Interaction{}
	if o.readonly {
		if c.active == id {
			c.active = 0
		}
		if c.num_id == id {
			c.num_id = 0
		}
		if c.focus == id {
			c.focus = 0
			c.focus_visible = false
		}
	} else {
		it = c.interact_kb(id, true, c.num_id != id, true)
	}
	editing := c.num_id == id
	if c.inp.pressed[0] && it.hovered {
		c.num_moved = false
	}
	cur := unsafe { *value }
	mut v := cur
	if it.dragging && !editing {
		v = c.num_drag(h, cur, it.drag_dx, o, mut r)
	}
	// Drag ended (released, or never started): the start and cancel flags are cleared.
	if h >= 0 && !it.dragging {
		if c.states[h].flag(off_num_drag) {
			c.states[h].set_flag(off_num_drag, false)
			r.drag_ended = true
		}
		c.states[h].set_flag(off_num_cancel, false)
	}
	if it.clicked && !c.num_moved && !editing {
		c.begin_num(id, cur, o.decimals)
	}
	if editing {
		if c.num_fresh && edit_hits(c.inp, c.kb_menu) {
			c.num_buf.len = 0
			c.num_cur = 0
			c.num_fresh = false
		}
		e, nc := edit_keys(mut c.num_buf, c.num_cur, c.inp, c.kb_menu)
		c.num_cur = nc
		// Enter, Esc or focus loss ends the edit; Esc does not change the value.
		if e.enter || !it.focused {
			mut keep := false
			if nv := parse_f32(c.num_buf.str()) {
				if o.reject && !num_in_range(nv, o.min, o.max) {
					// A value rejected by Enter stays in edit (the text is kept); on focus loss it is dropped, like Esc.
					keep = it.focused
					r.rejected = keep
					r.escaped = !keep
				} else {
					v = num_clamp(nv, o.min, o.max)
					r.committed = true
				}
			}
			if !keep {
				c.end_num(id)
			}
		} else if e.esc {
			r.escaped = true
			c.end_num(id)
		}
	}
	if it.clicked {
		c.num_moved = false
	}
	r.changed = v != cur
	if r.changed {
		unsafe {
			*value = v
		}
	}
	k := c.num_n % c.num_bufs.len
	c.num_n++
	n := format_f32(v, o.decimals, mut c.num_bufs[k])
	ro := o.readonly
	err := o.error.len > 0
	// Fills the rest of the panel in a property row; a fixed width when it is alone.
	w := if c.in_prop { grow() } else { fixed(num_field_w) }
	if err {
		// The error row goes below the field; the container's id is derived from the field id (so the label does not collide).
		c.push_id(int(id))
		c.open('num_err', Box{
			dir:    .column
			width:  grow()
			height: fit()
		})
		c.pop_id()
	}
	edge := if err || o.invalid {
		danger
	} else if it.focused && !ro {
		accent
	} else {
		border_strong
	}
	c.open(label, Box{
		dir:         .row
		width:       w
		height:      fixed(control_h)
		padding:     pad_xy(space_2, 0)
		gap:         if o.prefix.len > 0 { space_1 } else { space_2 }
		align_cross: .center
		bg:          surface_2
		border:      edge
		border_w:    1
		radius:      radius_control
		clip:        true
	})
	fg := if ro { text_muted } else { text_primary }
	shown := if c.num_id == id { c.num_buf.str() } else { unsafe { tos(&c.num_bufs[k][0], n) } }
	mut unit_fits := true
	if o.prefix.len > 0 {
		c.text(o.prefix, .label, text_muted)
		// In a half-width box the number wins over its unit.
		used := c.atl.measure(o.prefix, .label) + c.atl.measure(shown, .mono) + c.atl.measure(o.unit, .body) + 3 * space_1
		unit_fits = used <= c.prev_inner_w(id, space_2)
	}
	if c.num_id == id {
		c.field_text(&c.num_buf, c.num_cur, .mono, fg, true)
	} else {
		c.text(shown, .mono, fg)
	}
	c.spacer()
	if o.unit.len > 0 && unit_fits {
		c.text(o.unit, .body, if ro { text_muted } else { text_secondary })
	}
	c.close()
	if err {
		c.text(o.error, .caption, danger)
		c.close()
	}
	return r
}

// Drag step: on the threshold frame the start value is written to the field state; Esc returns to the start and sets the cancel flag.
// If the button is still held after Esc, the value does not change (no drag until it is released).
fn (mut c Context) num_drag(h int, cur f32, dx f32, o NumberFieldOpts, mut r NumberFieldResult) f32 {
	c.num_moved = true
	if h >= 0 && c.states[h].flag(off_num_cancel) {
		return cur
	}
	if h >= 0 && !c.states[h].flag(off_num_drag) {
		c.states[h].set_flag(off_num_drag, true)
		c.states[h].set_f32(off_num_v0, drag_bound(cur, o))
		r.drag_started = true
	}
	if h >= 0 && c.key_pressed(.escape) {
		c.states[h].set_flag(off_num_drag, false)
		c.states[h].set_flag(off_num_cancel, true)
		r.drag_cancelled = true
		return c.states[h].f32_at(off_num_v0)
	}
	mult := if c.inp.shift { f32(10) } else { f32(1) }
	return drag_bound(num_clamp(cur + dx * o.step / drag_px_div * mult, o.min, o.max), o)
}

// Drag clamp (drag_clamp): applied only to the drag value; independent of the typed min/max limit.
fn drag_bound(v f32, o NumberFieldOpts) f32 {
	if !o.drag_clamp {
		return v
	}
	if v < o.drag_min {
		return o.drag_min
	}
	if v > o.drag_max {
		return o.drag_max
	}
	return v
}

// Multiplies the color's opacity by a (0..1); used for the menu opening.
fn fade(col Color, a f32) Color {
	al := f32(u32(col) & 0xFF) * a
	return col.with_alpha(u8(math.round(f64(al))))
}

// Dropdown menu button: the open state is persistent; when open it returns true, and the caller calls menu_item and menu_end.
// An outside press or Esc closes it; the opening opacity and slide happen within motion_ms.
pub fn (mut c Context) menu_button(label string, text string) bool {
	return c.menu_button_ex(label, text, fit(), none)
}

// The trigger width and the leading icon can be given; the menu width is max(trigger, menu_min_w).
pub fn (mut c Context) menu_button_ex(label string, text string, width Size, lead ?Icon) bool {
	id := c.id(label)
	it := c.interact(id, true)
	c.push_id(1)
	mid := c.id(label)
	c.pop_id()
	h := c.touch(id)
	mut open := h >= 0 && c.states[h].flag(off_open)
	menu_r := c.prev_rect(mid) or { Rect{} }
	if it.clicked {
		open = !open
		if h >= 0 {
			// A menu opened by the keyboard highlights the first item; one opened by the mouse highlights none.
			c.states[h].data[off_menu_hl] = if open && c.focus_visible { u8(0) } else { menu_none }
		}
	} else if open && (c.raw_key(.escape) || (c.inp.pressed[0] && !it.hovered && !menu_r.contains(c.inp.mouse_x, c.inp.mouse_y))) {
		open = false
	}
	if h >= 0 {
		c.states[h].set_flag(off_open, open)
		if open {
			c.menu_nav(h)
			c.kb_menu_next = true
		}
	}
	c.menu_cur = id
	c.menu_idx = 0
	t := c.hover_t(mid, open)
	c.menu_alpha = t
	bt := c.hover_t(id, it.hovered)
	bg, fg, edge, edge_w := button_style(.secondary, true, bt)
	c.open(label, Box{
		dir:         .row
		width:       width
		height:      fixed(control_h)
		padding:     pad_xy(space_3, 0)
		gap:         space_2
		align_cross: .center
		bg:          bg
		border:      edge
		border_w:    edge_w
		radius:      radius_control
	})
	if i := lead {
		c.icon(i, text_secondary)
	}
	c.text(text, .body_strong, fg)
	c.close()
	if open {
		b := c.prev_rect(id) or { Rect{} }
		menu_w := if b.w > menu_min_w { b.w } else { menu_min_w }
		c.push_id(1)
		c.overlay(label, b.x, b.y + b.h + space_1 - menu_slide * (1 - t), Box{
			dir:      .column
			width:    fixed(menu_w)
			height:   fit()
			padding:  pad_all(space_1)
			bg:       fade(surface_2, t)
			border:   fade(border_strong, t)
			border_w: 1
			radius:   radius_menu
		})
		c.pop_id()
	}
	return open
}

// Slide from above (px); it drops to 0 when the menu opens.
const menu_slide = space_1

// In an open menu the arrow keys move the highlight (wrapping). The item count is the previous frame's count; it is absent in the first frame.
fn (mut c Context) menu_nav(h int) {
	n := int(c.states[h].data[off_menu_n])
	if n == 0 {
		return
	}
	cur := int(c.states[h].data[off_menu_hl])
	if c.raw_key(.down) {
		next := if cur >= n - 1 { 0 } else { cur + 1 }
		c.states[h].data[off_menu_hl] = u8(next)
	} else if c.raw_key(.up) {
		next := if cur <= 0 || cur >= n { n - 1 } else { cur - 1 }
		c.states[h].data[off_menu_hl] = u8(next)
	}
}

// Menu item: a mouse click, or Enter on the highlighted item, returns true and closes the menu.
pub fn (mut c Context) menu_item(text string) bool {
	c.push_id(2)
	iid := c.id(text)
	it := c.interact(iid, true)
	idx := c.menu_idx
	c.menu_idx++
	th := c.touch(c.menu_cur)
	mut kb := false
	if th >= 0 {
		kb = int(c.states[th].data[off_menu_hl]) == idx
		c.states[th].data[off_menu_n] = u8(c.menu_idx)
	}
	t := c.hover_t(iid, it.hovered)
	c.open(text, Box{
		dir:         .row
		width:       grow()
		height:      fixed(row_h)
		padding:     pad_xy(space_2, 0)
		align_cross: .center
		bg:          fade(if kb { surface_hover } else { mix(surface_hover.with_alpha(0), surface_hover, t) }, c.menu_alpha)
		radius:      radius_control
	})
	c.pop_id()
	c.text(text, .body, fade(text_primary, c.menu_alpha))
	c.close()
	chosen := it.clicked || (kb && c.kb_menu && c.raw_key(.enter))
	if chosen {
		if th >= 0 {
			c.states[th].set_flag(off_open, false)
		}
		// Menu closed in this frame: the next frame does not take the keyboard back.
		c.kb_menu_next = false
	}
	return chosen
}

pub fn (mut c Context) menu_end() {
	c.close()
}

// Tooltip: when the pointer stays on the last opened box for tooltip_delay_ms, it is shown 8 px below the box, left edge aligned.
pub fn (mut c Context) tooltip(text string) {
	if c.last_id == 0 {
		return
	}
	h := c.touch(c.last_id)
	if h < 0 {
		return
	}
	now := c.inp.time_ms
	mut s := &c.states[h]
	if c.hit_prev != c.last_id {
		s.tip_on = false
		return
	}
	if !s.tip_on {
		s.tip_on = true
		s.tip_since = now
	}
	if now - s.tip_since < tooltip_delay_ms {
		return
	}
	c.tip_shown = true
	r := c.prev_rect(c.last_id) or { Rect{} }
	c.overlay('tooltip', r.x, r.y + r.h + space_2, Box{
		dir:      .column
		width:    fit()
		height:   fit()
		padding:  pad_xy(space_2, space_1)
		bg:       surface_2
		border:   border_strong
		border_w: 1
		radius:   radius_control
	})
	c.text(text, .caption, text_primary)
	c.close()
}
