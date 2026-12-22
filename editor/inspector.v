module editor

import ecs
import math
import protocol
import ui

// Inspector (M4c Task 8): component sections and f32 field rows of the selected entity. The field value is read from the world each frame.
// A drag is a single undo group (same path as scene_view); committing a typed value is a single component.set. An
// out-of-range typed value is not sent: the protocol's hint text appears on the row below (Sprite.r must be in [0, 1]).

const ins_err_slots = 8
// shortcut: at most 96 widget records (per frame); more cannot be found in tests, upgrade: grow if needed.
const ins_hit_cap = 96

// Widget types (InsHit.kind): per-frame records for tests and diagnostics.
const hit_field = u8(0)
const hit_section = u8(1)
const hit_add = u8(2)
const hit_bool = u8(3) // bool field: checkbox (val 1 or 0)
const hit_text = u8(4) // read-only text field (entity, symbol): txt slot

const ins_txt_slots = ins_hit_cap
// A narrower panel gives every field its own row: a shared row would cut the numbers.
const ins_group_min_w = f32(288)
const i32_lo = f64(-2147483648)
const i32_hi = f64(2147483647)

struct InsHit {
	kind  u8
	comp  u16
	field u16
	id    u32
	val   f32 // value shown in the field row (the one given to the number field, before drawing)
	slot  int = -1 // hit_text: Inspector.txt slot
}

// Range error, keyed by entity + component + field; the text is a fixed buffer (no allocation).
struct InsErr {
mut:
	used  bool
	id    ecs.EntityID
	comp  u16
	field u16
	text  [status_cap]u8
	len   int
}

struct Inspector {
mut:
	title      [status_cap]u8
	title_len  int
	hits       [ins_hit_cap]InsHit
	nhits      int
	errs       [ins_err_slots]InsErr
	err_next   int
	grouping   bool // drag group open (undo group, history_begin_group)
	group_id   ecs.EntityID
	group_comp u16
	empty      bool // in the last frame, "No selection" was shown (inspector_empty)
	txt        [ins_txt_slots][status_cap]u8 // read-only field texts, valid for the whole frame
	txt_len    [ins_txt_slots]int
	ntxt       int
}

// Read-only field row: the text is written to the slot (no allocation), and the record points at the slot. If slots run out, a record without a slot.
fn (mut i Inspector) hit_text_row(comp u16, field u16, id u32, null_text bool, v u64) string {
	// The text slot and the widget record have separate limits: the text is drawn even if records are full (slot count equals record count).
	if i.ntxt >= ins_txt_slots {
		return ''
	}
	s := i.ntxt
	i.ntxt++
	i.txt_len[s] = if null_text { put_str(mut i.txt[s], 0, 'none') } else { put_uint(mut i.txt[s], 0, v) }
	if i.nhits < ins_hit_cap {
		i.hits[i.nhits] = InsHit{
			kind:  hit_text
			comp:  comp
			field: field
			id:    id
			slot:  s
		}
		i.nhits++
	}
	return unsafe { tos(&i.txt[s][0], i.txt_len[s]) }
}

fn (mut i Inspector) hit(kind u8, comp u16, field u16, id u32, val f32) {
	if i.nhits >= ins_hit_cap {
		return
	}
	i.hits[i.nhits] = InsHit{
		kind:  kind
		comp:  comp
		field: field
		id:    id
		val:   val
	}
	i.nhits++
}

// Component layout migration: field-indexed error slots and the component of an open drag group become invalid (the caller closes the group).
fn (mut i Inspector) reset_layout() {
	for k in 0 .. ins_err_slots {
		i.errs[k].used = false
	}
	i.err_next = 0
	i.group_comp = 0
}

fn (i &Inspector) err_slot(id ecs.EntityID, comp u16, field u16) int {
	for k in 0 .. ins_err_slots {
		if i.errs[k].used && i.errs[k].id == id && i.errs[k].comp == comp && i.errs[k].field == field {
			return k
		}
	}
	return -1
}

fn (i &Inspector) err_text(id ecs.EntityID, comp u16, field u16) string {
	k := i.err_slot(id, comp, field)
	if k < 0 {
		return ''
	}
	return unsafe { tos(&i.errs[k].text[0], i.errs[k].len) }
}

fn (mut i Inspector) clear_err(id ecs.EntityID, comp u16, field u16) {
	k := i.err_slot(id, comp, field)
	if k >= 0 {
		i.errs[k].used = false
	}
}

