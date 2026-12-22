module ui

pub enum ButtonKind {
	primary
	secondary
	ghost
}

pub fn (mut c Context) button(label string, kind ButtonKind) bool {
	return c.button_ex(label, kind, true)
}

// Button colors, border color and thickness. A disabled item carries no accent (primary: surface_2 + 1 px border).
fn button_style(kind ButtonKind, enabled bool, t f32) (Color, Color, Color, f32) {
	mut bg := mix(surface_2, surface_hover, t)
	mut fg := if enabled { text_primary } else { text_muted }
	mut edge := Color(0)
	mut edge_w := f32(0)
	match kind {
		.primary {
			if enabled {
				bg = mix(accent, accent_hover, t)
				fg = accent_text
			} else {
				bg = surface_2
				edge = border
				edge_w = 1
			}
		}
		.secondary {
			edge = border
			edge_w = 1
		}
		.ghost {
			bg = mix(surface_hover.with_alpha(0), surface_hover, t)
		}
	}
	return bg, fg, edge, edge_w
}

pub fn (mut c Context) button_ex(label string, kind ButtonKind, enabled bool) bool {
	id := c.id(label)
	it := c.interact(id, enabled)
	t := c.hover_t(id, enabled && it.hovered)
	bg, fg, edge, edge_w := button_style(kind, enabled, t)
	c.open(label, Box{
		width:       fit()
		height:      fixed(control_h)
		padding:     pad_xy(space_3, 0)
		align_main:  .center
		align_cross: .center
		bg:          bg
		border:      edge
		border_w:    edge_w
		radius:      radius_control
	})
	c.text(label, .body_strong, fg)
	c.close()
	return enabled && it.clicked
}

pub fn (mut c Context) icon_button(label string, i Icon, active bool) bool {
	return c.icon_button_ex(label, i, active, true)
}

// Disabled icon button: not clickable, the icon is drawn in text_muted (same rule as button_ex).
pub fn (mut c Context) icon_button_ex(label string, i Icon, active bool, enabled bool) bool {
	return c.icon_button_colors(label, i, active, enabled, surface_2, text_primary)
}

// Icon button of something that keeps running: accent colors while it is on.
pub fn (mut c Context) icon_button_on(label string, i Icon, on bool) bool {
	return c.icon_button_colors(label, i, on, true, selection_bg, accent_hover)
}

fn (mut c Context) icon_button_colors(label string, i Icon, active bool, enabled bool, active_bg Color, active_fg Color) bool {
	id := c.id(label)
	it := c.interact(id, enabled)
	t := c.hover_t(id, enabled && it.hovered)
	bg := if active { active_bg } else { mix(surface_hover.with_alpha(0), surface_hover, t) }
	c.open(label, Box{
		width:       fixed(control_h)
		height:      fixed(control_h)
		align_main:  .center
		align_cross: .center
		bg:          bg
		radius:      radius_control
	})
	c.icon(i, if !enabled {
		text_muted
	} else if active {
		active_fg
	} else {
		text_secondary
	})
	c.close()
	return enabled && it.clicked
}

// Color sample. It has no id: a click on it belongs to the parent (e.g. a list row).
pub fn (mut c Context) swatch(size f32, color Color, radius f32) {
	c.leaf(.plain, Box{
		width:    fixed(size)
		height:   fixed(size)
		bg:       color
		border:   border_strong
		border_w: 1
		radius:   radius
	})
}

// The value bool parameter cannot be mut in V; the caller passes a &bool.
pub fn (mut c Context) checkbox(label string, mut value &bool) bool {
	return c.checkbox_ex(label, mut value, true)
}

// enabled=false: non-interactive, dimmed drawing (read-only fields); the value does not change.
pub fn (mut c Context) checkbox_ex(label string, mut value &bool, enabled bool) bool {
	it := if enabled { c.interact(c.id(label), true) } else { Interaction{} }
	mut changed := false
	if it.clicked {
		unsafe {
			*value = !*value
		}
		changed = true
	}
	checked := unsafe { *value }
	c.open(label, Box{
		dir:         .row
		width:       fit()
		height:      fixed(control_h)
		gap:         space_2
		align_cross: .center
	})
	// Checked box: filled accent and check icon; an unchecked box is only a frame.
	mut idx := -1
	if checked {
		idx = c.leaf(.icon, Box{
			width:    fixed(icon_size)
			height:   fixed(icon_size)
			bg:       if enabled { accent } else { border_strong }
			border:   if enabled { accent } else { border_strong }
			border_w: 1
			radius:   radius_control
		})
		if idx >= 0 {
			c.nodes[idx].icon = .check
			c.nodes[idx].color = if enabled { accent_text } else { text_muted }
		}
	} else {
		c.leaf(.plain, Box{
			width:    fixed(icon_size)
			height:   fixed(icon_size)
			bg:       surface_2
			border:   border_strong
			border_w: 1
			radius:   radius_control
		})
	}
	c.text(label, .body, if enabled { text_primary } else { text_muted })
	c.close()
	return changed
}

