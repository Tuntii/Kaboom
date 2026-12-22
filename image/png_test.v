module image

import os
import memory

fn test_crc32_known_vectors() {
	assert crc32('IEND'.bytes()) == 0xAE426082
	assert crc32('123456789'.bytes()) == 0xCBF43926
}

fn test_adler32_known_vector() {
	assert adler32('Wikipedia'.bytes()) == 0x11E60398
}

fn test_encode_header_and_iend() {
	png := encode_rgba(2, 1, [u8(255), 0, 0, 255, 0, 0, 255, 255], false) or {
		assert false, 'encode returned error: ${err}'
		return
	}
	assert png[..8] == [u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
	// IHDR: length 13, type "IHDR", width 2, height 1, bit depth 8, color type 6.
	assert png[8..16] == [u8(0), 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
	assert png[16..24] == [u8(0), 0, 0, 2, 0, 0, 0, 1]
	assert png[24] == 8
	assert png[25] == 6
	assert png[png.len - 12..] == [u8(0), 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
}

fn test_round_trip_no_flip() {
	src := [u8(255), 0, 0, 255, 0, 0, 255, 255]
	png := encode_rgba(2, 1, src, false) or {
		assert false, 'encode returned error: ${err}'
		return
	}
	w, h, pixels := decode_png_stored(png) or {
		assert false, 'decode returned error: ${err}'
		return
	}
	assert w == 2
	assert h == 1
	assert pixels == src
}

fn test_flip_y_reverses_row_order() {
	// 2x2: top row red, bottom row blue. flip_y swaps the output rows.
	src := [u8(255), 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255, 255]
	png := encode_rgba(2, 2, src, true) or {
		assert false, 'encode returned error: ${err}'
		return
	}
	_, _, pixels := decode_png_stored(png) or {
		assert false, 'decode returned error: ${err}'
		return
	}
	assert pixels == [u8(0), 0, 255, 255, 0, 0, 255, 255, 255, 0, 0, 255, 255, 0, 0, 255]
}

fn test_round_trip_multiple_stored_blocks() {
	// 200x100: raw data 100 * 801 = 80100 bytes, i.e. two stored blocks (at most 65535 each).
	w := 200
	h := 100
	mut src := []u8{len: w * h * 4}
	for i in 0 .. src.len {
		src[i] = u8((i * 31 + i / 7) & 0xFF)
	}
	png := encode_rgba(w, h, src, false) or {
		assert false, 'encode returned error: ${err}'
		return
	}
	dw, dh, pixels := decode_png_stored(png) or {
		assert false, 'decode returned error: ${err}'
		return
	}
	assert dw == w
	assert dh == h
	assert pixels == src
}

fn test_encode_rejects_bad_length() {
	mut failed := false
	encode_rgba(2, 1, [u8(1), 2, 3], false) or { failed = true }
	assert failed
}

fn test_encode_rejects_non_positive_size() {
	mut failed := false
	encode_rgba(0, 1, []u8{}, false) or { failed = true }
	assert failed
}

fn test_write_png_creates_file() {
	path := os.join_path(os.temp_dir(), 'vcore_image_png_test.png')
	write_png(path, 1, 1, [u8(1), 2, 3, 4], false) or {
		assert false, 'write_png returned error: ${err}'
		return
	}
	bytes := os.read_bytes(path) or {
		assert false, 'could not read: ${err}'
		return
	}
	os.rm(path) or {}
	assert bytes[..8] == [u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
	_, _, pixels := decode_png_stored(bytes) or {
		assert false, 'decode returned error: ${err}'
		return
	}
	assert pixels == [u8(1), 2, 3, 4]
}

fn test_encode_rejects_overflowing_width() {
	// 2^30 * 1 * 4 bytes overflow a 32-bit int; an empty buffer must still return an error.
	mut failed := false
	encode_rgba(1073741824, 1, []u8{}, false) or { failed = true }
	assert failed
}

fn test_encode_rejects_width_over_limit() {
	mut failed := false
	encode_rgba(16385, 1, []u8{len: 16385 * 4}, false) or { failed = true }
	assert failed
}

fn test_encode_rejects_rgba_length_off_by_one() {
	mut short_failed := false
	encode_rgba(2, 2, []u8{len: 15}, false) or { short_failed = true }
	assert short_failed
	mut long_failed := false
	encode_rgba(2, 2, []u8{len: 17}, false) or { long_failed = true }
	assert long_failed
}

// The counter the leak measurement (png_leak_test.v) relies on: the live count must not change without allocations.
// This test also links the memory module into this build (for the -d track_heap hooks).
fn test_heap_live_count_is_stable_without_allocation() {
	before := memory.heap_live_count()
	after := memory.heap_live_count()
	assert before == after
}

fn decodes_ok(b []u8) bool {
	decode_png_stored(b) or { return false }
	return true
}

// Corrupt input returns an error and does not panic: bad signature, truncated file and CRC corruption.
fn test_decode_png_stored_rejects_bad_input() {
	png := encode_rgba(2, 2, []u8{len: 16, init: u8(index)}, false) or { panic(err) }
	assert decodes_ok(png)
	assert !decodes_ok([u8(1), 2, 3])
	assert !decodes_ok(png[..png.len - 10])
	mut bad := png.clone()
	bad[bad.len - 20] ^= 0xFF
	assert !decodes_ok(bad)
}

// Raw file and IHDR fields: overflows and unsupported formats return an error, not a panic.
fn test_decode_png_stored_rejects_hostile_fields() {
	png := encode_rgba(2, 2, []u8{len: 16, init: u8(index)}, false) or { panic(err) }
	// The first chunk before IEND is IHDR (sig 8 bytes, length 4, type 4, data 13, CRC 4): the length field is at pos 8.
	mut big_len := png.clone()
	big_len[8] = 0xFF
	big_len[9] = 0xFF
	big_len[10] = 0xFF
	big_len[11] = 0xFF
	assert !decodes_ok(big_len)
	// IHDR height 0x7FFFFFFF (data 4..8 height): the CRC is recomputed so it is valid.
	mut tall := png.clone()
	tall[20] = 0x7F
	tall[21] = 0xFF
	tall[22] = 0xFF
	tall[23] = 0xFF
	c := crc32(tall[12..29])
	tall[29] = u8(c >> 24)
	tall[30] = u8(c >> 16)
	tall[31] = u8(c >> 8)
	tall[32] = u8(c)
	assert !decodes_ok(tall)
	// Color type 2 (RGB): IHDR data byte 9; the CRC is recomputed.
	mut rgb := png.clone()
	rgb[25] = 2
	c2 := crc32(rgb[12..29])
	rgb[29] = u8(c2 >> 24)
	rgb[30] = u8(c2 >> 16)
	rgb[31] = u8(c2 >> 8)
	rgb[32] = u8(c2)
	assert !decodes_ok(rgb)
}