// Range error: written to the field's existing slot, otherwise to the next slot, round-robin.
fn (mut i Inspector) set_range_err(id ecs.EntityID, comp u16, field u16, cname string, f ecs.FieldSchema) {
	mut k := i.err_slot(id, comp, field)
	if k < 0 {
		k = i.err_next
		i.err_next = (i.err_next + 1) % ins_err_slots
	}
	i.errs[k].used = true
	i.errs[k].id = id
	i.errs[k].comp = comp
	i.errs[k].field = field
	mut n := put_str(mut i.errs[k].text, 0, cname)
	n = put_str(mut i.errs[k].text, n, '.')
	n = put_str(mut i.errs[k].text, n, f.name)
	n = put_str(mut i.errs[k].text, n, ' must be in [')
	n = put_bound(mut i.errs[k].text, n, if f.typ == .i32_ && !f.ranged { i32_lo } else { f.min })
	n = put_str(mut i.errs[k].text, n, ', ')
	n = put_bound(mut i.errs[k].text, n, if f.typ == .i32_ && !f.ranged { i32_hi } else { f.max })
	n = put_str(mut i.errs[k].text, n, ']')
	i.errs[k].len = n
}

// Range bound text, same format as protocol.range_text: integers without decimals, otherwise a short decimal. No allocation.
// shortcut: decimal bounds are written with %.9g; they may not match the protocol's ${x} format for every value, upgrade: a shared formatter.
fn put_bound(mut out [status_cap]u8, at int, x f64) int {
	if x == math.floor(x) && math.abs(x) < 1e15 {
		mut n := at
		if x < 0 {
			n = put_str(mut out, n, '-')
		}
		return put_uint(mut out, n, u64(math.abs(x)))
	}
	mut buf := [32]u8{}
	mut blen := 0
	unsafe {
		blen = C.snprintf(&char(&buf[0]), 32, &char('%.9g'.str), x)
	}
	return put_str(mut out, at, unsafe { tos(&buf[0], blen) })
}

// Rectangle of an inspector widget drawn in the last frame; none if there is none (for tests and diagnostics).
pub fn (e &Editor) inspector_rect(c &ui.Context, kind u8, comp u16, field u16) ?ui.Rect {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == kind && h.comp == comp && h.field == field {
			return c.last_rect_id(h.id)
		}
	}
	return none
}

// Number box of a field row (last frame); the click target for scenario input.
pub fn (e &Editor) field_rect(c &ui.Context, comp u16, field u16) ?ui.Rect {
	return e.inspector_rect(c, hit_field, comp, field)
}

// Rectangle of the "Add component" button (last frame). The component id is scoped with the entity id, so it cannot be found by a plain label.
pub fn (e &Editor) add_component_rect(c &ui.Context) ?ui.Rect {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == hit_add {
			return c.last_rect_id(h.id)
		}
	}
	return none
}