// When extra content is needed on the right, this pair is used instead of list_row.
pub fn (mut c Context) list_row_begin(label string, selected bool) Interaction {
	return c.list_row_begin_pad(label, selected, pad_xy(space_3, 0))
}

pub fn (mut c Context) list_row_begin_pad(label string, selected bool, padding Pad) Interaction {
	id := c.id(label)
	it := c.interact(id, true)
	t := c.hover_t(id, it.hovered)
	bg := if selected { selection_bg } else { mix(surface_hover.with_alpha(0), surface_hover, t) }
	c.open(label, Box{
		dir:         .row
		width:       grow()
		height:      fixed(row_h)
		padding:     padding
		gap:         space_2
		align_cross: .center
		bg:          bg
	})
	return it
}

pub fn (mut c Context) list_row_end() {
	c.close()
}

pub fn (mut c Context) list_row(label string, text string, selected bool) bool {
	it := c.list_row_begin(label, selected)
	c.text_trunc(text, .body, text_primary, c.prev_inner_w(c.id(label), space_3))
	c.list_row_end()
	return it.clicked
}

// Section options. If trailing_icon is set, a ghost icon button appears at the right end of the header (e.g. remove component).
pub struct SectionOpts {
pub:
	default_open  bool = true
	trailing_icon ?Icon
	trailing_tip  string
}

pub struct SectionResult {
pub:
	open             bool
	trailing_clicked bool
}

// Collapsible header; its open state is persistent, default open. Returns true when open.
pub fn (mut c Context) section(label string, title string) bool {
	return c.section_ex(label, title, SectionOpts{}).open
}

// Variant of section that takes options. The right icon does not collapse the header; it only sets trailing_clicked.
pub fn (mut c Context) section_ex(label string, title string, o SectionOpts) SectionResult {
	id := c.id(label)
	it := c.interact(id, true)
	open := c.section_open(id, it.clicked, o.default_open)
	t := c.hover_t(id, it.hovered)
	c.open(label, Box{
		dir:         .row
		width:       grow()
		height:      fixed(row_h)
		gap:         space_1
		align_cross: .center
		bg:          mix(surface_hover.with_alpha(0), surface_hover, t)
	})
	c.icon(if open { Icon.chevron_down } else { Icon.chevron_right }, text_secondary)
	c.text(title, .body_strong, text_primary)
	mut trailing := false
	if icon := o.trailing_icon {
		c.spacer()
		// Id: separate under the section id (push_id); the node id is based on the same base as open.
		c.push_id(1)
		trailing = c.section_trailing(icon)
		c.pop_id()
		if o.trailing_tip.len > 0 {
			c.tooltip(o.trailing_tip)
		}
	}
	c.close()
	return SectionResult{
		open:             open
		trailing_clicked: trailing
	}
}

// Ghost button on the right of the section header: a row_h square, true when clicked.
fn (mut c Context) section_trailing(i Icon) bool {
	it := c.interact(c.id('trail'), true)
	t := c.hover_t(c.id('trail'), it.hovered)
	c.open('trail', Box{
		width:       fixed(row_h)
		height:      fixed(row_h)
		align_main:  .center
		align_cross: .center
		bg:          mix(surface_hover.with_alpha(0), surface_hover, t)
		radius:      radius_control
	})
	c.icon(i, text_secondary)
	c.close()
	return it.clicked
}

const ellipsis_cp = u32(0x2026)

// Text that does not fit is cut at a code point boundary and ends with …. No new string is built: glyphs are
// drawn directly during layout. max_w is in logical pixels; the drawn width of the text itself is ≤ max_w (including …).
pub fn (mut c Context) text_trunc(s string, role TextRole, color Color, max_w f32) {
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
	c.nodes[i].content[1] = c.atl.line_height(role)
	full := c.atl.measure(s, role)
	if full <= max_w {
		c.nodes[i].content[0] = full
		return
	}
	at, w := trunc_prefix(c.atl, s, role, max_w * c.atl.scale())
	c.nodes[i].ell = true
	c.nodes[i].ell_at = at
	c.nodes[i].content[0] = w / c.atl.scale()
}

