module main

import os
import time
import image
import platform
import protocol
import render
import sim

#include "@VMODROOT/cmd_main/run_ctx.h"

fn C.vcore_run_set(p voidptr)
fn C.vcore_run_get() voidptr

// Usage: vcore run [--capacity N] [--width W] [--height H] [--hidden] [--paused].
struct RunOpts {
mut:
	capacity u32 = 100_000
	width    int = 1280
	height   int = 720
	hidden   bool
	paused   bool
	root     string
	// vcore play only; dir is empty for run.
	dir        string
	record     string
	frames     int
	screenshot string
}

// Window and drawing state. The screenshot hook reaches this structure through a C static pointer.
struct RunCtx {
mut:
	win   &platform.Window
	rend  &render.Renderer
	srv   &protocol.Server
	qf    render.QuadFields
	alpha f32
	fbo   render.Fbo // for screenshots; lazily set up on the first capture
	cam   render.Camera
}

fn parse_run_opts(args []string) RunOpts {
	mut o := RunOpts{}
	mut i := 0
	for i < args.len {
		if args[i] == '--hidden' {
			o.hidden = true
			i++
			continue
		}
		if args[i] == '--paused' {
			o.paused = true
			i++
			continue
		}
		if args[i] == '--root' && i + 1 < args.len {
			o.root = args[i + 1]
			i += 2
			continue
		}
		if i + 1 >= args.len {
			usage()
		}
		n := args[i + 1].parse_int(10, 32) or { usage() }
		if n <= 0 {
			usage()
		}
		match args[i] {
			'--capacity' { o.capacity = u32(n) }
			'--width' { o.width = int(n) }
			'--height' { o.height = int(n) }
			else { usage() }
		}
		i += 2
	}
	return o
}

// If the window or GL could not be set up: a single-line error and exit code 3.
@[noreturn]
fn gl_fail(err IError) {
	eprintln('no GL: ${err}')
	exit(3)
}

// Thread that reads stdin: writes lines to the channel and closes the channel at EOF. It does not touch GL.
fn read_stdin(ch chan string) {
	for {
		line := os.get_raw_line()
		if line.len == 0 {
			break
		}
		ch <- line
	}
	ch.close()
}

// Drains the channel without blocking; each response is written immediately. Returns true if EOF was seen.
// Requests carry the agent source (srv.handle); the editor uses the same channel too.
fn drain_agent(ch chan string, mut srv protocol.Server) bool {
	for {
		mut line := ''
		st := ch.try_pop(mut line)
		if st == .closed {
			return true
		}
		if st != .success {
			return false
		}
		if resp := srv.handle(line) {
			println(resp)
			flush_stdout()
		}
		// The response does not hold a reference to the line; the line is freed on every request.
		unsafe { line.free() }
	}
	// V requires a return after the infinite loop; this line is never reached.
	return false
}

// Screenshot: redraws the current frame, reads it, and writes it as PNG. Runs outside the tick.
fn capture_frame(path string) !(int, int) {
	mut c := unsafe { &RunCtx(C.vcore_run_get()) }
	w, h := c.win.size()
	if w <= 0 || h <= 0 {
		return error('window size is zero')
	}
	mut out := c.rend.payload()
	// The screenshot shows the current tick: alpha 1.0 (same position as entity.get).
	n, _ := render.prepare(c.srv.world(), c.qf, 1.0, mut out)
	// Drawn to the FBO instead of the back buffer: the frame shown on screen is not affected by this capture.
	c.fbo.resize(w, h)!
	c.fbo.bind()
	c.rend.draw(c.cam, w, h, n)
	render.finish()
	mut px := []u8{len: w * h * 4}
	defer {
		unsafe { px.free() }
	}
	// The FBO read gives the same row order as the back buffer (bottom-left origin); the flip is done by flip_y in write_png.
	render.read_pixels(0, 0, w, h, render.gl_rgba, render.gl_unsigned_byte, px.data)
	render.unbind_fbo()
	render.make_opaque(mut px)
	image.write_png(path, w, h, px, true)!
	return w, h
}

fn run_window(args []string) {
	code := host_window(parse_run_opts(args))
	if code != 0 {
		exit(code)
	}
}

