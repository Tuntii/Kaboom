module main

import ecs
import editor
import protocol
import ui

// Editor scenario (--select N, --open-menu, --dirty-strip, --bad-value): synthetic mouse and keyboard input to the UI
// (the script_mouse pattern in gallery). Each click takes three frames (hover, press, release); the target position is found
// from the previous frame's layout. The editor's internal state is not touched: selection happens through a scene click.

// One click is three frames: hover, press, release (same as the sceneview and inspector tests).
const script_click_frames = 3
// The scenario waits in the first frames: the first frame loads the scene, the second frame provides the layout.
const script_warm_frames = 2
// One frame after the last step: the drawing of the last change.
const script_settle_frames = 2
// Waits until the dropdown menu opening (ui.motion_ms) has finished: the screenshot does not show a faded menu.
const script_menu_settle_ms = f64(200)

enum EditorStepKind {
	select_row // scene point of the entity on row N (Transform order)
	click      // labeled button (last_rect)
	field      // Sprite.r number box
	add_menu   // Add component button (within the inspector)
	settle     // time-based wait: lets the menu opening animation finish
	type_text  // text input (one frame)
	enter      // Enter key (one frame)
	proto_item // nth item of the Protocol menu (protocol_item_rect)
}

struct EditorStep {
	kind  EditorStepKind
	n     int
	label string
	text  string
}

struct EditorScript {
mut:
	steps []EditorStep
	cur   int
	sub   int // which frame of the click: 0 hover, 1 press, 2 release
	warm  int
	mx    f32 = -1 // last target (the text and Enter are written at this point)
	my    f32 = -1
	t0    f64 = -1 // time (ms) when the settle step started; -1: not started yet
}

// The scenario is set up: the selection (--select, or 0 for --open-menu/--bad-value), then the requested actions.
fn editor_script_from(o EditorOpts) EditorScript {
	mut steps := []EditorStep{}
	sel := if o.select >= 0 {
		o.select
	} else if o.open_menu || o.bad_value {
		0
	} else {
		-1
	}
	if sel >= 0 {
		steps << EditorStep{
			kind: .select_row
			n:    sel
		}
	}
	if o.dirty_strip {
		// A new entity makes it dirty; Open brings up the unsaved changes strip.
		steps << EditorStep{
			kind:  .click
			label: 'Add'
		}
		steps << EditorStep{
			kind:  .click
			label: 'Open'
		}
	}
	if o.open_menu {
		steps << EditorStep{
			kind: .add_menu
		}
		steps << EditorStep{
			kind: .settle
		}
	}
	if o.open_protocol || o.open_reference || o.open_record {
		steps << EditorStep{
			kind:  .click
			label: 'protocol_menu'
		}
		steps << EditorStep{
			kind: .settle
		}
	}
	if o.open_record {
		// Stop recording… (5th item: index 4); the path prompt opens.
		steps << EditorStep{
			kind: .proto_item
			n:    4
		}
		steps << EditorStep{
			kind: .settle
		}
	}
	if o.open_reference {
		// Command reference is the last item of the menu.
		steps << EditorStep{
			kind: .proto_item
			n:    7
		}
		steps << EditorStep{
			kind: .settle
		}
	}
	if o.bad_value {
		steps << EditorStep{
			kind: .field
		}
		steps << EditorStep{
			kind: .type_text
			text: '2'
		}
		steps << EditorStep{
			kind: .enter
		}
	}
	return EditorScript{
		steps: steps
	}
}

// Total frame count the scenario needs (waits, steps, layout margin).
fn (s &EditorScript) frames_needed() int {
	mut n := script_warm_frames + script_settle_frames
	for st in s.steps {
		n += if st.kind == .type_text || st.kind == .enter { 1 } else { script_click_frames }
	}
	return n
}

fn (s &EditorScript) active() bool {
	return s.steps.len > 0
}

// Is the scenario still producing input (a wait or a step remains)? After it finishes, the caller gets real window input back.
fn (s &EditorScript) running() bool {
	return s.active() && (s.warm < script_warm_frames || s.cur < s.steps.len)
}

