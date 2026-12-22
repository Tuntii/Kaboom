module ui

import math

// Virtual list: only the visible rows (plus vl_buffer extra rows above and below) produce nodes; two fixed-height
// spacer nodes, before and after them, preserve the total content height (total * row_h).
// The caller must open each row at fixed(row_h) height and use a box without padding.
// The scroll offset is part of the box label's persistent state; it can be set from outside with scroll_to
// (call it outside the frame or before begin; begin clamps the offset to the content limit).

const vl_buffer = 2

pub struct VirtualList {
pub:
	first int // index of the first row to draw
	count int // number of rows to draw (first .. first+count)
}

// Opens the scroll box (the box is opened as scroll_y), computes the visible range and adds the space before it.
// The view height comes from b.height in a fixed-size box, otherwise from the previous frame's box.
pub fn (mut c Context) virtual_list_begin(label string, total int, row_h f32, b Box) VirtualList {
	assert row_h > 0, 'ui: virtual list row height must be positive'
	id := c.id(label)
	view := if b.height.kind == .fixed { b.height.value } else { (c.prev_rect(id) or { Rect{ h: c.vh } }).h }
	c.open(label, Box{
		dir:         .column
		width:       b.width
		height:      b.height
		align_cross: b.align_cross
		bg:          b.bg
		border:      b.border
		border_w:    b.border_w
		radius:      b.radius
		clip:        true
		scroll_y:    true
	})
	h := c.probe(id)
	mut off := f32(0)
	has_state := h >= 0 && c.states[h].id == id
	if has_state {
		off = c.states[h].scroll
	}
	content := f32(total) * row_h
	max_off := if content > view { content - view } else { f32(0) }
	if off > max_off {
		off = max_off
	}
	if off < 0 {
		off = 0
	}
	if has_state {
		c.states[h].scroll = off
	}
	mut first := 0
	mut stop := 0
	if total > 0 {
		first_vis := int(math.floor(f64(off / row_h)))
		last_vis := int(math.ceil(f64((off + view) / row_h)))
		first = clamp_int(first_vis - vl_buffer, 0, total)
		stop = clamp_int(last_vis + vl_buffer, 0, total)
	}
	count := if stop > first { stop - first } else { 0 }
	c.leaf(.plain, Box{
		width:  grow()
		height: fixed(f32(first) * row_h)
	})
	c.vl_bottom = f32(total - first - count) * row_h
	return VirtualList{
		first: first
		count: count
	}
}

// Adds the bottom spacer and closes the scroll box.
pub fn (mut c Context) virtual_list_end() {
	c.leaf(.plain, Box{
		width:  grow()
		height: fixed(c.vl_bottom)
	})
	c.close()
}

// Scroll offset (pixels). The label is resolved as in begin; 0 if there is no list.
pub fn (c &Context) scroll_offset(label string) f32 {
	id := c.id(label)
	h := c.probe(id)
	if h < 0 || c.states[h].id != id {
		return 0
	}
	return c.states[h].scroll
}

// Sets the scroll offset; begin clamps it to the content limit in the next frame.
pub fn (mut c Context) scroll_to(label string, offset f32) {
	id := c.id(label)
	h := c.touch(id)
	if h >= 0 {
		c.states[h].scroll = if offset < 0 { f32(0) } else { offset }
	}
}

fn clamp_int(v int, lo int, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// Makes a row visible: aligns it to the top if it is above, to the bottom if it is below; the offset does not change if it is already visible.
// Called inside the frame, before virtual_list_begin (the view height comes from the previous frame's box;
// in the first frame, when there is no box, it has no effect). The bottom limit is clamped to the content size in begin.
pub fn (mut c Context) reveal_row(label string, idx int, row_h f32) {
	id := c.id(label)
	h := c.touch(id)
	if h < 0 {
		return
	}
	view := (c.prev_rect(id) or { return }).h
	top := f32(idx) * row_h
	bottom := top + row_h
	mut off := c.states[h].scroll
	if top < off {
		off = top
	} else if bottom > off + view {
		off = bottom - view
	}
	if off < 0 {
		off = 0
	}
	c.states[h].scroll = off
}
