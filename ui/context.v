module ui

// Identity contract: label = id. Under the same parent, the same label shares the same state (scroll, open/closed,
// interaction). Repeated items (a list row, one per entity in the inspector) are separated with push_id(n), e.g.
// push_id(int(entity_index)) in the inspector, and closed with pop_id. An id collision is silent.

import math

const fnv_offset = u32(2166136261)
const fnv_prime = u32(16777619)

// Offsets of the persistent state field (data): hover transition (f32 value, target flag, f64 start time),
// section open/closed.
const off_base = 0
const off_target = 4
const off_collapsed = 5
const off_start = 8
const off_open = 5 // menu open (the menu id does not collide with the section)
// Number field (no hover): drag start value f32, and the dragging and cancelled-with-Esc flags.
const off_num_v0 = 0
const off_num_drag = 4
const off_num_cancel = 5
// Section: whether the default state was applied (set from default_open on the first frame).
const off_sec_init = 6
// Menu trigger: highlighted item index (255 = none) and the item count in the last frame (keyboard navigation).
const off_menu_hl = 6
const off_menu_n = 7
const menu_none = u8(255)

// Persistent state: keyed by id; entries not seen for 2 frames are deleted in end().
struct StateSlot {
mut:
	id         u32
	seen       u32
	rect_frame u32
	rect       Rect
	scroll     f32
	tip_on     bool // tooltip: the pointer is on this id
	tip_since  f64  // tooltip: start of hovering
	data       [16]u8 // widget-specific field
}

// No alignment: the value is read and written as a byte copy.
fn (s &StateSlot) f32_at(off int) f32 {
	mut v := f32(0)
	unsafe {
		vmemcpy(voidptr(&v), voidptr(&s.data[off]), 4)
	}
	return v
}

fn (mut s StateSlot) set_f32(off int, v f32) {
	unsafe {
		vmemcpy(voidptr(&s.data[off]), voidptr(&v), 4)
	}
}

fn (s &StateSlot) f64_at(off int) f64 {
	mut v := f64(0)
	unsafe {
		vmemcpy(voidptr(&v), voidptr(&s.data[off]), 8)
	}
	return v
}

fn (mut s StateSlot) set_f64(off int, v f64) {
	unsafe {
		vmemcpy(voidptr(&s.data[off]), voidptr(&v), 8)
	}
}

fn (s &StateSlot) flag(off int) bool {
	return s.data[off] != 0
}

fn (mut s StateSlot) set_flag(off int, v bool) {
	s.data[off] = if v { u8(1) } else { u8(0) }
}

pub enum CursorHint {
	arrow
	text
	resize_h
	hand
}

// Result of an interaction with an id. Click: press and release on the same id.
pub struct Interaction {
pub:
	hovered  bool
	pressed  bool
	clicked  bool
	dragging bool
	drag_dx  f32
	drag_dy  f32
	focused  bool
}

