module editor

import ecs
import protocol
import ui

// Hierarchy panel (M4c Task 7): live entities in a virtual list in index order; each row shows the Sprite color and shape, "#index",
// and the name of the last component in registry order (the most specific one, e.g. Wall or Health).
// Selection is shared with the scene view (e.sv.sel). Writes to the world happen only through entity.spawn / entity.despawn.
// Row texts are built in fixed buffers that stay valid for the whole frame (no allocation per frame).

// shortcut: the visible row buffer holds 128 rows (~3300 px visible height); more are not drawn, upgrade: grow it if needed.
const hier_max_rows = 128
const hier_label_cap = 16 // '#' and at most 10 digits
const hier_comp_cap = 48 // longer component names are cut
const hier_swatch = f32(10)
const hier_btns_w = 2 * ui.row_h + ui.space_1 // Duplicate and Delete
const spawn_size_div = f32(20) // new Sprite size = view height / 20
const spawn_r = f32(0.8)
const spawn_b = f32(0.85)

const double_click_ms = f64(500) // Windows default

// What the selected row's buttons or shortcuts asked for in this frame; it runs after the inspector (see body).
enum HierAction {
	none
	duplicate
	delete
}

struct Hierarchy {
mut:
	nrows     int // number of rows drawn in this frame
	ids       [hier_max_rows]ecs.EntityID
	labels    [hier_max_rows][hier_label_cap]u8
	label_len [hier_max_rows]int
	comps     [hier_max_rows][hier_comp_cap]u8 // copies: the Scripts panel can replace the registry later in the frame
	comp_len  [hier_max_rows]int
	first     int // first drawn row (overscan rows included); follows the list scroll
	shown     bool // whether shown_id holds the selection last scrolled into view
	shown_id  ecs.EntityID
	action    HierAction
	click_ms  f64 = -double_click_ms // time of the last row click
}

pub fn (h &Hierarchy) label(j int) string {
	return unsafe { tos(&h.labels[j][0], h.label_len[j]) }
}

pub fn (h &Hierarchy) comp(j int) string {
	return unsafe { tos(&h.comps[j][0], h.comp_len[j]) }
}

fn (mut h Hierarchy) fill_label(row int, idx u32) {
	h.labels[row][0] = `#`
	mut digits := [10]u8{}
	mut k := 0
	mut x := idx
	for {
		digits[k] = u8(48 + x % 10)
		k++
		x /= 10
		if x == 0 {
			break
		}
	}
	mut n := 1
	for k > 0 {
		k--
		h.labels[row][n] = digits[k]
		n++
	}
	h.label_len[row] = n
}

// Name of the entity's last component in registry order; empty if it has none.
fn (mut h Hierarchy) fill_comp(row int, reg &ecs.Registry, w &ecs.World, id ecs.EntityID) {
	h.comp_len[row] = 0
	for k := int(reg.count()) - 1; k >= 0; k-- {
		if !w.has(id, u16(k)) {
			continue
		}
		schema := reg.component(u16(k)) or { continue }
		mut n := if schema.name.len < hier_comp_cap { schema.name.len } else { hier_comp_cap }
		for n > 0 && n < schema.name.len && (schema.name[n] & 0xC0) == 0x80 {
			n--
		}
		for i in 0 .. n {
			h.comps[row][i] = schema.name[i]
		}
		h.comp_len[row] = n
		return
	}
}

// IDs of the visible rows: the [first, first+n) slice of the live entities in index order. Single pass, no allocation.
fn fill_rows(w &ecs.World, first int, n int, mut ids [hier_max_rows]ecs.EntityID) int {
	a := w.entities()
	mut rank := 0
	mut got := 0
	for i in u32(0) .. a.high_water() {
		id := a.handle_at(i) or { continue }
		if rank >= first && got < n {
			ids[got] = id
			got++
		}
		rank++
		if got >= n {
			break
		}
	}
	return got
}

// Row of a live entity (its order among the live entities by index); none if it is not alive.
fn row_of(w &ecs.World, id ecs.EntityID) ?int {
	if !w.is_alive(id) {
		return none
	}
	a := w.entities()
	mut row := 0
	for i in u32(0) .. id.index() {
		_ = a.handle_at(i) or { continue }
		row++
	}
	return row
}

// Remaining width for the component name: the row box from the previous frame minus everything else on the row.
fn comp_room(c &ui.Context, row string, label_w f32, selected bool) f32 {
	r := c.prev_rect(c.id(row)) or { return f32(1e9) }
	right := if selected { ui.space_1 + ui.space_2 + hier_btns_w } else { ui.space_3 }
	return r.w - ui.space_3 - hier_swatch - label_w - 3 * ui.space_2 - right
}

// 0..1 color channel to a byte; NaN and negative values give 0.
fn channel(v f32) u8 {
	return if v >= 1 {
		u8(255)
	} else if v > 0 {
		u8(v * 255 + 0.5)
	} else {
		u8(0)
	}
}

// The entity's Sprite in small: its color, round for a circle. An empty frame if there is no Sprite.
fn (e &Editor) entity_swatch(mut c ui.Context, w &ecs.World, id ecs.EntityID) {
	f := e.sv.fields
	r := read_f32(w, id, ecs.sprite_id, f.r) or {
		c.swatch(hier_swatch, ui.surface_1, ui.space_1 / 2)
		return
	}
	g := read_f32(w, id, ecs.sprite_id, f.g) or { f32(0) }
	b := read_f32(w, id, ecs.sprite_id, f.b) or { f32(0) }
	shape := read_f32(w, id, ecs.sprite_id, f.shape) or { f32(0) }
	c.swatch(hier_swatch, ui.rgba(channel(r), channel(g), channel(b), 255), if shape >= 0.5 { hier_swatch / 2 } else { ui.space_1 / 2 })
}