// Longest code point boundary (byte index) at which prefix + … fits within the physical max_px; the width includes … (physical).
// If none fits, 0 and only … (it overflows; a narrow box that cannot fit is the worst case).
fn trunc_prefix(a &Atlas, s string, role TextRole, max_px f32) (int, f32) {
	ell_adv := a.glyph(role, ellipsis_cp).advance
	mut pen := f32(0)
	mut prev := u32(0)
	mut k := 0
	mut best := 0
	mut best_w := ell_adv
	for {
		wk := if k > 0 { pen + a.kern(role, prev, ellipsis_cp) + ell_adv } else { ell_adv }
		if wk > max_px {
			break
		}
		best = k
		best_w = wk
		if k >= s.len {
			break
		}
		cp, next := utf8_next(s, k)
		if k > 0 {
			pen += a.kern(role, prev, cp)
		}
		pen += a.glyph(role, cp).advance
		prev = cp
		k = next
	}
	return best, best_w
}

// Inner horizontal width of the previous frame's box (edge spacing removed); no limit in the first frame.
fn (c &Context) prev_inner_w(id u32, pad f32) f32 {
	r := c.prev_rect(id) or { return f32(1e9) }
	return r.w - 2 * pad
}

pub fn (mut c Context) separator() {
	c.leaf(.plain, Box{
		width:  grow()
		height: fixed(1)
		bg:     border
	})
}

// Vertical handle: dragging changes size by the horizontal delta and stays within [min, max].
// grows_right: dragging right increases size (left panel); false is the reverse direction for the right panel.
// size &f32: V has no mut scalar parameter. The click area is splitter_w; the visible line is 1 px.
pub fn (mut c Context) splitter(label string, mut size &f32, min f32, max f32, grows_right bool) {
	id := c.id(label)
	it := c.interact(id, false)
	active := it.hovered || it.dragging
	unsafe {
		mut v := *size
		if it.dragging {
			v += if grows_right { it.drag_dx } else { -it.drag_dx }
		}
		if v < min {
			v = min
		}
		if v > max {
			v = max
		}
		*size = v
	}
	if active {
		c.set_cursor_hint(.resize_h)
	}
	t := c.hover_t(id, active)
	c.open(label, Box{
		width:      fixed(splitter_w)
		height:     grow()
		align_main: .center
	})
	c.leaf(.plain, Box{
		width:  fixed(1)
		height: grow()
		bg:     mix(border, accent, t)
	})
	c.close()
}

// Property row: a fixed-width label column and a field (number_field) that fills the remaining width.
// Rows in a section share the same label column; the label is vertically centered.
pub fn (mut c Context) property_row_begin(label string) {
	c.open('prop_row', Box{
		dir:         .row
		width:       grow()
		height:      fit()
		gap:         space_2
		align_cross: .start
	})
	// The label is centered on the field's box, not on the row: an error text below the field does not move it.
	c.open('prop_label', Box{
		dir:         .row
		width:       fixed(label_col_w)
		height:      fixed(control_h)
		align_cross: .center
	})
	c.text(label, .label, text_secondary)
	c.close()
	c.open('prop_field', Box{
		dir:         .row
		width:       grow()
		height:      fit()
		align_cross: .center
	})
	c.in_prop = true
}

pub fn (mut c Context) property_row_end() {
	c.in_prop = false
	c.close()
	c.close()
}

// Toolbar: 1 px border at the bottom of the column; the row is toolbar_h high.
pub fn (mut c Context) toolbar_begin() {
	c.open('toolbar', Box{
		dir:    .column
		width:  grow()
		height: fixed(toolbar_h + 1)
		bg:     surface_1
	})
	c.open('toolbar_row', Box{
		dir:         .row
		width:       grow()
		height:      grow()
		padding:     pad_xy(space_2, 0)
		gap:         space_1
		align_cross: .center
	})
}

pub fn (mut c Context) toolbar_end() {
	c.close()
	c.separator()
	c.close()
}

// Status bar container; the content is written with statusbar_text.
// 1 px border at the top; the text is vertically centered, with a left edge of space_3.
pub fn (mut c Context) statusbar_begin() {
	c.open('statusbar', Box{
		dir:    .column
		width:  grow()
		height: fixed(statusbar_h)
		bg:     surface_1
	})
	c.separator()
	c.open('statusbar_row', Box{
		dir:         .row
		width:       grow()
		height:      grow()
		padding:     pad_xy(space_3, 0)
		gap:         space_3
		align_cross: .center
	})
}

pub fn (mut c Context) statusbar_end() {
	c.close()
	c.close()
}

pub fn (mut c Context) statusbar_text(s string) {
	c.text(s, .caption, text_secondary)
}
