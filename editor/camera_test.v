module editor

import ui

// The scene rectangle is not square, so the aspect-ratio rule is checked separately for width and height.
fn cam_test_rect() ui.Rect {
	return ui.Rect{
		x: 10
		y: 20
		w: 800
		h: 600
	}
}

fn cam_close(a f32, b f32) bool {
	d := if a > b { a - b } else { b - a }
	return d < 1e-3
}

// World → screen → world round trip, and the same NDC formula as render.Camera (independent calculation).
fn test_camera_roundtrip() {
	r := cam_test_rect()
	c := EditorCamera{
		cx:     3.5
		cy:     -2
		view_h: 40
	}
	for p in [[f32(0), 0], [f32(-7.25), 4.5], [f32(12), -9]] {
		sx, sy := c.world_to_screen(r, p[0], p[1])
		wx, wy := c.screen_to_world(r, sx, sy)
		assert cam_close(wx, p[0]) && cam_close(wy, p[1]), 'round trip: ${p} → ${wx},${wy}'
		// render.Camera.scale: sx = 2/(view_h·w/h), sy = 2/view_h; NDC = (world - cam)·scale; pixel = (NDC+1)/2·size.
		ndc_x := (p[0] - c.cx) * (2 / (c.view_h * r.w / r.h))
		ndc_y := (p[1] - c.cy) * (2 / c.view_h)
		assert cam_close(sx, r.x + (ndc_x + 1) / 2 * r.w), 'x scale does not match render'
		assert cam_close(sy, r.y + (1 - ndc_y) / 2 * r.h), 'y scale does not match render (y up)'
	}
}

// The world point under the cursor stays at the same screen point after zoom.
fn test_zoom_keeps_point_under_cursor() {
	r := cam_test_rect()
	mut c := EditorCamera{
		cx:     1
		cy:     2
		view_h: 40
	}
	sx := f32(300)
	sy := f32(200)
	wx0, wy0 := c.screen_to_world(r, sx, sy)
	c.zoom_at(r, sx, sy, cam_zoom_notch)
	assert cam_close(c.view_h, 40 / cam_zoom_notch), 'zoom in shrinks the view height: ${c.view_h}'
	wx1, wy1 := c.screen_to_world(r, sx, sy)
	assert cam_close(wx1, wx0) && cam_close(wy1, wy0), 'cursor point drift: ${wx0},${wy0} → ${wx1},${wy1}'
	c.zoom_at(r, sx, sy, 1 / cam_zoom_notch)
	wx2, wy2 := c.screen_to_world(r, sx, sy)
	assert cam_close(wx2, wx0) && cam_close(wy2, wy0), 'zoom out also keeps it fixed'
}

// View height stays within [cam_min_view_h, cam_max_view_h].
fn test_zoom_clamped() {
	r := cam_test_rect()
	mut c := EditorCamera{
		view_h: 40
	}
	for _ in 0 .. 200 {
		c.zoom_at(r, 400, 300, cam_zoom_notch)
	}
	assert c.view_h == cam_min_view_h, 'lower bound: ${c.view_h}'
	for _ in 0 .. 400 {
		c.zoom_at(r, 400, 300, 1 / cam_zoom_notch)
	}
	assert c.view_h == cam_max_view_h, 'upper bound: ${c.view_h}'
	// An invalid factor and an empty scene area do not change the view.
	zero := f32(0)
	c.zoom_at(r, 400, 300, zero)
	c.zoom_at(r, 400, 300, zero / zero)
	c.zoom_at(ui.Rect{}, 400, 300, 2)
	assert c.view_h == cam_max_view_h
}