// Windowed loop of run and play: stdin is read on a separate thread, and GL runs on the main thread. Returns the exit code.
fn host_window(o RunOpts) int {
	platform.begin_timer_period()
	defer {
		platform.end_timer_period()
	}
	play := o.dir != ''
	mut srv := protocol.Server.new(sim.Config{ capacity: o.capacity }) or {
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
	// Preload runs before the window exists: its errors show without a GL context.
	mut box := Box{}
	mut title := 'V-Core'
	if play {
		preload(mut srv, o.dir) or {
			eprintln('vcore: ${err}')
			return 1
		}
		if o.record != '' {
			_ = play_request(mut srv, '{"jsonrpc":"2.0","id":1,"method":"record.start"}') or {
				eprintln('vcore: ${err}')
				return 1
			}
		}
		box = scene_box(srv.world(), srv.registry())
		title = 'Kaboom — ${folder_name(o.dir)}'
	}
	mut win := platform.Window.new(platform.WindowConfig{
		title:   title
		width:   o.width
		height:  o.height
		visible:   !o.hidden
		dpi_aware: false // --width/--height stay framebuffer pixels; screenshot sizes are deterministic
	}) or { gl_fail(err) }
	defer {
		win.close()
	}
	render.load_gl() or { gl_fail(err) }
	// Only a window or load_gl failure is "no GL" (exit 3); setup errors are generic (exit 1).
	qf := render.resolve_quad_fields(srv.registry()) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	mut rend := render.Renderer.new(o.capacity) or {
		eprintln('vcore: ${err}')
		exit(1)
	}
	defer {
		rend.close()
	}
	mut ctx := RunCtx{
		win:   &win
		rend:  &rend
		srv:   &srv
		qf:    qf
		alpha: 1.0
	}
	C.vcore_run_set(voidptr(&ctx))
	defer {
		ctx.fbo.close()
	}
	srv.set_capture(capture_frame)
	if o.paused {
		// A notification (no id) produces no response; the pause goes through the protocol's own path.
		_ = srv.handle('{"jsonrpc":"2.0","method":"sim.pause"}')
	}

	ch := chan string{cap: 1024}
	spawn read_stdin(ch)

	mut last := platform.now_ns()
	mut acc := u64(0)
	mut eof := false
	mut last_note := u64(0)
	mut keys := PlayKeys.new()
	mut log := PlayLog{}
	mut last_log := u64(0)
	// Made once: a closure allocates. key_held reads only the keyboard, so the copy of win is enough.
	held := fn [win] (vk int) bool {
		return win.key_held(vk)
	}
	mut frame := 0
	mut code := 0
	if play {
		// A capture.screenshot request in the first pass already sees the framed camera.
		ww, wh := win.size()
		ctx.cam = frame_camera(box, ww, wh)
	}
	for {
		if drain_agent(ch, mut srv) {
			eof = true
		}
		// Scripts loaded from files are reloaded if they changed (at most every 250 ms).
		reloaded := srv.poll_scripts(i64(platform.now_ns()))
		if play && reloaded > 0 {
			report := log.reload_report(&srv, reloaded)
			eprint(report)
			unsafe { report.free() }
		} else if reloaded > 0 {
			// stderr: stdout is reserved for protocol responses; details are in script.list (hash, compile_errors).
			// A pending 1008/1017 retry is counted on every poll: do not flood stderr (report at most every 5 s).
			t := platform.now_ns()
			if last_note == 0 || t - last_note >= 5_000_000_000 {
				last_note = t
				msg := 'vcore: ${reloaded} script(s) reloaded (or attempted); details in script.list'
				eprintln(msg)
				unsafe { msg.free() }
			}
		}
		if !win.poll() {
			break
		}
		// input() consumes the frame's events; nothing else reads them here.
		focused := play && win.input().focused
		now := platform.now_ns()
		acc += now - last
		last = now
		steps, rem := sim.steps_for(acc, sim.step_ns, 8)
		if play && steps > 0 && !srv.paused() {
			// Pushed right before advance: a protocol request assumes an empty queue, and would flush a waiting key command as its own.
			keys.send(mut srv, input_mask(focused, held))
		}
		srv.advance(steps)
		acc = rem
		// A paused frame shows the current tick.
		ctx.alpha = if srv.paused() { f32(1.0) } else { f32(rem) / f32(sim.step_ns) }
		mut out := rend.payload()
		n, _ := render.prepare(srv.world(), qf, ctx.alpha, mut out)
		ww, wh := win.size()
		if play {
			ctx.cam = frame_camera(box, ww, wh)
		}
		rend.draw(ctx.cam, ww, wh, n)
		win.swap()
		if play && now - last_log >= play_log_ns {
			last_log = now
			log.poll(&srv)
		}
		frame++
		// --frames N ends after N frames; --screenshot captures that frame (the first one without --frames).
		if (o.frames > 0 && frame >= o.frames) || (o.frames == 0 && o.screenshot != '') {
			if o.screenshot != '' {
				_, _ := capture_frame(o.screenshot) or {
					eprintln('vcore: screenshot: ${err}')
					code = 1
					0, 0
				}
			}
			break
		}
		if o.hidden && eof && o.frames == 0 && o.screenshot == '' {
			break
		}
		// Swap does not block without driver sync; without a short sleep the loop burns a full core.
		time.sleep(time.millisecond)
	}
	if play {
		log.poll(&srv)
		if o.record != '' && !stop_recording(mut srv, o.record) {
			code = 1
		}
	}
	return code
}