// Inspector of the selected entity: title #index, component sections, and "Add component" at the bottom. Dimmed text if there is no selection.
pub fn (mut e Editor) inspector(mut c ui.Context, mut srv protocol.Server) {
	w := srv.world()
	reg := srv.registry()
	has, id := e.sv.selected()
	alive := has && w.is_alive(id)
	e.ins.nhits = 0
	e.ins.ntxt = 0
	// A drag group was open when the selection changed or a component was removed externally: the group closes (undo is not locked).
	if e.ins.grouping && (!alive || id != e.ins.group_id || !w.has(id, e.ins.group_comp)) {
		srv.history_end_group()
		e.ins.grouping = false
	}
	e.ins.empty = !alive
	// The header stays in place; the sections below it scroll.
	mut title := 'Inspector'
	if alive {
		mut n := put_str(mut e.ins.title, 0, '#')
		n = put_uint(mut e.ins.title, n, u64(id.index()))
		e.ins.title_len = n
		title = unsafe { tos(&e.ins.title[0], e.ins.title_len) }
	}
	c.open('ins_head', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.toolbar_h)
		padding:     ui.pad_xy(ui.space_3, 0)
		align_cross: .center
	})
	c.text(title, .body_strong, ui.text_primary)
	c.close()
	c.open('ins_body', ui.Box{
		dir:      .column
		width:    ui.grow()
		height:   ui.grow()
		padding:  ui.Pad{
			l: ui.space_3
			r: ui.space_3
			b: ui.space_3
		}
		gap:      ui.space_2
		scroll_y: true
	})
	defer {
		c.close()
	}
	if !alive {
		c.text('No selection', .caption, ui.text_muted)
		return
	}
	c.push_id(int(id.index()))
	for comp in u16(0) .. reg.count() {
		if !w.has(id, comp) {
			continue
		}
		cs := reg.component(comp) or { continue }
		c.push_id(int(comp))
		e.ins.hit(hit_section, comp, 0, c.id(cs.name), 0)
		res := c.section_ex(cs.name, cs.name, ui.SectionOpts{
			trailing_icon: ui.Icon.trash
			trailing_tip:  'Remove component'
		})
		if res.trailing_clicked {
			e.comp_request(mut srv, 'component.remove', id, cs.name)
		} else if res.open {
			mut fi := 0
			for fi < cs.fields.len {
				f := cs.fields[fi]
				if comp == ecs.transform_id && f.readonly {
					// prev_x and prev_y belong to the interpolation; there is nothing to edit.
					fi++
					continue
				}
				n := if e.right_w >= ins_group_min_w { group_len(cs.fields, fi) } else { 1 }
				if n > 1 {
					e.group_row(mut c, mut srv, w, id, comp, cs.name, cs.fields, fi, n)
				} else {
					match f.typ {
						.f32_, .i32_ { e.field_row(mut c, mut srv, w, id, comp, cs.name, u16(fi), f) }
						.bool_ { e.bool_row(mut c, mut srv, w, id, comp, cs.name, u16(fi), f) }
						.entity, .symbol { e.text_row(mut c, w, id, comp, u16(fi), f) }
					}
				}
				fi += n
			}
		}
		c.pop_id()
	}
	c.open('add_row', ui.Box{
		width:   ui.grow()
		height:  ui.fit()
		padding: ui.pad_xy(0, ui.space_2)
	})
	e.ins.hit(hit_add, 0, 0, c.id('add_component'), 0)
	if c.menu_button_ex('add_component', 'Add component', ui.grow(), ui.Icon.plus) {
		for comp in u16(0) .. reg.count() {
			if w.has(id, comp) {
				continue
			}
			cs := reg.component(comp) or { continue }
			if c.menu_item(cs.name) {
				e.comp_request(mut srv, 'component.add', id, cs.name)
			}
		}
		c.menu_end()
	}
	c.close()
	c.pop_id()
}

// Number of fields, starting at `at`, that share a row: 3 for r g b, 2 for an x/y pair with the same prefix and unit, else 1.
fn group_len(fields []ecs.FieldSchema, at int) int {
	a := fields[at]
	if a.typ != .f32_ || at + 1 >= fields.len {
		return 1
	}
	b := fields[at + 1]
	if b.typ != .f32_ {
		return 1
	}
	if a.name == 'r' && b.name == 'g' {
		return if at + 2 < fields.len && fields[at + 2].name == 'b' && fields[at + 2].typ == .f32_ { 3 } else { 1 }
	}
	if a.name.len != b.name.len || !a.name.ends_with('x') || !b.name.ends_with('y') || a.unit != b.unit || a.readonly != b.readonly {
		return 1
	}
	for i in 0 .. a.name.len - 1 {
		if a.name[i] != b.name[i] {
			return 1
		}
	}
	return 2
}

// Label of an x/y pair: a word for the core components, the shared prefix for script components (`dir_x dir_y` gives `dir`).
fn pair_label(comp u16, name string) string {
	match comp {
		ecs.transform_id { return 'Position' }
		ecs.body_id { return 'Velocity' }
		ecs.dynamics_id { return 'Accel.' }
		ecs.wall_id { return 'Half size' }
		else {}
	}
	mut n := name.len - 1
	if n > 0 && name[n - 1] == `_` {
		n--
	}
	return if n > 0 { unsafe { tos(name.str, n) } } else { 'x, y' }
}