// No allocation per frame: all buffers are allocated in new().
pub struct Context {
mut:
	atl          &Atlas
	inp          Input
	vw           f32
	vh           f32
	scale        f32
	nodes        []Node
	n            int
	stack        []int
	depth        int
	skip         int // close counter for open nodes dropped on capacity overflow
	overflow     u32
	frame        u32
	id_stack     [32]u32
	id_top       int
	id_over      int
	states       []StateSlot
	scratch      []StateSlot
	list         DrawList
	hit_cur      u32 // the topmost id under the pointer in this frame (draw order)
	hit_prev     u32 // result of the previous frame
	active       u32 // id pressed with the left button
	focus        u32
	focus_cur    []u32 // focusable ids of this frame, in draw order (max_focus capacity)
	focus_n      int
	focus_prev   []u32 // previous frame; end() swaps the two (no copy, no allocation)
	focus_prev_n int
	max_focus    int
	state_ovf    u32 // number of requests made while the state table or focus list was full (no silent drop)
	visited      u32 // number of (visible) nodes the draw pass visited in this frame
	vl_bottom    f32 // virtual list: bottom spacer height (used by virtual_list_end)
	menu_idx     int  // number of items processed in the open menu (this frame)
	kb_menu      bool // an open menu owns the keyboard this frame (previous frame's state; menu keys do not go to other widgets)
	kb_menu_next bool // a menu is open in this frame, so kb_menu for the next frame
	drag_dx      f32
	drag_dy      f32
	cursor       CursorHint
	last_id      u32 // id of the last opened box (tooltip target)
	txt_id       u32 // focused text field (at most one)
	txt_snap     TextBuf // text field: the text at focus time (Esc restores it)
	txt_cur      int
	num_id       u32 // number field being edited; text field focus does not clear it
	num_buf      TextBuf // number field edit text
	num_cur      int
	num_fresh    bool // number field: the first input replaces the text (stays until typing)
	num_moved    bool // whether this press became a drag (if so, the click does not start editing)
	focus_visible bool // focus came via the keyboard (Tab): the ring is drawn, Enter/Space activates
	press_x      f32 // left button press position (for the drag threshold)
	press_y      f32
	drag_on      bool // active press passed the threshold: drag in progress
	num_bufs     [64][32]u8 // number field display texts; rotates per frame
	num_n        int
	menu_cur     u32 // id of the last menu_button (menu_item closes it)
	menu_alpha   f32 // opacity of the open menu
	tip_shown    bool
	in_prop      bool // inside a property row: the number field fills the rest of the panel
}

pub fn Context.new(atlas &Atlas, max_nodes u32, max_cmds u32) !Context {
	if max_nodes == 0 {
		return error('ui: max_nodes cannot be zero')
	}
	n := int(max_nodes)
	// Focus list size: a quarter of the node count (at least 64); overflow is counted in state_overflow.
	max_focus := if n / 4 > 64 { n / 4 } else { 64 }
	return Context{
		// shortcut: the atlas must stay alive for the whole Context lifetime (the caller owns it); unsafe instead of @[heap]
		atl:        unsafe { atlas }
		nodes:      []Node{len: n}
		stack:      []int{len: n + 1}
		states:     []StateSlot{len: n * 2}
		scratch:    []StateSlot{len: n * 2}
		list:       DrawList.new(max_cmds)
		max_focus:  max_focus
		focus_cur:  []u32{len: max_focus}
		focus_prev: []u32{len: max_focus}
	}
}

// Number of requests accumulated while the state table or focus list was full (diagnostic for an undersized table).
pub fn (c &Context) state_overflow() u32 {
	return c.state_ovf
}

// Number of (visible) nodes visited in the last draw pass; diagnostic for clipping detail.
pub fn (c &Context) paint_visits() u32 {
	return c.visited
}

// Logical window size; the root node has this size.
pub fn (mut c Context) begin(input Input, width f32, height f32, scale f32) {
	// If the scale differs from the atlas scale, glyphs are drawn at the wrong size; this is a caller error and is not silently ignored.
	assert math.abs(scale - c.atl.scale()) <= 0.001, 'ui: begin scale does not match the atlas scale'
	c.drag_dx = input.mouse_x - c.inp.mouse_x
	c.drag_dy = input.mouse_y - c.inp.mouse_y
	c.inp = input
	c.vw = width
	c.vh = height
	c.scale = scale
	c.frame++
	c.n = 0
	c.depth = 0
	c.skip = 0
	c.overflow = 0
	c.visited = 0
	c.menu_idx = 0
	c.kb_menu = c.kb_menu_next
	c.kb_menu_next = false
	c.id_top = 0
	c.id_over = 0
	c.hit_cur = 0
	c.focus_n = 0
	c.cursor = .arrow
	c.num_n = 0
	c.tip_shown = false
	c.list.clear()
	c.in_prop = false
	c.tab_focus()
	// Every press drops focus; text and number fields take it back on their own press.
	if input.pressed[0] {
		c.focus = 0
		c.focus_visible = false
	}
	root := c.alloc(0, Box{
		dir:    .column
		width:  fixed(width)
		height: fixed(height)
	}, -1)
	c.nodes[root].is_root = true
	c.push(root)
}

