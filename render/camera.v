module render

import math

// Orthographic camera, in meters. It is not managed by the protocol; y is up.
pub struct Camera {
pub:
	cx     f32
	cy     f32
	view_h f32 = 220
}

// NDC scale (sx, sy): the image height corresponds to view_h meters; the width follows the aspect ratio.
// If the size is ≤ 0, returns none; if view_h is not finite and positive, also none (a NaN comparison is false).
pub fn (c Camera) scale(width int, height int) ?(f32, f32) {
	if width <= 0 || height <= 0 || !(c.view_h > 0 && c.view_h < f32(math.inf(1))) {
		return none
	}
	sy := 2.0 / c.view_h
	sx := 2.0 / (c.view_h * f32(width) / f32(height))
	return sx, sy
}