// Fields that share a row (see group_len). Ids are the same as in separate rows, so an edit survives a panel resize.
fn (mut e Editor) group_row(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fields []ecs.FieldSchema, at int, n int) {
	is_color := n == 3
	c.property_row_begin(if is_color { 'Color' } else { pair_label(comp, fields[at].name) })
	c.open('group', ui.Box{
		dir:    .column
		width:  ui.grow()
		height: ui.fit()
	})
	c.open('group_fields', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fit()
		gap:         ui.space_1
		align_cross: .center
	})
	if is_color {
		r := read_f32(w, id, comp, u16(at)) or { f32(0) }
		g := read_f32(w, id, comp, u16(at + 1)) or { f32(0) }
		b := read_f32(w, id, comp, u16(at + 2)) or { f32(0) }
		c.swatch(ui.control_h, ui.rgba(channel(r), channel(g), channel(b), 255), ui.radius_control)
	}
	mut err := ''
	for k in at .. at + n {
		f := fields[k]
		prefix := if is_color {
			''
		} else if f.name.len <= 2 {
			f.name
		} else {
			unsafe { tos(f.name.str + f.name.len - 1, 1) }
		}
		if err.len == 0 {
			err = e.ins.err_text(id, comp, u16(k))
		}
		e.field_box(mut c, mut srv, w, id, comp, cname, u16(k), f, prefix, true)
	}
	c.close()
	if err.len > 0 {
		c.text(err, .caption, ui.danger)
	}
	c.close()
	c.property_row_end()
}

// A field on its own row.
fn (mut e Editor) field_row(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema) {
	c.property_row_begin(f.name)
	e.field_box(mut c, mut srv, w, id, comp, cname, fi, f, '', false)
	c.property_row_end()
}

// Number box of a field: drag group, commit of a typed value, and range check. grouped: the row shows the error text, the box only the red edge.
fn (mut e Editor) field_box(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema, prefix string, grouped bool) {
	is_int := f.typ == .i32_
	cur := if is_int {
		bits := w.get_field(id, comp, fi) or { return }
		f32(i32(u32(bits)))
	} else {
		read_f32(w, id, comp, fi) or { return }
	}
	mut v := cur
	err := if f.readonly { '' } else { e.ins.err_text(id, comp, fi) }
	// Ranged field: a typed value outside [min, max] is rejected (the field stays in edit mode).
	lo := if f.ranged { f32(f.min) } else if is_int { f32(i32_lo) } else { f32(0) }
	hi := if f.ranged { f32(f.max) } else if is_int { f32(i32_hi) } else { f32(0) }
	// shortcut: i32 is also edited with the f32 number field; f32 holds integers exactly only up to 2^24, larger values
	// are rounded. upgrade: a real integer widget (an i64 field in ui) when values above 2^24 are needed.
	res := c.number_field_ex(f.name, mut &v, ui.NumberFieldOpts{
		unit:     f.unit
		decimals: if is_int { 0 } else { 2 }
		step:     if is_int {
			f32(1)
		} else if f.unit == 'm' {
			f32(0.1)
		} else {
			f32(0.01)
		}
		readonly:   f.readonly
		error:      if grouped { '' } else { err }
		invalid:    err.len > 0
		prefix:     prefix
		drag_clamp: f.ranged
		drag_min:   f32(f.min)
		drag_max:   f32(f.max)
		min:        lo
		max:        hi
		reject:     f.ranged || is_int
	})
	e.ins.hit(hit_field, comp, fi, c.id(f.name), v)
	if res.rejected {
		e.ins.set_range_err(id, comp, fi, cname, f)
	} else if res.escaped {
		e.ins.clear_err(id, comp, fi)
	}
	if res.drag_started {
		srv.history_begin_group()
		e.ins.grouping = true
		e.ins.group_id = id
		e.ins.group_comp = comp
		e.note_len = 0
	}
	if res.drag_cancelled {
		e.cancel_drag(mut srv, id, cname, f, v)
	} else if res.changed || res.committed {
		e.commit_field(mut srv, id, comp, cname, fi, f, cur, v)
	}
	if res.drag_ended && e.ins.grouping {
		srv.history_end_group()
		e.ins.grouping = false
	}
}

// Write: during a drag the value is clamped to the edge (a typed value is rejected in the widget, so an out-of-range one does not arrive here).
// On a successful write, the field's error is cleared.
fn (mut e Editor) commit_field(mut srv protocol.Server, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema, cur f32, v f32) {
	mut out := v
	if f.ranged {
		lo := f32(f.min)
		hi := f32(f.max)
		if out < lo || out > hi {
			out = if out < lo { lo } else { hi }
		}
	}
	if f.typ == .i32_ {
		out = f32(math.round(out)) // nearest integer
	}
	if out != cur {
		e.field_request(mut srv, id, cname, f, out)
	}
	e.ins.clear_err(id, comp, fi)
}

