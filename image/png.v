module image

import winfile

// Dependency-free PNG writer: RGBA8, stored (uncompressed) deflate blocks. The output is deterministic at the byte
// level.

// crc32 CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320). Used for chunks and IEND.
pub fn crc32(data []u8) u32 {
	mut table := []u32{len: 256}
	defer {
		unsafe { table.free() }
	}
	for i in 0 .. 256 {
		mut c := u32(i)
		for _ in 0 .. 8 {
			c = if c & 1 != 0 { 0xEDB88320 ^ (c >> 1) } else { c >> 1 }
		}
		table[i] = c
	}
	mut crc := u32(0xFFFFFFFF)
	for b in data {
		crc = table[(crc ^ u32(b)) & 0xFF] ^ (crc >> 8)
	}
	return crc ^ 0xFFFFFFFF
}

// adler32 Adler-32, placed at the end of the zlib stream.
pub fn adler32(data []u8) u32 {
	mut a := u32(1)
	mut b := u32(0)
	for x in data {
		a = (a + u32(x)) % 65521
		b = (b + a) % 65521
	}
	return (b << 16) | a
}

// Maximum bytes per stored block (the deflate LEN field is a u16).
const max_stored_block = 65535

// Largest side, in the range of typical GL maximum texture sizes.
const max_side = 16384

// encode_rgba converts an RGBA8 buffer to PNG bytes. flip_y is for reads with a GL bottom-left origin:
// rows are written from bottom to top.
pub fn encode_rgba(width int, height int, rgba []u8, flip_y bool) ![]u8 {
	// Size limit: GL's upper bound; the i64 product prevents 32-bit int overflow.
	if width <= 0 || height <= 0 || width > max_side || height > max_side {
		return error('png: invalid size ${width}x${height}')
	}
	if i64(rgba.len) != i64(width) * i64(height) * 4 {
		return error('png: rgba length ${rgba.len}, expected ${i64(width) * i64(height) * 4}')
	}
	row := width * 4
	// Raw data: one filter byte (0) per row and the row pixels. Temporary buffers are released on exit.
	mut raw := []u8{cap: (row + 1) * height}
	defer {
		unsafe { raw.free() }
	}
	for r in 0 .. height {
		src := if flip_y { height - 1 - r } else { r }
		raw << u8(0)
		raw << rgba[src * row..src * row + row]
	}
	// zlib stream: header, stored blocks, Adler-32 (BE).
	mut z := []u8{cap: raw.len + raw.len / max_stored_block * 5 + 16}
	defer {
		unsafe { z.free() }
	}
	z << u8(0x78)
	z << u8(0x01)
	mut pos := 0
	for {
		n := if raw.len - pos > max_stored_block { max_stored_block } else { raw.len - pos }
		last := pos + n == raw.len
		nlen := ~n & 0xFFFF
		z << u8(if last { 1 } else { 0 })
		z << u8(n)
		z << u8(n >> 8)
		z << u8(nlen)
		z << u8(nlen >> 8)
		z << raw[pos..pos + n]
		pos += n
		if last {
			break
		}
	}
	put_u32_be(mut z, adler32(raw))

	mut out := []u8{cap: z.len + 64}
	out << u8(0x89)
	out << u8(0x50)
	out << u8(0x4E)
	out << u8(0x47)
	out << u8(0x0D)
	out << u8(0x0A)
	out << u8(0x1A)
	out << u8(0x0A)
	mut ihdr := []u8{cap: 13}
	defer {
		unsafe { ihdr.free() }
	}
	put_u32_be(mut ihdr, u32(width))
	put_u32_be(mut ihdr, u32(height))
	// bit depth 8, color type 6 (RGBA), compression 0, filter 0, interlace 0
	ihdr << u8(8)
	ihdr << u8(6)
	ihdr << u8(0)
	ihdr << u8(0)
	ihdr << u8(0)
	write_chunk(mut out, 'IHDR', ihdr)
	write_chunk(mut out, 'IDAT', z)
	write_chunk(mut out, 'IEND', []u8{})
	return out
}

// write_png produces a PNG with encode_rgba and writes it to path. The encoded buffer is released after the write.
pub fn write_png(path string, width int, height int, rgba []u8, flip_y bool) ! {
	mut png := encode_rgba(width, height, rgba, flip_y)!
	defer {
		unsafe { png.free() }
	}
	winfile.write_file(path, png)!
}

fn put_u32_be(mut out []u8, v u32) {
	out << u8(v >> 24)
	out << u8(v >> 16)
	out << u8(v >> 8)
	out << u8(v)
}