// List: if the selection changed, the row is made visible before begin; then only the visible rows.
// Delete (while the keyboard is not captured) deletes the selected entity. The selected row carries the Duplicate and Delete buttons.
fn (mut e Editor) hier_list(mut c ui.Context, mut srv protocol.Server) {
	w := srv.world()
	if w.alive_count() == 0 {
		c.open('hier_none', ui.Box{
			width:   ui.grow()
			height:  ui.fit()
			padding: ui.pad_xy(ui.space_3, ui.space_1)
		})
		c.text('No entities', .caption, ui.text_muted)
		c.close()
	}
	has, sel := e.sv.selected()
	if has != e.hier.shown || (has && sel != e.hier.shown_id) {
		e.hier.shown = has
		e.hier.shown_id = sel
		if has {
			if r := row_of(w, sel) {
				c.reveal_row('hier_list', r, ui.row_h)
			}
		}
	}
	vl := c.virtual_list_begin('hier_list', int(w.alive_count()), ui.row_h, ui.Box{
		dir:    .column
		width:  ui.grow()
		height: ui.grow()
	})
	n := if vl.count < hier_max_rows { vl.count } else { hier_max_rows }
	e.hier.first = vl.first
	e.hier.nrows = fill_rows(w, vl.first, n, mut e.hier.ids)
	for j in 0 .. e.hier.nrows {
		id := e.hier.ids[j]
		e.hier.fill_label(j, id.index())
		e.hier.fill_comp(j, srv.registry(), w, id)
		lbl := e.hier.label(j)
		selected := has && sel == id
		// The buttons are in the same column as the ones in the panel headers and the script rows.
		it := c.list_row_begin_pad(lbl, selected, ui.Pad{
			l: ui.space_3
			r: if selected { ui.space_1 } else { ui.space_3 }
		})
		if it.clicked {
			e.sv.sel = id
			e.hier.click_ms = c.input().time_ms
		}
		e.entity_swatch(mut c, w, id)
		c.text(lbl, .body, ui.text_primary)
		c.spacer()
		label_w := c.atlas().measure(lbl, .body)
		c.text_trunc(e.hier.comp(j), .caption, if selected { ui.text_secondary } else { ui.text_muted }, comp_room(c, lbl,
			label_w, selected))
		if selected {
			c.open('row_btns', ui.Box{
				dir:    .row
				width:  ui.fit()
				height: ui.fit()
				gap:    ui.space_1
			})
			dup, _ := e.sp_icon_btn(mut c, 'Duplicate', .copy, 'Duplicate (Ctrl+D)')
			del, _ := e.sp_icon_btn(mut c, 'Delete', .trash, 'Delete (Delete)')
			// The buttons appear under the pointer when a row is clicked: the second click of a double-click is not theirs.
			if (dup || del) && c.input().time_ms - e.hier.click_ms >= double_click_ms {
				e.hier.action = if dup { .duplicate } else { .delete }
			}
			c.close()
		}
		c.list_row_end()
	}
	c.virtual_list_end()
	if !e.pm.ref_open && c.shortcut(.delete) {
		e.hier.action = .delete
	}
	if !e.pm.ref_open && c.input().ctrl && c.shortcut(.d) {
		e.hier.action = .duplicate
	}
}

// Duplicates the selected entity with entity.clone; the copy is selected. Ignored during a drag (same rule as history_step):
// the copy would join the drag's undo group and take over the rest of the move.
fn (mut e Editor) duplicate_selected(mut srv protocol.Server) {
	if e.group_open() {
		return
	}
	has, id := e.sv.selected()
	if !has {
		return
	}
	mut r := ReqBuf{}
	r.begin('entity.clone')
	r.param_entity('entity', id)
	resp := editor_request(mut e, mut srv, r.end(), 'request') or { return }
	nid := protocol.response_entity(resp) or { return }
	e.sv.sel = nid
}

// The + button: new entity at the camera center (Transform + Sprite); the new entity is selected (the list aligns to its row).
fn (mut e Editor) spawn_at_camera(mut srv protocol.Server) {
	mut r := ReqBuf{}
	r.begin('entity.spawn')
	r.obj_begin('components')
	r.obj_begin('Transform')
	r.param_f32('x', e.cam.cx)
	r.param_f32('y', e.cam.cy)
	r.obj_end()
	r.obj_begin('Sprite')
	r.param_f32('size', e.cam.view_h / spawn_size_div)
	r.param_f32('r', spawn_r)
	r.param_f32('g', spawn_r)
	r.param_f32('b', spawn_b)
	r.obj_end()
	r.obj_end()
	resp := editor_request(mut e, mut srv, r.end(), 'request') or { return }
	id := protocol.response_entity(resp) or { return }
	e.sv.sel = id
}

// Deletes the selected entity. If a drag is open, its group closes first: writes do not go to the deleted entity, and the
// deletion is its own undo step.
fn (mut e Editor) delete_selected(mut srv protocol.Server) {
	has, id := e.sv.selected()
	if !has {
		return
	}
	e.close_drag(mut srv)
	mut r := ReqBuf{}
	r.begin('entity.despawn')
	r.param_entity('entity', id)
	_ = editor_request(mut e, mut srv, r.end(), 'request') or { return }
	e.sv.sel = none
}