// bool field: checkbox; a click is a single component.set (one undo step).
fn (mut e Editor) bool_row(mut c ui.Context, mut srv protocol.Server, w &ecs.World, id ecs.EntityID, comp u16, cname string, fi u16, f ecs.FieldSchema) {
	bits := w.get_field(id, comp, fi) or { return }
	mut v := bits != 0
	c.property_row_begin(f.name)
	c.push_id(int(fi))
	e.ins.hit(hit_bool, comp, fi, c.id(''), if v { f32(1) } else { f32(0) })
	// Already written in the label column; the box's own label is empty.
	changed := c.checkbox_ex('', mut &v, !f.readonly)
	c.pop_id()
	c.property_row_end()
	if changed && !f.readonly {
		mut r := ReqBuf{}
		r.begin('component.set')
		r.param_entity('entity', id)
		r.param_str('component', cname)
		r.param_str('field', f.name)
		r.param_bool('value', v)
		_ = editor_request(mut e, mut srv, r.end(), 'request')
	}
}

// entity and symbol fields: read-only text (entity: none or a number; symbol: a number).
fn (mut e Editor) text_row(mut c ui.Context, w &ecs.World, id ecs.EntityID, comp u16, fi u16, f ecs.FieldSchema) {
	bits := w.get_field(id, comp, fi) or { return }
	c.property_row_begin(f.name)
	c.push_id(int(fi))
	s := e.ins.hit_text_row(comp, fi, c.id('v'), f.typ == .entity && bits == u64(ecs.null_entity), bits)
	// Same box as a read-only number field (height, padding, border, dimmed text).
	c.open('v', ui.Box{
		dir:         .row
		width:       ui.grow()
		height:      ui.fixed(ui.control_h)
		padding:     ui.pad_xy(ui.space_2, 0)
		gap:         ui.space_2
		align_cross: .center
		bg:          ui.surface_2
		border:      ui.border_strong
		border_w:    1
		radius:      ui.radius_control
		clip:        true
	})
	c.text(s, .mono, ui.text_muted)
	c.close()
	c.pop_id()
	c.property_row_end()
}

// Drag cancel (Esc): the group is undone and not pushed onto the stack. On overflow the start value is written back and
// the group closes normally.
// v is the start value at the moment of cancel (the number field returns it on Esc).
fn (mut e Editor) cancel_drag(mut srv protocol.Server, id ecs.EntityID, cname string, f ecs.FieldSchema, v f32) {
	if !e.ins.grouping {
		return
	}
	e.ins.grouping = false
	srv.history_cancel_group() or {
		e.field_request(mut srv, id, cname, f, v)
		srv.history_end_group()
		e.set_note('undo history is full; value restored')
	}
}

// component.set (single field) with the editor source.
fn (mut e Editor) field_request(mut srv protocol.Server, id ecs.EntityID, cname string, f ecs.FieldSchema, v f32) {
	mut r := ReqBuf{}
	r.begin('component.set')
	r.param_entity('entity', id)
	r.param_str('component', cname)
	r.param_str('field', f.name)
	if f.typ == .i32_ {
		x := math.round(f64(v))
		r.param_int('value', int(if x < i32_lo { i32_lo } else if x > i32_hi { i32_hi } else { x }))
	} else {
		r.param_f32('value', v)
	}
	_ = editor_request(mut e, mut srv, r.end(), 'request')
}

// component.add / component.remove (by component name, no value).
fn (mut e Editor) comp_request(mut srv protocol.Server, method string, id ecs.EntityID, cname string) {
	mut r := ReqBuf{}
	r.begin(method)
	r.param_entity('entity', id)
	r.param_str('component', cname)
	_ = editor_request(mut e, mut srv, r.end(), 'request')
}

// Did the inspector show "No selection" in the last frame (read; for tests).
pub fn (e &Editor) inspector_empty() bool {
	return e.ins.empty
}

// Value shown in a field row in the last frame (the same value the number field drew; 1 or 0 for bool); none if there is none
// (for tests).
pub fn (e &Editor) inspector_shown(comp u16, field u16) ?f32 {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if (h.kind == hit_field || h.kind == hit_bool) && h.comp == comp && h.field == field {
			return h.val
		}
	}
	return none
}

// Text of the read-only (entity, symbol) field row in the last frame; none if there is none (for tests).
pub fn (e &Editor) inspector_text(comp u16, field u16) ?string {
	for k in 0 .. e.ins.nhits {
		h := e.ins.hits[k]
		if h.kind == hit_text && h.comp == comp && h.field == field {
			return unsafe { tos(&e.ins.txt[h.slot][0], e.ins.txt_len[h.slot]).clone() }
		}
	}
	return none
}
