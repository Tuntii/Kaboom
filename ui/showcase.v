module ui

// Showcase: the visual proof of the design system. No engine connection; the data is fixed and fake.
// No allocation per frame: the labels are literals or const arrays.

pub enum ShowcasePage {
	editor
	widgets
}

pub struct ShowcaseState {
pub mut:
	selected   int
	left_w     f32
	right_w    f32
	x          f32
	y          f32
	size       f32
	r          f32
	g          f32
	b          f32
	visible    bool
	name       TextBuf
	playing    bool
	check_a    bool
	check_b    bool
	text_empty TextBuf
	text_full  TextBuf
	text_focus TextBuf
	num_demo   f32
	sec_init   bool
}

pub fn ShowcaseState.new() ShowcaseState {
	mut st := ShowcaseState{
		selected: 3
		left_w:   240
		right_w:  300
		x:        12.5
		y:        -4
		size:     2.5
		r:        0.9
		g:        0.4
		b:        0.2
		visible:  true
		check_a:  true
		num_demo: 3.5
	}
	st.name.set('Light')
	st.text_full.set('Unsaved changes')
	st.text_focus.set('In focus')
	return st
}

const hier_names = ['#0', '#1', '#2', '#3', '#4', '#5', '#6', '#7', '#8', '#9', '#10', '#11']
const hier_comps = ['Sprite', 'Body', 'Wall', 'Sprite', 'Body', 'Wall', 'Sprite', 'Body', 'Wall', 'Sprite', 'Body', 'Wall']
const showcase_icons = [Icon.play, .pause, .step, .undo, .redo, .plus, .trash, .save, .folder, .chevron_right,
	.chevron_down, .move, .eye, .warning, .close, .check, .refresh, .copy]
const icon_labels = ['Play', 'Pause', 'Step', 'Undo', 'Redo', 'Add', 'Delete', 'Save', 'Folder', 'Right arrow',
	'Down arrow', 'Move', 'Eye', 'Warning', 'Close', 'Check', 'Refresh', 'Duplicate']
const role_names = ['caption', 'label', 'body', 'body_strong', 'title', 'heading', 'mono']
const showcase_roles = [TextRole.caption, .label, .body, .body_strong, .title, .heading, .mono]
const token_names = ['surface_0', 'surface_1', 'surface_2', 'surface_hover', 'border', 'border_strong', 'text_primary',
	'text_secondary', 'text_muted', 'accent', 'danger', 'warning']
const token_colors = [surface_0, surface_1, surface_2, surface_hover, border, border_strong, text_primary,
	text_secondary, text_muted, accent, danger, warning]

// Logical rectangle of the middle area reserved for the scene view; zero on the widgets page.
// The rectangle is read from the previous frame's layout (the layout is computed in end()).
pub fn showcase(mut c Context, mut st ShowcaseState, page ShowcasePage) Rect {
	if page == .editor {
		showcase_editor(mut c, mut st)
		return c.prev_rect(c.id('scene')) or { Rect{} }
	}
	showcase_widgets(mut c, mut st)
	return Rect{}
}

