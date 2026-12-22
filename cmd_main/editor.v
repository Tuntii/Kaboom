module main

import editor
import math
import image
import platform
import protocol
import render
import sim
import time
import ui

// Editor window: `vcore editor [scene] [--width W --height H --scale S --hidden --frames N --screenshot PATH [--screenshot-after-eof]]`.
// The logic lives in the editor/ module; here there is only the window, GL drawing, and the stdin channel.
const editor_nodes = u32(4096)
const editor_cmds = u32(16384)

// Context of the screenshot hook (like RunCtx in run.v, via a C static pointer). The hook can also be called mid-frame:
// the UI list of the previous frame (last_n commands) is redrawn with that frame's camera view.
struct EdCapCtx {
mut:
	win   &platform.Window
	rend  &render.Renderer
	ur    &render.UiRenderer
	srv   &protocol.Server
	list  &ui.DrawList
	fbo   render.Fbo
	qf    render.QuadFields
	fr    editor.EditorFrame
	last_n u32
	scale f32
}

// editor mode capture.screenshot: the editor's view (scene + UI), the same drawing path as --screenshot.
fn capture_editor(path string) !(int, int) {
	mut c := unsafe { &EdCapCtx(C.vcore_run_get()) }
	fw, fh := c.win.size()
	if fw <= 0 || fh <= 0 {
		return error('window size is zero')
	}
	mut out := c.rend.payload()
	n, _ := render.prepare(c.srv.world(), c.qf, 1.0, mut out)
	c.fbo.resize(fw, fh)!
	c.fbo.bind()
	keep := c.list.len()
	c.list.set_len(c.last_n)
	cam := render.Camera{
		cx:     c.fr.cam_cx
		cy:     c.fr.cam_cy
		view_h: c.fr.cam_view_h
	}
	draw_frame(mut c.rend, mut c.ur, c.fr.scene, cam, c.list, fw, fh, c.scale, n)
	c.list.set_len(keep)
	render.finish()
	mut px := []u8{len: fw * fh * 4}
	defer {
		unsafe { px.free() }
	}
	render.read_pixels(0, 0, fw, fh, render.gl_rgba, render.gl_unsigned_byte, px.data)
	render.unbind_fbo()
	render.make_opaque(mut px)
	image.write_png(path, fw, fh, px, true)!
	return fw, fh
}

struct EditorOpts {
mut:
	scene      string
	width      int = 1280
	height     int = 720
	scale      f32
	hidden     bool
	frames     int = 3
	screenshot string
	// Take the screenshot after stdin EOF and an emptied agent channel (for agent tests that send requests).
	screenshot_after_eof bool
	// Scenario flags (editor_script.v): synthetic input to the UI; does not touch the editor's internal state.
	select      int = -1 // select the entity on row N (clicked in the scene)
	open_menu   bool     // open the Add component menu
	dirty_strip bool     // make the scene dirty, then Open: the unsaved changes strip
	open_protocol  bool  // open the Protocol menu (visual gate)
	open_reference bool  // open the Command reference overlay (visual gate)
	open_record    bool  // open the path prompt for Stop recording… (visual gate)
	bad_value   bool     // write an out-of-range value to the Sprite.r field (error row)
	root        string   // --root: root path (empty: no restriction)
}

// For the scenario flags: a non-negative integer; otherwise a usage error.
fn parse_nonneg(s string) int {
	n := s.parse_int(10, 32) or { usage() }
	if n < 0 {
		usage()
	}
	return int(n)
}

fn parse_editor_opts(args []string) EditorOpts {
	mut o := EditorOpts{}
	mut i := 0
	for i < args.len {
		if args[i] == '--hidden' {
			o.hidden = true
			i++
			continue
		}
		if args[i] == '--screenshot-after-eof' {
			o.screenshot_after_eof = true
			i++
			continue
		}
		if args[i] == '--open-menu' || args[i] == '--dirty-strip' || args[i] == '--bad-value'
			|| args[i] == '--open-protocol' || args[i] == '--open-reference' || args[i] == '--open-record' {
			match args[i] {
				'--open-menu' { o.open_menu = true }
				'--open-protocol' { o.open_protocol = true }
				'--open-reference' { o.open_reference = true }
				'--open-record' { o.open_record = true }
				'--dirty-strip' { o.dirty_strip = true }
				else { o.bad_value = true }
			}
			i++
			continue
		}
		if !args[i].starts_with('--') {
			if o.scene != '' {
				usage()
			}
			o.scene = args[i]
			i++
			continue
		}
		if i + 1 >= args.len {
			usage()
		}
		v := args[i + 1]
		match args[i] {
			'--width' { o.width = parse_positive(v) }
			'--height' { o.height = parse_positive(v) }
			'--frames' { o.frames = parse_positive(v) }
			'--select' { o.select = parse_nonneg(v) }
			'--scale' {
				s := v.f32()
				if s <= 0 {
					usage()
				}
				o.scale = s
			}
			'--screenshot' { o.screenshot = v }
			'--root' { o.root = v }
			else { usage() }
		}
		i += 2
	}
	if editor_opts_invalid(o) {
		usage()
	}
	return o
}

// Is the flag combination invalid? --screenshot-after-eof without a screenshot path would be a silent no-op.
fn editor_opts_invalid(o EditorOpts) bool {
	return o.screenshot_after_eof && o.screenshot == ''
}