// Input for this frame. When the steps are done, or while waiting, the mouse is outside.
fn (mut s EditorScript) input(c &ui.Context, ed &editor.Editor, srv &protocol.Server, fr editor.EditorFrame, now f64) ui.Input {
	mut inp := ui.Input{
		mouse_x: -1
		mouse_y: -1
		time_ms: now
	}
	if s.warm < script_warm_frames {
		s.warm++
		return inp
	}
	if s.cur >= s.steps.len {
		return inp
	}
	st := s.steps[s.cur]
	match st.kind {
		.settle {
			if s.t0 < 0 {
				s.t0 = now
			}
			if now - s.t0 >= script_menu_settle_ms {
				s.advance_step()
			}
		}
		.type_text {
			for i, ch in st.text {
				inp.chars[i] = u32(ch)
			}
			inp.char_count = st.text.len
			s.advance_step()
		}
		.enter {
			inp.keys[0] = .enter
			inp.key_count = 1
			s.advance_step()
		}
		else {
			if s.sub == 0 {
				// The target is resolved only in the first frame: later frames press the same point.
				ok, mx, my := s.target(c, ed, srv, fr, st)
				if !ok && st.kind == .select_row {
					// A screenshot silently taken with nothing selected would be false evidence: fail and exit.
					eprintln('vcore: --select ${st.n}: no row (${srv.world().store(ecs.transform_id).len()} entities in the scene)')
					exit(1)
				}
				s.mx = mx
				s.my = my
			}
			inp.mouse_x = s.mx
			inp.mouse_y = s.my
			if s.sub == 1 {
				inp.down[0] = true
				inp.pressed[0] = true
			} else if s.sub == 2 {
				inp.released[0] = true
			}
			s.sub++
			if s.sub == script_click_frames {
				s.advance_step()
			}
		}
	}
	return inp
}

fn (mut s EditorScript) advance_step() {
	s.cur++
	s.sub = 0
}

// Target point; if not found, ok is false and (-1, -1): the mouse stays outside (except for --select, the step is
// wasted).
fn (s &EditorScript) target(c &ui.Context, ed &editor.Editor, srv &protocol.Server, fr editor.EditorFrame, st EditorStep) (bool, f32, f32) {
	match st.kind {
		.select_row {
			ok, x, y := row_world(srv, st.n)
			if !ok {
				return false, f32(-1), f32(-1)
			}
			cam := editor.EditorCamera{
				cx:     fr.cam_cx
				cy:     fr.cam_cy
				view_h: fr.cam_view_h
			}
			sx, sy := cam.world_to_screen(fr.scene, x, y)
			return true, sx, sy
		}
		.field {
			comp := ecs.sprite_id
			cs := srv.registry().component(comp) or { return false, f32(-1), f32(-1) }
			fi := cs.field_index('r') or { return false, f32(-1), f32(-1) }
			r := ed.field_rect(c, comp, fi) or { return false, f32(-1), f32(-1) }
			return true, r.x + r.w / 2, r.y + r.h / 2
		}
		.add_menu {
			r := ed.add_component_rect(c) or { return false, f32(-1), f32(-1) }
			return true, r.x + r.w / 2, r.y + r.h / 2
		}
		.proto_item {
			r := ed.protocol_item_rect(st.n) or { return false, f32(-1), f32(-1) }
			return true, r.x + r.w / 2, r.y + r.h / 2
		}
		else {
			r := c.last_rect(st.label) or { return false, f32(-1), f32(-1) }
			return true, r.x + r.w / 2, r.y + r.h / 2
		}
	}
}

// World position (x, y) of the Transform row; ok is false if there is no row. Read-only.
fn row_world(srv &protocol.Server, n int) (bool, f32, f32) {
	tf := srv.world().store(ecs.transform_id)
	if n < 0 || u32(n) >= tf.len() {
		return false, 0, 0
	}
	cs := srv.registry().component(ecs.transform_id) or { return false, 0, 0 }
	fx := cs.field_index('x') or { return false, 0, 0 }
	fy := cs.field_index('y') or { return false, 0, 0 }
	xs := tf.column_f32(fx)
	ys := tf.column_f32(fy)
	return true, unsafe { xs[n] }, unsafe { ys[n] }
}
