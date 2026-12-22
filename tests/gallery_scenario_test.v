module main

import os
import image

// vcore gallery: a windowed showcase is built, a single-frame screenshot is taken and its pixels are checked.
// Without GL the process exits with code 3; in that case the test is skipped.
// The PNG decoder is image.decode_png_stored (single copy); since each _test.v file is compiled separately, the helpers are per file.

fn gal_pixel(pixels []u8, w int, x int, y int) []u8 {
	o := (y * w + x) * 4
	return pixels[o..o + 3]
}

fn gal_assert_rgb_near(got []u8, want []u8, what string) {
	for c in 0 .. 3 {
		d := int(got[c]) - int(want[c])
		assert d >= -2 && d <= 2, '${what}: channel ${c} ${got} expected ${want}'
	}
}

fn test_gallery_screenshot() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m4a_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	shot_path := os.join_path(tmp, 'gallery.png')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := os.execute('"${exe}" gallery --hidden --width 1280 --height 800 --scale 1 --screenshot "${shot_path}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output

	png := os.read_bytes(shot_path) or { panic('could not read gallery.png: ${err}') }
	w, h, px := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert w == 1280 && h == 800, 'PNG size ${w}x${h}'

	surface_0 := [u8(0x11), 0x12, 0x14]
	surface_1 := [u8(0x17), 0x18, 0x1B]
	// Toolbar background (top-left corner, outside the buttons).
	gal_assert_rgb_near(gal_pixel(px, w, 4, 4), surface_1, 'toolbar background')
	// Status bar (bottom row) matches one of the surface colors.
	status := gal_pixel(px, w, 4, h - 4)
	near_1 := status[0] >= surface_1[0] - 2 && status[0] <= surface_1[0] + 2
	near_0 := status[0] >= surface_0[0] - 2 && status[0] <= surface_0[0] + 2
	assert near_1 || near_0, 'status bar pixel ${status}'

	// Quads in the middle of the scene: at least one pixel that is not the surface color.
	mut quad_seen := false
	for y in h / 2 - 50 .. h / 2 + 50 {
		for x in w / 2 - 50 .. w / 2 + 50 {
			p := gal_pixel(px, w, x, y)
			if p[0] != surface_0[0] || p[1] != surface_0[1] || p[2] != surface_0[2] {
				quad_seen = true
			}
		}
	}
	assert quad_seen, 'no quad pixel in the middle of the scene'
}

// --scale S: the window is W*S x H*S physical pixels (independent of DPI); 320x200 logical, 1.5 scale → 480x300 PNG.
fn test_gallery_scale_sets_physical_size() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m4a_s_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -subsystem console -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	shot_path := os.join_path(tmp, 'scaled.png')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := os.execute('"${exe}" gallery --hidden --width 320 --height 200 --scale 1.5 --screenshot "${shot_path}"')
	if run.exit_code == 3 && run.output.contains('no GL') {
		eprintln('skipped: no GL: ${run.output.trim_space()}')
		return
	}
	assert run.exit_code == 0, run.output

	png := os.read_bytes(shot_path) or { panic('could not read scaled.png: ${err}') }
	w, h, _ := image.decode_png_stored(png) or { panic('could not decode PNG: ${err}') }
	assert w == 480 && h == 300, 'PNG size ${w}x${h}'
}