fn showcase_editor(mut c Context, mut st ShowcaseState) {
	c.toolbar_begin()
	if c.icon_button('Play', .play, st.playing) {
		st.playing = true
	}
	c.tooltip('Play')
	if c.icon_button('Pause', .pause, !st.playing) {
		st.playing = false
	}
	c.icon_button('Step', .step, false)
	c.icon_button('Undo', .undo, false)
	c.icon_button('Redo', .redo, false)
	c.spacer()
	c.text('scene.vscene •', .body_strong, text_primary)
	c.spacer()
	c.button('Open', .secondary)
	c.button('Save', .primary)
	c.toolbar_end()

	c.open('body', Box{
		dir:    .row
		width:  grow()
		height: grow()
	})
	c.open('hier', Box{
		dir:    .column
		width:  fixed(st.left_w)
		height: grow()
		bg:     surface_1
	})
	c.open('hier_head', Box{
		dir:         .row
		width:       grow()
		height:      fixed(toolbar_h)
		padding:     pad_xy(space_3, 0)
		gap:         space_1
		align_cross: .center
	})
	c.text('Hierarchy', .body_strong, text_primary)
	c.spacer()
	c.icon_button('Add', .plus, false)
	c.close()
	hl := c.virtual_list_begin('hier_list', hier_names.len, row_h, Box{
		dir:    .column
		width:  grow()
		height: grow()
	})
	for k in hl.first .. hl.first + hl.count {
		it := c.list_row_begin(hier_names[k], st.selected == k)
		if it.clicked {
			st.selected = k
		}
		c.swatch(10, if k == st.selected { rgba(u8(st.r * 255), u8(st.g * 255), u8(st.b * 255), 255) } else { text_secondary }, if k % 3 == 1 {
			5
		} else {
			2
		})
		c.text(hier_names[k], .body, text_primary)
		c.spacer()
		c.text(hier_comps[k], .caption, text_muted)
		c.list_row_end()
	}
	c.virtual_list_end()
	c.close()
	c.splitter('split_l', mut &st.left_w, 160, 420, true)

	c.open('scene', Box{
		width:  grow()
		height: grow()
	})
	c.close()

	c.splitter('split_r', mut &st.right_w, 240, 420, false)
	c.open('inspector', Box{
		dir:     .column
		width:   fixed(st.right_w)
		height:  grow()
		padding: pad_all(space_3)
		gap:     space_2
		bg:      surface_1
	})
	c.text(hier_names[st.selected], .title, text_primary)
	if c.section_ex('sec_transform', 'Transform', SectionOpts{}).open {
		prop_num(mut c, 'x', mut &st.x, 'm', 2, 0.1, -100, 100)
		prop_num(mut c, 'y', mut &st.y, 'm', 2, 0.1, -100, 100)
	}
	if c.section_ex('sec_sprite', 'Sprite', SectionOpts{}).open {
		prop_num(mut c, 'size', mut &st.size, 'm', 2, 0.1, 0.1, 50)
		prop_num(mut c, 'r', mut &st.r, '', 2, 0.01, 0, 1)
		prop_num(mut c, 'g', mut &st.g, '', 2, 0.01, 0, 1)
		prop_num(mut c, 'b', mut &st.b, '', 2, 0.01, 0, 1)
		c.checkbox('visible', mut &st.visible)
	}
	// Separated from the section by space_4: box gap space_2 + top padding space_2.
	c.open('add_row', Box{
		width:   grow()
		height:  fit()
		padding: pad_xy(0, space_2)
	})
	if c.menu_button_ex('add_component', 'Add component', grow(), Icon.plus) {
		c.menu_item('Collider')
		c.menu_item('Body')
		c.menu_item('Label')
		c.menu_end()
	}
	c.close()
	fill_v(mut c)
	c.close()
	c.close()

	c.statusbar_begin()
	c.statusbar_text('tick 1204 · 12 entities · paused · 120 fps')
	c.statusbar_end()
}

// Property row: label column and a number field with a given number of decimals.
fn prop_num(mut c Context, label string, mut value &f32, unit string, decimals int, step f32, min f32, max f32) {
	c.property_row_begin(label)
	c.number_field(label, mut value, unit, decimals, step, min, max)
	c.property_row_end()
}

// Fills the remaining vertical space: pushes the following items to the bottom edge.
fn fill_v(mut c Context) {
	c.open('fill_v', Box{
		width:  grow()
		height: grow()
	})
	c.close()
}

fn showcase_widgets(mut c Context, mut st ShowcaseState) {
	if !st.sec_init {
		st.sec_init = true
		h := c.touch(c.id('w_sec_b'))
		if h >= 0 {
			c.states[h].set_flag(off_collapsed, true)
		}
	}
	// If nothing has focus, the focus goes to the focus sample so the focus state is visible on the page.
	if c.focused_id() == 0 {
		c.focus = c.id('w_tf_focus')
	}
	c.open('wpage', Box{
		dir:     .row
		width:   grow()
		height:  grow()
		padding: pad_all(space_4)
		gap:     space_6
	})
	showcase_col1(mut c, mut st)
	showcase_col2(mut c, mut st)
	showcase_col3(mut c)
	c.close()
}

