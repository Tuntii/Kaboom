module main

import os
import x.json2
import image

// End-to-end windowed scenario: the vcore run --hidden --paused binary is built, the scenario is fed from stdin,
// the screenshot is decoded as PNG and the center pixels of known entities are checked.
// Without GL the process exits with code 3; in that case the test is skipped.

fn render_pixel(pixels []u8, w int, x int, y int) []u8 {
	o := (y * w + x) * 4
	return pixels[o..o + 3]
}

fn assert_rgb_near(got []u8, want []u8, what string) {
	for c in 0 .. 3 {
		d := int(got[c]) - int(want[c])
		assert d >= -2 && d <= 2, '${what}: channel ${c} ${got} expected ${want}'
	}
}

fn test_render_scenario_screenshot() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m3_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	scenario := os.join_path(@VMODROOT, 'tests', 'scenarios', 'm3_screenshot.jsonl')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := os.execute('"${exe}" run --hidden --paused --width 320 --height 180 < "${scenario}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output

	mut by_id := map[int]map[string]json2.Any{}
	for line in run.output.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		m := json2.decode[json2.Any](line) or { panic('invalid JSON response: ${line}') }
		obj := m.as_map()
		id := (obj['id'] or { panic('no id: ${line}') }).int()
		by_id[id] = obj.clone()
	}
	assert by_id.len == 7, 'expected 7 responses, got ${by_id.len}: ${run.output}'

	// Step 5: screenshot dimensions.
	shot := by_id[5]['result'] or { panic('no screenshot result: ${run.output}') }.as_map()
	w := shot['width'] or { panic('no width') }.int()
	h := shot['height'] or { panic('no height') }.int()
	assert w == 320, 'width=${w}'
	assert h == 180, 'height=${h}'

	// Step 6: an unwritable path gives an I/O error.
	err6 := by_id[6]['error'] or { panic('a broken path should have returned an error') }.as_map()
	assert err6['code'] or { panic('') }.int() == 1010

	// Decode the PNG; pixel position formula: camera view_h 220, cx = cy = 0.
	png := os.read_bytes(os.join_path(tmp, 'm3.png')) or { panic('could not read m3.png: ${err}') }
	pw, ph, pixels := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert pw == w && ph == h, 'PNG size ${pw}x${ph}, response ${w}x${h}'
	// The capture is opaque: the FBO alpha is set to 255 with make_opaque.
	for i := 3; i < pixels.len; i += 4 {
		assert pixels[i] == 255, 'alpha not 255: ${pixels[i]} (pixel ${i / 4})'
	}

	view_w := f32(220) * f32(w) / f32(h)
	red_x := int((f32(-50) + view_w / 2) / view_w * f32(w))
	blue_x := int((f32(50) + view_w / 2) / view_w * f32(w))
	mid_y := h / 2
	assert red_x >= 115 && red_x <= 123, 'red x=${red_x}'
	assert blue_x >= 197 && blue_x <= 205, 'blue x=${blue_x}'

	assert_rgb_near(render_pixel(pixels, pw, red_x, mid_y), [u8(255), 0, 0], 'red center')
	assert_rgb_near(render_pixel(pixels, pw, blue_x, mid_y), [u8(0), 0, 255], 'blue center')
	// Moving green entity: after 120 steps x≈10 (vx=10, 1 s); the screenshot carries the pixels of that frame.
	green_x := int((f32(10) + view_w / 2) / view_w * f32(w))
	assert_rgb_near(render_pixel(pixels, pw, green_x, mid_y), [u8(0), 255, 0], 'green center x=10')
	// Clear color: Renderer.new sets dark gray (0.08, 0.08, 0.10); 0.08*255 ~ 20, 0.10*255 ~ 26.
	assert_rgb_near(render_pixel(pixels, pw, 0, 0), [u8(20), 20, 26], 'corner')

	// Step 7: 120 steps * 1/120 s = 1 s, green entity with vx=10 gives x≈10.
	e2 := by_id[7]['result'] or { panic('no entity.get result') }.as_map()
	tr := (e2['components'] or { panic('no components') }.as_map())['Transform'] or {
		panic('no Transform')
	}.as_map()
	x := tr['x'] or { panic('no x') }.f64()
	assert x > 10.0 - 1e-3 && x < 10.0 + 1e-3, 'x=${x} expected 10'
}

// In running (unpaused) mode the screenshot shows the current tick: the new entity is drawn neither at its previous position
// (the start point) nor at an interpolation intermediate position. However many steps the live clock runs,
// the entity stays at x=-100 because it carries no Body.
fn test_render_live_screenshot_uses_current_tick() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m3_live_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	scenario := os.join_path(@VMODROOT, 'tests', 'scenarios', 'm3_live_screenshot.jsonl')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := os.execute('"${exe}" run --hidden --width 320 --height 180 < "${scenario}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output

	mut by_id := map[int]map[string]json2.Any{}
	for line in run.output.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		m := json2.decode[json2.Any](line) or { panic('invalid JSON response: ${line}') }
		obj := m.as_map()
		id := (obj['id'] or { panic('no id: ${line}') }).int()
		by_id[id] = obj.clone()
	}
	assert by_id.len == 2, 'expected 2 responses: ${run.output}'
	shot := by_id[2]['result'] or { panic('no screenshot result: ${run.output}') }.as_map()
	w := shot['width'] or { panic('no width') }.int()
	h := shot['height'] or { panic('no height') }.int()

	png := os.read_bytes(os.join_path(tmp, 'live.png')) or { panic('could not read live.png: ${err}') }
	pw, _, pixels := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert pw == w, 'PNG width ${pw}, response ${w}'

	// Camera view_h 220, cx = cy = 0: pixel positions of the x=-100 center and the x=0 center (start point).
	view_w := f32(220) * f32(w) / f32(h)
	red_x := int((f32(-100) + view_w / 2) / view_w * f32(w))
	origin_x := int((f32(0) + view_w / 2) / view_w * f32(w))
	mid_y := h / 2
	assert_rgb_near(render_pixel(pixels, pw, red_x, mid_y), [u8(255), 0, 0], 'red x=-100')
	assert render_pixel(pixels, pw, origin_x, mid_y)[0] < 128, 'red entity was drawn at the start point'
}