fn run_editor(args []string) {
	platform.begin_timer_period()
	defer {
		platform.end_timer_period()
	}
	mut o := parse_editor_opts(args)
	mut script := editor_script_from(o)
	if script.active() && script.frames_needed() > o.frames {
		o.frames = script.frames_needed()
	}
	phys_w := if o.scale > 0 { int(math.round(f64(o.width) * f64(o.scale))) } else { o.width }
	phys_h := if o.scale > 0 { int(math.round(f64(o.height) * f64(o.scale))) } else { o.height }
	cfg := sim.Config{}
	mut srv := protocol.Server.new(cfg) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	defer {
		srv.close()
	}
	srv.set_root(o.root) or {
		eprintln('vcore: ${err}')
		exit(2)
	}
	mut win := platform.Window.new(platform.WindowConfig{
		title:     'vcore editor'
		width:     phys_w
		height:    phys_h
		visible:   !o.hidden
		dpi_aware: o.scale == 0
	}) or { gl_fail(err) }
	defer {
		win.close()
	}
	render.load_gl() or { gl_fail(err) }
	scale := if o.scale > 0 { o.scale } else { win.dpi_scale() }
	atlas := ui.Atlas.build(scale) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	mut ctx := ui.Context.new(&atlas, editor_nodes, editor_cmds) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	mut ur := render.UiRenderer.new(editor_cmds) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	defer {
		ur.close()
	}
	ur.upload_atlas(atlas.width(), atlas.height(), atlas.pixels())
	qf := render.resolve_quad_fields(srv.registry()) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	mut rend := render.Renderer.new(cfg.capacity) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	defer {
		rend.close()
	}
	mut ed := editor.Editor.new(o.scene)
	mut fbo := render.Fbo{}
	defer {
		fbo.close()
	}

	// Empty list for a request that arrives before the first frame (only the scene is drawn).
	mut blank := ui.DrawList.new(1)
	mut capctx := EdCapCtx{
		win:   &win
		rend:  &rend
		ur:    &ur
		srv:   &srv
		list:  &blank
		qf:    qf
		scale: scale
	}
	C.vcore_run_set(voidptr(&capctx))
	defer {
		capctx.fbo.close()
	}
	srv.set_capture(capture_editor)

	ch := chan string{cap: 1024}
	spawn read_stdin(ch)

	mut last := platform.now_ns()
	mut acc := u64(0)
	mut eof := false
	mut frame := 0
	mut restored := false // minimized window: at most one restore per close request
	mut prev := editor.EditorFrame{} // previous frame's layout (for scenario targets)
	for {
		if drain_agent(ch, mut srv) {
			eof = true
		}
		// Scripts loaded from files are reloaded if they changed (at most every 250 ms).
		_ = srv.poll_scripts(i64(platform.now_ns()))
		if !win.poll() {
			// WM_QUIT always exits; WM_CLOSE does not close the window: the request goes to the editor (the strip, if dirty).
			if win.quit_requested() {
				break
			}
			win.clear_close()
			ed.request_close()
			restored = false
		}
		fw, fh := win.size()
		if fw <= 0 || fh <= 0 {
			// Frames are not drawn while minimized: the close is handled here; the window is restored if the strip is needed.
			ed.poll_close(mut srv)
			if ed.should_close() {
				break
			}
			if !restored && ed.confirm_pending() && win.minimized() {
				win.restore()
				restored = true
			}
			time.sleep(time.millisecond)
			continue
		}
		now := platform.now_ns()
		acc += now - last
		last = now
		steps, rem := sim.steps_for(acc, sim.step_ns, 8)
		srv.advance(steps)
		acc = rem
		alpha := if srv.paused() { f32(1.0) } else { f32(rem) / f32(sim.step_ns) }

		// When the scenario ends (or if there is none), the real window input comes back.
		inp := if script.running() {
			script.input(&ctx, &ed, &srv, prev, f64(now) / 1e6)
		} else {
			to_ui_input(win.input(), scale, f64(now) / 1e6)
		}
		ctx.begin(inp, f32(fw) / scale, f32(fh) / scale, scale)
		fr := ed.frame(mut ctx, mut srv)
		prev = fr
		list := ctx.end()
		capctx.list = list
		capctx.last_n = list.len()
		capctx.fr = fr
		mut out := rend.payload()
		n, _ := render.prepare(srv.world(), qf, alpha, mut out)
		cam := render.Camera{
			cx:     fr.cam_cx
			cy:     fr.cam_cy
			view_h: fr.cam_view_h
		}

		// The screenshot is taken at the frame count (independent of stdin). With --screenshot-after-eof, it first waits for stdin EOF
		// and an emptied channel: at that point all requests have been processed and their responses written.
		if o.screenshot != '' && frame + 1 >= o.frames && !script.running() && (eof || !o.screenshot_after_eof) {
			// The screenshot draws the same frame into the FBO (same path as the gallery); the window closes immediately.
			fbo.resize(fw, fh) or {
				eprintln('vcore: ${err}')
				exit(1)
			}
			fbo.bind()
			draw_frame(mut rend, mut ur, fr.scene, cam, list, fw, fh, scale, n)
			render.finish()
			mut px := []u8{len: fw * fh * 4}
			defer {
				unsafe { px.free() }
			}
			render.read_pixels(0, 0, fw, fh, render.gl_rgba, render.gl_unsigned_byte, px.data)
			render.unbind_fbo()
			render.make_opaque(mut px)
			image.write_png(o.screenshot, fw, fh, px, true) or {
				eprintln('vcore: ${err}')
				exit(1)
			}
			return
		}
		draw_frame(mut rend, mut ur, fr.scene, cam, list, fw, fh, scale, n)
		win.set_cursor(cursor_for(fr.cursor))
		win.swap()
		frame++
		if ed.should_close() {
			break
		}
		// If a screenshot is pending, stdin EOF is not a reason to exit: it is captured when the frame count is reached.
		if o.hidden && eof && o.screenshot == '' {
			break
		}
		time.sleep(time.millisecond)
	}
}