fn showcase_col1(mut c Context, mut st ShowcaseState) {
	c.open('wc1', Box{
		dir:    .column
		width:  grow()
		height: fit()
		gap:    space_3
	})
	c.text('Button', .title, text_primary)
	c.open('w_btn_row', Box{
		dir:    .row
		width:  fit()
		height: fit()
		gap:    space_2
	})
	c.button('Primary', .primary)
	c.button('Secondary', .secondary)
	c.button('Ghost', .ghost)
	c.close()
	c.open('w_btn_dis', Box{
		dir:    .row
		width:  fit()
		height: fit()
		gap:    space_2
	})
	c.push_id(1)
	c.button_ex('Primary', .primary, false)
	c.button_ex('Secondary', .secondary, false)
	c.button_ex('Ghost', .ghost, false)
	c.pop_id()
	c.close()
	c.text('Icon button', .title, text_primary)
	for half in 0 .. 2 {
		c.push_id(half)
		c.open('w_icon_row', Box{
			dir:    .row
			width:  fit()
			height: fit()
			gap:    space_1
		})
		for k in 0 .. 8 {
			i := half * 8 + k
			c.icon_button(icon_labels[i], showcase_icons[i], i == 0)
		}
		c.close()
		c.pop_id()
	}
	c.text('Checkbox', .title, text_primary)
	c.checkbox('On', mut &st.check_a)
	c.checkbox('Off', mut &st.check_b)
	c.text('Text field', .title, text_primary)
	c.text('Empty', .caption, text_muted)
	c.text_field('w_tf_bos', mut st.text_empty, 220)
	c.text('Filled', .caption, text_muted)
	c.text_field('w_tf_filled', mut st.text_full, 220)
	c.text('Focused', .caption, text_muted)
	c.text_field('w_tf_focus', mut st.text_focus, 220)
	c.close()
}

fn showcase_col2(mut c Context, mut st ShowcaseState) {
	c.open('wc2', Box{
		dir:    .column
		width:  grow()
		height: fit()
		gap:    space_3
	})
	c.text('Section', .title, text_primary)
	if c.section('w_sec_a', 'Open section') {
		c.text('Section content is visible.', .body, text_secondary)
	}
	if c.section('w_sec_b', 'Closed section') {
		c.text('This content starts closed.', .body, text_secondary)
	}
	c.text('List row', .title, text_primary)
	c.list_row('w_row_n', 'Normal row', false)
	c.list_row('w_row_s', 'Selected row', true)
	c.separator()
	c.text('Number field', .title, text_primary)
	c.number_field('w_num', mut &st.num_demo, '', 1, 0.1, 0, 10)
	c.text('Dropdown menu', .title, text_primary)
	if c.menu_button('w_menu', 'Menu') {
		c.menu_item('First')
		c.menu_item('Second')
		c.menu_end()
	}
	c.close()
}

fn showcase_col3(mut c Context) {
	c.open('wc3', Box{
		dir:    .column
		width:  grow()
		height: fit()
		gap:    space_3
	})
	c.text('Typography', .title, text_primary)
	for i, role in showcase_roles {
		c.text(role_names[i], .caption, text_muted)
		c.text('Unsaved changes — Işık, Ğ, Ş, İ', role, text_primary)
	}
	c.text("Color tokens", .title, text_primary)
	for r in 0 .. 3 {
		c.push_id(r)
		c.open('sw_row', Box{
			dir:    .row
			width:  fit()
			height: fit()
			gap:    space_3
		})
		for k in 0 .. 4 {
			i := r * 4 + k
			c.open(token_names[i], Box{
				dir:    .column
				width:  fixed(96)
				height: fit()
				gap:    space_1
			})
			c.leaf(.plain, Box{
				width:    fixed(96)
				height:   fixed(28)
				bg:       token_colors[i]
				border:   border_strong
				border_w: 1
				radius:   radius_control
			})
			c.text(token_names[i], .caption, text_secondary)
			c.close()
		}
		c.close()
		c.pop_id()
	}
	c.close()
}
