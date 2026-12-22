module platform

// Per-frame input snapshot. Position and held keys persist; pressed, released, wheel, vkeys and chars are reset on every input() call. Position is in physical pixels, relative to the client area.
pub struct InputFrame {
pub mut:
	mouse_x    int
	mouse_y    int
	down       [3]bool
	pressed    [3]bool
	released   [3]bool
	wheel      f32
	vkeys      [16]u16
	vkey_count int
	vkey_repeat [16]bool // whether vkeys[i] is an auto-repeat (bit 30)
	chars      [32]u32
	char_count int
	ctrl       bool
	shift      bool
	alt        bool
	space      bool // Space pressed (held state)
	focused    bool
}

pub enum Cursor {
	arrow
	text
	resize_h
	hand
}

// System cursor IDs (IDC_*); loaded with Win32 LoadCursorW.
fn cursor_idc(c Cursor) int {
	return match c {
		.arrow { 32512 }
		.text { 32513 }
		.resize_h { 32644 }
		.hand { 32649 }
	}
}

// Produces a code point from a UTF-16 unit. The first returned value is the new pending high surrogate (0 = none);
// if the second value is none, there is no code point yet. An unmatched high surrogate is dropped; a lone low surrogate becomes U+FFFD.
// V 0.5.2 does not allow a scalar mut parameter, so the pending value is returned instead.
pub fn utf16_combine(pending u16, unit u16) (u16, ?u32) {
	if pending != 0 && unit >= 0xDC00 && unit <= 0xDFFF {
		return u16(0), u32(0x10000) + ((u32(pending) - 0xD800) << 10) + (u32(unit) - 0xDC00)
	}
	if unit >= 0xD800 && unit <= 0xDBFF {
		return unit, none
	}
	if unit >= 0xDC00 && unit <= 0xDFFF {
		return u16(0), u32(0xFFFD)
	}
	return u16(0), u32(unit)
}