pub fn (mut c Context) end() &DrawList {
	c.drop_stale()
	c.layout()
	c.paint(0, Rect{
		w: c.vw
		h: c.vh
	})
	for i in 1 .. c.n {
		if c.nodes[i].is_root {
			c.paint(i, Rect{
				w: c.vw
				h: c.vh
			})
		}
	}
	c.hit_prev = c.hit_cur
	c.focus_prev, c.focus_cur = c.focus_cur, c.focus_prev
	c.focus_prev_n = c.focus_n
	if c.inp.released[0] {
		c.active = 0
	}
	c.persist()
	return &c.list
}

pub fn (mut c Context) open(label string, b Box) u32 {
	id := c.id(label)
	c.last_id = id
	if c.skip > 0 {
		c.skip++
		c.overflow++
		return id
	}
	i := c.alloc(id, b, c.top())
	if i < 0 {
		c.skip = 1
		c.overflow++
		return id
	}
	c.nodes[i].slot = c.touch(id)
	// Wheel: the offset changes when the pointer is over the box's last position; clamping is done in layout (place).
	if b.scroll_y && c.inp.wheel_y != 0 && c.nodes[i].slot >= 0 && c.hovered_prev(id) {
		c.states[c.nodes[i].slot].scroll -= c.inp.wheel_y * 3 * row_h
	}
	c.push(i)
	return id
}

pub fn (mut c Context) close() {
	if c.skip > 0 {
		c.skip--
		return
	}
	if c.depth > 1 {
		c.depth--
	}
}

pub fn (mut c Context) text(s string, role TextRole, color Color) {
	i := c.leaf(.text, Box{
		width:  fit()
		height: fit()
	})
	if i < 0 {
		return
	}
	c.nodes[i].text = s
	c.nodes[i].role = role
	c.nodes[i].color = color
	c.nodes[i].content[0] = c.atl.measure(s, role)
	c.nodes[i].content[1] = c.atl.line_height(role)
}

pub fn (mut c Context) icon(i Icon, color Color) {
	idx := c.leaf(.icon, Box{
		width:  fixed(icon_size)
		height: fixed(icon_size)
	})
	if idx < 0 {
		return
	}
	c.nodes[idx].icon = i
	c.nodes[idx].color = color
}

pub fn (mut c Context) spacer() {
	c.leaf(.plain, Box{
		width:  grow()
		height: fit()
	})
}

// A root independent of the tree; drawn after the tree. Closed with close().
pub fn (mut c Context) overlay(label string, x f32, y f32, b Box) u32 {
	id := c.id(label)
	if c.skip > 0 {
		c.skip++
		c.overflow++
		return id
	}
	i := c.alloc(id, b, -1)
	if i < 0 {
		c.skip = 1
		c.overflow++
		return id
	}
	c.nodes[i].is_root = true
	c.nodes[i].pos[0] = x
	c.nodes[i].pos[1] = y
	c.nodes[i].slot = c.touch(id)
	c.push(i)
	return id
}

pub fn (c &Context) id(label string) u32 {
	h := fnv_bytes(c.base_id(), label)
	return if h == 0 { u32(1) } else { h }
}

pub fn (mut c Context) push_id(n int) {
	mut h := c.base_id()
	for k in 0 .. 4 {
		h = (h ^ u32((n >> (k * 8)) & 0xFF)) * fnv_prime
	}
	if c.id_top < c.id_stack.len {
		c.id_stack[c.id_top] = h
		c.id_top++
	} else {
		c.id_over++
	}
}

pub fn (mut c Context) pop_id() {
	if c.id_over > 0 {
		c.id_over--
		return
	}
	if c.id_top > 0 {
		c.id_top--
	}
}

// Logical rectangle of the previous frame; only valid for the immediately previous frame.
pub fn (c &Context) prev_rect(id u32) ?Rect {
	h := c.probe(id)
	if h < 0 || c.states[h].id != id {
		return none
	}
	s := c.states[h]
	if s.rect_frame == 0 || s.rect_frame + 1 != c.frame {
		return none
	}
	return s.rect
}

