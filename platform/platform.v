module platform

// Window configuration. width/height are client-area sizes: with dpi_aware true they are logical pixels
// (scaled to physical pixels by the system DPI); with false they are physical (framebuffer) pixels directly.
pub struct WindowConfig {
pub:
	title     string = 'V-Core'
	width     int    = 1280
	height    int    = 720
	visible   bool   = true
	dpi_aware bool   = true
}

// Pure function: converts counter ticks to ns. The whole and fractional parts are computed separately.
// shortcut: the (remainder)*1e9 product does not overflow for freq <= 1.8e10; QPC is typically 10 MHz, fix this if a higher limit is needed.
pub fn qpc_to_ns(counter u64, freq u64) u64 {
	return (counter / freq) * 1_000_000_000 + (counter % freq) * 1_000_000_000 / freq
}
