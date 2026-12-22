module editor

import ui

// View height limits (meters) and the zoom factor per wheel notch.
const cam_min_view_h = f32(1)
const cam_max_view_h = f32(10000)
const cam_zoom_notch = 1.15
// Framing margin: the content fits with this fraction of margin on each edge (a share of the view height/width).
const cam_frame_margin = f32(0.15)

// Editor camera. The scale is the same as render.Camera.scale: sy = 2/view_h, sx = sy·h/w; world y is up, screen y is down.
// The scene rectangle's height corresponds to view_h meters, so one pixel = view_h/h meters.
pub struct EditorCamera {
pub mut:
	cx     f32
	cy     f32
	view_h f32
}

// Inverse of world units per pixel (meters → pixels).
fn (c EditorCamera) px_per_unit(r ui.Rect) f32 {
	return if c.view_h > 0 { r.h / c.view_h } else { f32(0) }
}

// Screen (logical pixel) position of a world point.
pub fn (c EditorCamera) world_to_screen(r ui.Rect, x f32, y f32) (f32, f32) {
	k := c.px_per_unit(r)
	return r.x + r.w / 2 + (x - c.cx) * k, r.y + r.h / 2 - (y - c.cy) * k
}

// World position of a screen point; without a scale, the camera center.
pub fn (c EditorCamera) screen_to_world(r ui.Rect, sx f32, sy f32) (f32, f32) {
	k := c.px_per_unit(r)
	if k <= 0 {
		return c.cx, c.cy
	}
	return c.cx + (sx - (r.x + r.w / 2)) / k, c.cy - (sy - (r.y + r.h / 2)) / k
}

// Fits the world box (x0,y0)-(x1,y1) into the scene rectangle with a 15% edge margin: the center is the box's center, and the view height
// follows whichever axis is more constraining. The view height is clamped to [cam_min_view_h, cam_max_view_h].
pub fn (mut c EditorCamera) frame_box(r ui.Rect, x0 f32, y0 f32, x1 f32, y1 f32) {
	fill := 1 - 2 * cam_frame_margin
	mut vh := (y1 - y0) / fill
	if r.w > 0 && r.h > 0 {
		vw := (x1 - x0) / fill * r.h / r.w
		if vw > vh {
			vh = vw
		}
	}
	if vh < cam_min_view_h {
		vh = cam_min_view_h
	}
	if vh > cam_max_view_h {
		vh = cam_max_view_h
	}
	c.view_h = vh
	c.cx = (x0 + x1) / 2
	c.cy = (y0 + y1) / 2
}

// Zoom: factor > 1 zooms in (view height shrinks). The world point under the cursor stays in place.
// view_h is clamped to the range [cam_min_view_h, cam_max_view_h]. An invalid factor or an empty scene is ignored.
pub fn (mut c EditorCamera) zoom_at(r ui.Rect, sx f32, sy f32, factor f32) {
	if !(factor > 0) || r.h <= 0 || !(c.view_h > 0) {
		return
	}
	wx, wy := c.screen_to_world(r, sx, sy)
	mut vh := c.view_h / factor
	if vh < cam_min_view_h {
		vh = cam_min_view_h
	}
	if vh > cam_max_view_h {
		vh = cam_max_view_h
	}
	c.view_h = vh
	// Center so that the same screen point has world position wx, wy at the new scale.
	k := r.h / vh
	c.cx = wx - (sx - (r.x + r.w / 2)) / k
	c.cy = wy + (sy - (r.y + r.h / 2)) / k
}