pub fn (c &Context) input() &Input {
	return &c.inp
}

pub fn (c &Context) atlas() &Atlas {
	return c.atl
}

pub fn (c &Context) node_overflow() u32 {
	return c.overflow
}

// Rectangle from the last completed layout; no frame check (the showcase script finds positions between frames).
pub fn (c &Context) last_rect(label string) ?Rect {
	return c.last_rect_id(c.id(label))
}

// Last frame's rectangle for an id (if the id depends on the push_id stack, the label cannot be looked up); no allocation.
pub fn (c &Context) last_rect_id(id u32) ?Rect {
	h := c.probe(id)
	if h < 0 || c.states[h].id != id || c.states[h].rect_frame == 0 {
		return none
	}
	return c.states[h].rect
}

// Node count of this frame (for measurement and diagnostics).
pub fn (c &Context) node_count() u32 {
	return u32(c.n)
}

// Interaction: hover, press, click (press and release on the same id), drag.
// A focusable id is added to the draw order (for Tab). A mouse press only gives focus to text and number fields.
pub fn (mut c Context) interact(id u32, focusable bool) Interaction {
	return c.interact_kb(id, focusable, true, false)
}

// key_click false: a focused Enter/Space does not produce a click (text and number fields handle their own keys).
// mouse_focus: a press gives focus to this id (text and number fields).
fn (mut c Context) interact_kb(id u32, focusable bool, key_click bool, mouse_focus bool) Interaction {
	c.touch(id)
	if focusable {
		if c.focus_n < c.focus_cur.len {
			c.focus_cur[c.focus_n] = id
			c.focus_n++
		} else {
			c.state_ovf++
		}
	}
	hovered := c.hit_prev == id && c.hovered_prev(id)
	if c.inp.pressed[0] && hovered {
		c.active = id
		c.press_x = c.inp.mouse_x
		c.press_y = c.inp.mouse_y
		c.drag_on = false
		if mouse_focus {
			c.focus = id
		}
	}
	mut clicked := false
	mut dragging := false
	mut dx := c.drag_dx
	mut dy := c.drag_dy
	if c.active == id {
		if c.inp.released[0] {
			clicked = hovered
			c.active = 0
			c.drag_on = false
		} else if c.inp.down[0] && !c.inp.pressed[0] {
			// Threshold: cumulative movement since the press; on the frame the threshold is crossed, the full offset, then the per-frame difference.
			if !c.drag_on {
				ox := c.inp.mouse_x - c.press_x
				oy := c.inp.mouse_y - c.press_y
				if math.abs(ox) >= drag_threshold || math.abs(oy) >= drag_threshold {
					c.drag_on = true
					dx = ox
					dy = oy
				}
			}
			dragging = c.drag_on
		}
	}
	// When focused (and only if it came via the keyboard), Enter/Space activates (keyboard accessibility).
	if key_click && focusable && c.focus == id && c.focus_visible && (c.key_pressed(.enter) || c.key_pressed(.space)) {
		clicked = true
	}
	return Interaction{
		hovered:  hovered
		pressed:  c.active == id && c.inp.down[0]
		clicked:  clicked
		dragging: dragging
		drag_dx:  if dragging { dx } else { f32(0) }
		drag_dy:  if dragging { dy } else { f32(0) }
		focused:  c.focus == id
	}
}

pub fn (c &Context) focused_id() u32 {
	return c.focus
}

pub fn (mut c Context) set_cursor_hint(h CursorHint) {
	c.cursor = h
}

pub fn (c &Context) cursor_hint() CursorHint {
	return c.cursor
}

