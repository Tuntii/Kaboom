module editor

import ecs
import math
import protocol

// strtof: the same C binding as in protocol/scene.v (rounding is IEEE; text → f32 bit-equal check).
fn C.strtof(s &char, endp voidptr) f32

// Request line builder: fixed buffer, no allocation. The response lives in handle_from's request arena.
const req_cap = 1024

// Single send point for editor requests (world writes pass through here): returns a response line or a no-response result.
fn editor_reply(mut srv protocol.Server, line string) ?string {
	if line == '' {
		return none
	}
	return srv.handle_from(line, .editor)
}

// Editor request; an error (could not be built, no response, bad response) appears as a 4 s flash in the status bar with the what label.
// On success the response is returned; notes are not touched.
fn editor_request(mut e Editor, mut srv protocol.Server, line string, what string) ?string {
	if line == '' {
		e.flash_error('${what} not sent: ', 'value out of range or path too long')
		return none
	}
	resp := editor_reply(mut srv, line) or {
		e.flash_error('${what}: ', 'no response')
		return none
	}
	if !protocol.response_ok(resp) {
		e.flash_error('${what} failed: ', protocol.response_error_message(resp))
		return none
	}
	return resp
}

// Largest finite f32 value: anything beyond it (and NaN, inf) is not a JSON number; the request is not built.
const editor_f32_max = f64(3.4028234663852886e+38)

pub struct ReqBuf {
mut:
	buf    [req_cap]u8
	n      int
	count  int
	failed bool
	depth  int
	saved  [8]int // outer-level counters of the inner objects (obj_begin/obj_end)
}

// New request: {"jsonrpc":"2.0","id":1,"method":"<m>","params":{...}}. Numbers and id are in the format the protocol accepts.
pub fn (mut r ReqBuf) begin(method string) {
	r.n = 0
	r.count = 0
	r.depth = 0
	r.failed = false
	r.put('{"jsonrpc":"2.0","id":1,"method":"')
	r.put(method)
	r.put('","params":{')
}

// Inner object: "key":{ ... }; obj_end returns to the outer level. At most 8 levels (saved); deeper calls do not exist.
pub fn (mut r ReqBuf) obj_begin(key string) {
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":{')
	r.saved[r.depth] = r.count
	r.depth++
	r.count = 0
}

pub fn (mut r ReqBuf) obj_end() {
	r.put_byte(`}`)
	r.depth--
	r.count = r.saved[r.depth]
}

pub fn (mut r ReqBuf) param_int(key string, v int) {
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":')
	if v < 0 {
		r.put_byte(`-`)
	}
	r.put_uint(if v < 0 { u64(-i64(v)) } else { u64(v) })
}

pub fn (mut r ReqBuf) param_bool(key string, v bool) {
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":')
	r.put(if v { 'true' } else { 'false' })
}

// Entity id: 48-bit unsigned integer (index and generation), in decimal.
pub fn (mut r ReqBuf) param_entity(key string, e ecs.EntityID) {
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":')
	r.put_uint(u64(e))
}

// f32 value, the same text as protocol.f32_text: the shortest decimal that reads back bit-equal (1..9 digits). Without allocation
// (stack buffer, strtof). A non-finite value does not build a request.
pub fn (mut r ReqBuf) param_f32(key string, v f32) {
	x := f64(v)
	if x != x || x > editor_f32_max || x < -editor_f32_max {
		r.failed = true
		return
	}
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":')
	// Integers in fixed-point notation (%g writes 100 as 1e+02); -0 is kept separate (same as protocol.f32_text).
	if x == math.floor(x) && math.abs(x) < 1e7 {
		if math.f32_bits(v) == 0x80000000 {
			r.put('-0')
			return
		}
		if x < 0 {
			r.put_byte(`-`)
		}
		r.put_uint(u64(math.abs(x)))
		return
	}
	mut buf := [32]u8{}
	unsafe {
		mut n := 0
		for p in 1 .. 10 {
			n = C.snprintf(&char(&buf[0]), 32, &char('%.*g'.str), p, x)
			if C.strtof(&char(&buf[0]), nil) == v {
				break
			}
		}
		for i in 0 .. n {
			r.put_byte(buf[i])
		}
	}
}

pub fn (mut r ReqBuf) param_str(key string, val string) {
	r.sep()
	r.put('"')
	r.put(key)
	r.put('":"')
	// Text such as paths: \ and " are escaped, control bytes become \u00XX.
	for ch in val {
		match true {
			ch == 0x22 || ch == 0x5C {
				r.put_byte(0x5C)
				r.put_byte(ch)
			}
			ch < 0x20 {
				r.put('\\u00')
				r.put_byte(hex_digit(ch >> 4))
				r.put_byte(hex_digit(ch & 0x0F))
			}
			else {
				r.put_byte(ch)
			}
		}
	}
	r.put('"')
}

// Completed line: the closing "}}" is written into the two bytes put_byte reserved. If it overflowed, empty text (handle_from ignores it).
pub fn (mut r ReqBuf) end() string {
	if r.failed {
		return ''
	}
	r.buf[r.n] = `}`
	r.buf[r.n + 1] = `}`
	r.n += 2
	return unsafe { tos(&r.buf[0], r.n) }
}

fn (mut r ReqBuf) sep() {
	if r.count > 0 {
		r.put(',')
	}
	r.count++
}

fn (mut r ReqBuf) put(s string) {
	for i in 0 .. s.len {
		r.put_byte(s[i])
	}
}

fn (mut r ReqBuf) put_uint(v u64) {
	mut digits := [20]u8{}
	mut k := 0
	mut x := v
	for {
		digits[k] = u8(48 + x % 10)
		k++
		x /= 10
		if x == 0 {
			break
		}
	}
	for k > 0 {
		k--
		r.put_byte(digits[k])
	}
}

fn (mut r ReqBuf) put_byte(b u8) {
	if r.failed {
		return
	}
	// The last two bytes are reserved for the closing ("}}").
	if r.n + 2 >= req_cap {
		r.failed = true
		return
	}
	r.buf[r.n] = b
	r.n++
}

fn hex_digit(v u8) u8 {
	return if v < 10 { 48 + v } else { 87 + v }
}