// Chunk: length (BE), type, data, CRC-32(type + data) (BE). The type is appended directly as four ASCII bytes.
fn write_chunk(mut out []u8, typ string, data []u8) {
	put_u32_be(mut out, u32(data.len))
	start := out.len
	for i in 0 .. 4 {
		out << typ[i]
	}
	out << data
	put_u32_be(mut out, crc32(out[start..]))
}

// Decodes the stored-deflate RGBA8 PNGs produced by this module (for test and gallery screenshot verification).
// Chunk CRCs and Adler-32 are verified; an out-of-range read returns an error.
pub fn decode_png_stored(png []u8) !(int, int, []u8) {
	sig := [u8(0x89), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
	if png.len < 8 || png[..8] != sig {
		return error('no signature')
	}
	mut pos := 8
	mut width := i64(0)
	mut height := i64(0)
	mut idat := []u8{}
	mut saw_iend := false
	for pos + 12 <= png.len {
		// The length is read unsigned: values above 0x80000000 would become negative as an int.
		clen := u64(u32(png[pos]) << 24 | u32(png[pos + 1]) << 16 | u32(png[pos + 2]) << 8 | u32(png[pos + 3]))
		typ := png[pos + 4..pos + 8]
		data_start := u64(pos + 8)
		if data_start + clen + 4 > u64(png.len) {
			return error('chunk overflows')
		}
		data_end := int(data_start + clen)
		data := png[int(data_start)..data_end]
		stored_crc := u32(png[data_end]) << 24 | u32(png[data_end + 1]) << 16 | u32(png[data_end + 2]) << 8 | u32(png[data_end + 3])
		if stored_crc != crc32(png[pos + 4..data_end]) {
			return error('chunk CRC mismatch')
		}
		match typ.bytestr() {
			'IHDR' {
				if data.len < 13 {
					return error('IHDR too short')
				}
				width = i64(u32(data[0]) << 24 | u32(data[1]) << 16 | u32(data[2]) << 8 | u32(data[3]))
				height = i64(u32(data[4]) << 24 | u32(data[5]) << 16 | u32(data[6]) << 8 | u32(data[7]))
				// Only RGBA8, uncompressed rows, filter 0, non-interlaced (interlace 0) are supported.
				if data[8] != 8 || data[9] != 6 || data[12] != 0 {
					return error('only RGBA8 with interlace 0 is supported')
				}
			}
			'IDAT' {
				idat << data
			}
			'IEND' {
				saw_iend = true
			}
			else {}
		}
		pos = data_end + 4
	}
	if !saw_iend {
		return error('IEND missing')
	}
	if width <= 0 || height <= 0 || width > max_side || height > max_side {
		return error('invalid size')
	}
	// The zlib header is 2 bytes; Adler-32 is 4 bytes at the end.
	if idat.len < 6 || idat[0] != 0x78 || idat[1] != 0x01 {
		return error('bad zlib header')
	}
	mut raw := []u8{}
	mut p := 2
	for {
		if p + 5 > idat.len {
			return error('zlib block header too short')
		}
		header := idat[p]
		len := int(u32(idat[p + 1]) | u32(idat[p + 2]) << 8)
		nlen := int(u32(idat[p + 3]) | u32(idat[p + 4]) << 8)
		if nlen != (len ^ 0xFFFF) {
			return error('NLEN is not ~LEN')
		}
		p += 5
		if p + len > idat.len {
			return error('stored block overflows')
		}
		raw << idat[p..p + len]
		p += len
		if (header >> 1) & 0x3 != 0 {
			return error('non-stored block')
		}
		if header & 1 == 1 {
			break
		}
	}
	if p + 4 > idat.len {
		return error('Adler-32 missing')
	}
	adler := u32(idat[p]) << 24 | u32(idat[p + 1]) << 16 | u32(idat[p + 2]) << 8 | u32(idat[p + 3])
	if adler != adler32(raw) {
		return error('bad Adler-32')
	}
	// Sizes are bounded by the upper limit; the product is computed in i64 and compared with the raw data before indexing.
	row := width * 4
	if i64(raw.len) < height * (row + 1) {
		return error('raw data too short')
	}
	w := int(width)
	h := int(height)
	row_b := w * 4
	mut pixels := []u8{cap: row_b * h}
	for r in 0 .. h {
		base := r * (row_b + 1)
		if raw[base] != 0 {
			return error('filter byte is not 0')
		}
		pixels << raw[base + 1..base + 1 + row_b]
	}
	return w, h, pixels
}