// Hover value 0..1 per id; when the target changes it moves with ease-out within motion_ms.
pub fn (mut c Context) hover_t(id u32, hovered bool) f32 {
	h := c.touch(id)
	if h < 0 {
		return if hovered { f32(1) } else { f32(0) }
	}
	now := c.inp.time_ms
	mut s := &c.states[h]
	cur := motion_value(s.f32_at(off_base), s.flag(off_target), s.f64_at(off_start), now)
	if hovered != s.flag(off_target) {
		s.set_f32(off_base, cur)
		s.set_flag(off_target, hovered)
		s.set_f64(off_start, now)
	}
	return cur
}

fn motion_value(base f32, target bool, start f64, now f64) f32 {
	mut p := (now - start) / f64(motion_ms)
	if p < 0 {
		p = 0
	}
	if p > 1 {
		p = 1
	}
	e := f32(1 - (1 - p) * (1 - p))
	return if target { base + (1 - base) * e } else { base * (1 - e) }
}

// Section open/closed state; true when open. A click toggles it. Set from default_open on the first frame.
fn (mut c Context) section_open(id u32, clicked bool, default_open bool) bool {
	h := c.touch(id)
	if h < 0 {
		return true
	}
	if !c.states[h].flag(off_sec_init) {
		c.states[h].set_flag(off_sec_init, true)
		c.states[h].set_flag(off_collapsed, !default_open)
	}
	if clicked {
		c.states[h].set_flag(off_collapsed, !c.states[h].flag(off_collapsed))
	}
	return !c.states[h].flag(off_collapsed)
}

fn fnv_bytes(seed u32, s string) u32 {
	mut h := seed
	for i in 0 .. s.len {
		h = (h ^ u32(s[i])) * fnv_prime
	}
	return h
}

fn (c &Context) base_id() u32 {
	return if c.id_top > 0 { c.id_stack[c.id_top - 1] } else { fnv_offset }
}

fn (c &Context) top() int {
	return if c.depth > 0 { c.stack[c.depth - 1] } else { -1 }
}

fn (mut c Context) push(i int) {
	c.stack[c.depth] = i
	c.depth++
}

fn (mut c Context) alloc(id u32, b Box, parent int) int {
	if c.n >= c.nodes.len {
		return -1
	}
	i := c.n
	c.n++
	c.nodes[i] = Node{
		id:     id
		box:    b
		parent: parent
		first:  -1
		last:   -1
		next:   -1
		slot:   -1
	}
	if parent >= 0 {
		last := c.nodes[parent].last
		if last >= 0 {
			c.nodes[last].next = i
		} else {
			c.nodes[parent].first = i
		}
		c.nodes[parent].last = i
	}
	return i
}

fn (mut c Context) leaf(kind NodeKind, b Box) int {
	if c.skip > 0 {
		c.overflow++
		return -1
	}
	i := c.alloc(0, b, c.top())
	if i < 0 {
		c.overflow++
		return -1
	}
	c.nodes[i].kind = kind
	return i
}

// Open addressing: the id's slot or the first empty slot; -1 if the table is full.
fn (c &Context) probe(id u32) int {
	cap := c.states.len
	mut h := int(id % u32(cap))
	for _ in 0 .. cap {
		if c.states[h].id == id || c.states[h].id == 0 {
			return h
		}
		h = (h + 1) % cap
	}
	return -1
}

fn (mut c Context) touch(id u32) int {
	h := c.probe(id)
	if h < 0 {
		// Full table: the caller behaves statelessly (drag events are skipped); the counter makes this visible.
		c.state_ovf++
		return -1
	}
	if c.states[h].id == 0 {
		c.states[h].id = id
	}
	c.states[h].seen = c.frame
	return h
}

// Whether the k key was pressed in this frame. An open menu (kb_menu) owns the Tab/Enter/Space/Esc/arrow keys: other widgets do not see them.
fn (c &Context) key_pressed(k Key) bool {
	if c.kb_menu && (k == .enter || k == .space || k == .escape || k == .up || k == .down || k == .tab) {
		return false
	}
	return c.raw_key(k)
}

// For the menu's own keys and for queries that ignore ownership: Input.keys edge events (auto-repeat is not counted).
fn (c &Context) raw_key(k Key) bool {
	for i in 0 .. c.inp.key_count {
		if c.inp.keys[i] == k && !c.inp.key_repeat[i] {
			return true
		}
	}
	return false
}

