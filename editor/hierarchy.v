module editor

import ecs
import protocol
import ui

// Hierarchy panel (M4c Task 7): live entities in a virtual list in index order; each row shows "#index" and component badges on the right.
// Selection is shared with the scene view (e.sv.sel). Writes to the world happen only through entity.spawn / entity.despawn.
// Row texts are built in fixed buffers that stay valid for the whole frame (no allocation per frame).

// shortcut: the visible row buffer holds 128 rows (~3300 px visible height); more are not drawn, upgrade: grow it if needed.
const hier_max_rows = 128
const hier_label_cap = 16 // '#' and at most 10 digits
const hier_badge_cap = 2 * ecs.max_components // letter and space pairs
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
	letters   [ecs.max_components]u8 // badge letters in registry order (built at init, rebuilt when the registry changes)
	nletters  int
	nrows     int // number of rows drawn in this frame
	ids       [hier_max_rows]ecs.EntityID
	labels    [hier_max_rows][hier_label_cap]u8
	label_len [hier_max_rows]int
	badges    [hier_max_rows][hier_badge_cap]u8
	badge_len [hier_max_rows]int
	first     int // first drawn row (overscan rows included); follows the list scroll
	shown     bool // whether shown_id holds the selection last scrolled into view
	shown_id  ecs.EntityID
	action    HierAction
	click_ms  f64 = -double_click_ms // time of the last row click
}

// Component layout migration: badge letters are rebuilt from the registry (even if the count is the same, the name or order may have changed).
fn (mut h Hierarchy) reset_layout(reg &ecs.Registry) {
	h.refresh_badges(reg)
}

fn (mut h Hierarchy) init(reg &ecs.Registry) {
	h.refresh_badges(reg)
}

// Badge letters are rebuilt from the registry (the registry grows when a script component is defined). No allocation; on each frame
// only the count is compared, and they are rebuilt if the registry changed.
fn (mut h Hierarchy) refresh_badges(reg &ecs.Registry) {
	h.nletters = 0
	for id in u16(0) .. reg.count() {
		schema := reg.component(id) or { continue }
		h.letters[h.nletters] = if schema.name.len > 0 { schema.name[0] } else { `?` }
		h.nletters++
	}
}

pub fn (h &Hierarchy) label(j int) string {
	return unsafe { tos(&h.labels[j][0], h.label_len[j]) }
}

pub fn (h &Hierarchy) badge(j int) string {
	return unsafe { tos(&h.badges[j][0], h.badge_len[j]) }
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

// Letters of the components the entity owns, in registry order, separated by spaces.
fn (mut h Hierarchy) fill_badge(row int, w &ecs.World, id ecs.EntityID) {
	mut m := 0
	for k in 0 .. h.nletters {
		if !w.has(id, u16(k)) {
			continue
		}
		if m > 0 {
			h.badges[row][m] = ` `
			m++
		}
		h.badges[row][m] = h.letters[k]
		m++
	}
	h.badge_len[row] = m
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

// Remaining width for the badges: the row box from the previous frame minus the label, the gaps, the margins and the row's two buttons.
fn badge_room(c &ui.Context, row string, label_w f32, buttons bool) f32 {
	r := c.prev_rect(c.id(row)) or { return f32(1e9) }
	btn := if buttons { 2 * (ui.row_h + ui.space_2) } else { f32(0) }
	return r.w - 2 * ui.space_3 - 2 * ui.space_2 - label_w - btn
}

// List: if the selection changed, the row is made visible before begin; then only the visible rows.
// Delete (while the keyboard is not captured) deletes the selected entity. The selected row carries the Duplicate and Delete buttons.
fn (mut e Editor) hier_list(mut c ui.Context, mut srv protocol.Server) {
	w := srv.world()
	if int(srv.registry().count()) != e.hier.nletters {
		e.hier.refresh_badges(srv.registry())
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
		e.hier.fill_badge(j, w, id)
		lbl := e.hier.label(j)
		selected := has && sel == id
		it := c.list_row_begin(lbl, selected)
		if it.clicked {
			e.sv.sel = id
			e.hier.click_ms = c.input().time_ms
		}
		c.text(lbl, .body, ui.text_primary)
		c.spacer()
		if e.hier.badge_len[j] > 0 {
			label_w := c.atlas().measure(lbl, .body)
			c.text_trunc(e.hier.badge(j), .caption, ui.text_muted, badge_room(c, lbl, label_w, selected))
		}
		if selected {
			dup, _ := e.sp_icon_btn(mut c, 'Duplicate', .copy, 'Duplicate (Ctrl+D)')
			del, _ := e.sp_icon_btn(mut c, 'Delete', .trash, 'Delete (Delete)')
			// The buttons appear under the pointer when a row is clicked: the second click of a double-click is not theirs.
			if (dup || del) && c.input().time_ms - e.hier.click_ms >= double_click_ms {
				e.hier.action = if dup { .duplicate } else { .delete }
			}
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

