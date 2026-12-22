module main

import os
import image
import time

// vcore editor: three Transform+Sprite entities and one component.set arrive on stdin, and 5 frames are drawn in a hidden window.
// The pixel at the center of the scene area must be the red sprite, and the second entity (green) must have shifted left by the agent change;
// the status bar must have text pixels. Without GL the process exits with code 3 and the test is skipped.

fn edt_scene_pixel(pixels []u8, w int, x int, y int) []u8 {
	o := (y * w + x) * 4
	return pixels[o..o + 3]
}

fn test_editor_scenario_sprite_in_scene_area() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m4c5_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	// Red (0), green (1, later moved to x=-2) and blue (2) sprites; size 2 units ≈ 17 px.
	input := os.join_path(tmp, 'in.jsonl')
	os.write_file(input, [
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":2,"r":1,"g":0,"b":0}}}}',
		'{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":-3,"y":0},"Sprite":{"size":2,"r":0,"g":1,"b":0}}}}',
		'{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Transform":{"x":3,"y":0},"Sprite":{"size":2,"r":0,"g":0,"b":1}}}}',
		'{"jsonrpc":"2.0","id":4,"method":"component.set","params":{"entity":1,"component":"Transform","field":"x","value":-2}}',
	].join('\n') + '\n') or {
		panic(err)
	}
	shot_path := os.join_path(tmp, 'editor.png')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := os.execute('"${exe}" editor --hidden --width 640 --height 400 --scale 1 --frames 5 --screenshot-after-eof --screenshot "${shot_path}" < "${input}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output
	// Barrier: the screenshot is taken after stdin EOF; all four requests must have been answered (4 responses on stdout).
	assert run.output.count('"jsonrpc"') == 4, 'expected 4 responses: ${run.output}'

	png := os.read_bytes(shot_path) or { panic('could not read editor.png: ${err}') }
	w, h, px := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert w == 640 && h == 400, 'PNG size ${w}x${h}'
	// Scene area: x 244..336 (center 290), y 41..376 (center 208). Camera 0,0, view height 40: 8.375 px/unit.
	c := edt_scene_pixel(px, w, 290, 208)
	assert c[0] > 200 && c[1] < 40 && c[2] < 40, 'scene center must be red: ${c}'
	// Blue sprite at x=3: center 315 px.
	b := edt_scene_pixel(px, w, 315, 208)
	assert b[2] > 200 && b[0] < 40 && b[1] < 40, 'blue sprite must be at x=3: ${b}'
	// Green sprite is at x=-2 after the agent change (center 273 px); its old position (x=-3, center 265 px) is now empty: the pixel at 258 px is not green.
	g := edt_scene_pixel(px, w, 273, 208)
	assert g[1] > 200 && g[0] < 40 && g[2] < 40, 'green sprite must be at x=-2 after the agent set: ${g}'
	old := edt_scene_pixel(px, w, 258, 208)
	assert !(old[1] > 200 && old[0] < 40), 'green sprite must not stay at its old position: ${old}'
	// Left panel is not red.
	side := edt_scene_pixel(px, w, 100, 208)
	assert !(side[0] > 200 && side[1] < 40), 'left panel must not be red: ${side}'
	// Status bar: text pixels (bright) exist and stand out from the surface background.
	mut text_px := 0
	for y in h - 20 .. h - 4 {
		for x in 4 .. 200 {
			p := edt_scene_pixel(px, w, x, y)
			if p[0] > 90 || p[1] > 90 || p[2] > 90 {
				text_px++
			}
		}
	}
	assert text_px > 20, 'no text pixels in the status bar: ${text_px}'
}

// --select N: if there is no row in the scene, it errors and exits with 1 (it does not produce a screenshot without a selection).
fn test_editor_select_missing_row_exits_1() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m4c10_sel_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	input := os.join_path(tmp, 'in.jsonl')
	os.write_file(input, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":2}}}}\n') or {
		panic(err)
	}
	shot_path := os.join_path(tmp, 'sel.png')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}
	run := os.execute('"${exe}" editor --hidden --width 640 --height 400 --scale 1 --select 5 --screenshot "${shot_path}" < "${input}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 1, 'exit code must be 1: ${run.exit_code} ${run.output}'
	assert run.output.contains('no row'), run.output
	assert !os.exists(shot_path), 'no screenshot must be written on error'
}

// A process whose stdin stays open (the pipe is not closed) also takes a screenshot with --frames and exits: EOF is not required.
fn test_editor_screenshot_by_frames_with_open_stdin() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m4c10_open_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	shot_path := os.join_path(tmp, 'open.png')
	mut p := os.new_process(exe)
	p.set_args(['editor', '--hidden', '--width', '320', '--height', '200', '--scale', '1', '--frames', '3',
		'--screenshot', shot_path])
	p.set_redirect_stdio()
	p.run()
	// Stdin pipe is open; it is not closed. Time limit: if it is exceeded, the process is killed and the test fails.
	mut waited := 0
	for p.is_alive() && waited < 15000 {
		time.sleep(50 * time.millisecond)
		waited += 50
	}
	timed_out := p.is_alive()
	if timed_out {
		p.signal_kill()
	}
	p.wait()
	out := p.stdout_slurp() + p.stderr_slurp()
	if p.code == 3 && out.contains('no GL') {
		eprintln('skipped: no GL: ${out.trim_space()}')
		return
	}
	assert !timed_out, 'the process did not exit while stdin was open (a capture at the frame count was expected)'
	assert p.code == 0, out
	assert os.exists(shot_path), 'PNG must be written'
}

// G3: capture.screenshot in editor mode returns ok instead of 1013 and writes the editor view (scene + UI).
fn test_editor_capture_screenshot_request_ok() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m6c6_cap_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	cap_path := os.join_path(tmp, 'cap.png').replace('\\', '/')
	// The capture request is the last line: it may run before any frame has been drawn (empty list), but it must return
	// ok.
	input := os.join_path(tmp, 'in.jsonl')
	os.write_file(input, [
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":0,"y":0},"Sprite":{"size":2,"r":1,"g":0,"b":0}}}}',
		'{"jsonrpc":"2.0","id":2,"method":"capture.screenshot","params":{"path":"${cap_path}"}}',
	].join('\n') + '\n') or { panic(err) }
	shot_path := os.join_path(tmp, 'editor.png')
	run := os.execute('"${exe}" editor --hidden --width 640 --height 400 --scale 1 --frames 5 --screenshot-after-eof --screenshot "${shot_path}" < "${input}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output
	assert !run.output.contains('1013'), run.output
	assert run.output.contains('"width":640') && run.output.contains('"height":400'), run.output
	png := os.read_bytes(cap_path) or { panic('could not read cap.png: ${err}') }
	w, h, _ := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert w == 640 && h == 400, 'PNG size ${w}x${h}'
}