// Whether the id was drawn in this frame (marked by touch). The focus and edit of an id that was not drawn are dropped.
fn (c &Context) seen_now(id u32) bool {
	h := c.probe(id)
	return h >= 0 && c.states[h].id == id && c.states[h].seen == c.frame
}

// The pending edit of a field that was not drawn is dropped (the value is not applied); the old id does not leak into the next field.
fn (mut c Context) drop_stale() {
	if c.focus != 0 && !c.seen_now(c.focus) {
		c.focus = 0
		c.focus_visible = false
	}
	if c.num_id != 0 && !c.seen_now(c.num_id) {
		c.num_id = 0
	}
	if c.txt_id != 0 && !c.seen_now(c.txt_id) {
		c.txt_id = 0
	}
}

// True while a text or number field is being edited: editor shortcuts must be skipped in this frame.
// Fields update this as they are drawn in the frame; the caller should query it after drawing the fields.
pub fn (c &Context) keyboard_captured() bool {
	return c.txt_id != 0 || c.num_id != 0
}

// Gives focus to the label (within the frame, before the field is drawn): the editor path field takes typing right away.
pub fn (mut c Context) focus_label(label string) {
	c.focus = c.id(label)
}

// An open menu (state from the previous frame) owns the keyboard: shortcuts do not run while a menu is open.
pub fn (c &Context) menu_open() bool {
	return c.kb_menu
}

// Drops the editing and drag state; no value is written. The caller calls this when the world changes, so that the widgets'
// old ids are not carried into the new world (number field drag and edit, text field, focus).
pub fn (mut c Context) abandon_edit() {
	c.active = 0
	c.drag_on = false
	c.num_id = 0
	c.txt_id = 0
	c.focus = 0
	c.focus_visible = false
}

// Shortcut: k was pressed in this frame, the keyboard is not in a field, and no open menu owns the keyboard.
// The caller should query the shortcut after drawing the fields.
pub fn (c &Context) shortcut(k Key) bool {
	return !c.keyboard_captured() && !c.kb_menu && c.key_pressed(k)
}

// Whether the previous frame's rectangle contains the pointer.
fn (c &Context) hovered_prev(id u32) bool {
	r := c.prev_rect(id) or { return false }
	return r.contains(c.inp.mouse_x, c.inp.mouse_y)
}

// Tab: forward through the focusable ids, Shift+Tab backward (the previous frame's list).
fn (mut c Context) tab_focus() {
	n := c.focus_prev_n
	if !c.key_pressed(.tab) || n == 0 {
		return
	}
	mut cur := -1
	for i in 0 .. n {
		if c.focus_prev[i] == c.focus {
			cur = i
		}
	}
	next := if c.inp.shift {
		if cur <= 0 { n - 1 } else { cur - 1 }
	} else {
		(cur + 1) % n
	}
	c.focus = c.focus_prev[next]
	c.focus_visible = true
}

// Writes the rectangles of the nodes seen this frame, then drops ids not seen for two frames.
fn (mut c Context) persist() {
	for i in 0 .. c.n {
		nd := c.nodes[i]
		if nd.id == 0 || nd.slot < 0 {
			continue
		}
		c.states[nd.slot].rect = Rect{
			x: nd.pos[0]
			y: nd.pos[1]
			w: nd.sz[0]
			h: nd.sz[1]
		}
		c.states[nd.slot].rect_frame = c.frame
	}
	c.compact()
}

fn (mut c Context) compact() {
	mut k := 0
	for j in 0 .. c.states.len {
		if c.states[j].id != 0 && c.frame - c.states[j].seen < 2 {
			c.scratch[k] = c.states[j]
			k++
		}
	}
	for j in 0 .. c.states.len {
		c.states[j] = StateSlot{}
	}
	for j in 0 .. k {
		h := c.probe(c.scratch[j].id)
		c.states[h] = c.scratch[j]
	}
}
