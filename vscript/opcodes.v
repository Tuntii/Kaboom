module vscript

// 32-bit instruction: [C:8 | B:8 | A:8 | op:8] (iABC), [Bx:16 | A:8 | op:8] (iABx),
// iAsBx: the Bx field carries a signed offset, sBx = Bx - 32767.
pub enum Opcode as u8 {
	move         = 0x01 // R[A] = R[B]
	loadk        = 0x02 // R[A] = K[Bx]
	loadnil      = 0x03 // R[A .. A+B) = nil (B = number of registers)
	loadbool     = 0x04 // R[A] = (B != 0)
	add          = 0x05 // R[A] = R[B] + R[C]
	sub          = 0x06
	mul          = 0x07
	div          = 0x08
	mod          = 0x09
	neg          = 0x0A // R[A] = -R[B]
	not          = 0x0B // R[A] = !R[B]
	eq           = 0x0C // R[A] = (R[B] == R[C]) bool
	lt           = 0x0D // R[A] = (R[B] <  R[C]) bool
	le           = 0x0E // R[A] = (R[B] <= R[C]) bool
	jmp          = 0x0F // pc += sBx (pc is the address after the instruction)
	test         = 0x10 // if R[A] is false, pc += sBx (error if A is not a bool)
	get_field    = 0x11 // R[A] = fields[C](R[B])
	set_field    = 0x12 // set_field command: entity R[A], fields[B], value R[C]
	call_builtin = 0x13 // R[A] = builtin[B](R[A+1 ..= A+C])
	ret          = 0xFF
}

pub enum OpFormat {
	abc
	abx
	asbx
}

pub const sbx_bias = 32767

pub fn opcode_from(b u8) ?Opcode {
	return match b {
		0x01...0x13, 0xFF { unsafe { Opcode(b) } }
		else { none }
	}
}

pub fn (op Opcode) format() OpFormat {
	return match op {
		.loadk { .abx }
		.jmp, .test { .asbx }
		else { .abc }
	}
}

pub fn (op Opcode) name() string {
	return match op {
		.move { 'MOVE' }
		.loadk { 'LOADK' }
		.loadnil { 'LOADNIL' }
		.loadbool { 'LOADBOOL' }
		.add { 'ADD' }
		.sub { 'SUB' }
		.mul { 'MUL' }
		.div { 'DIV' }
		.mod { 'MOD' }
		.neg { 'NEG' }
		.not { 'NOT' }
		.eq { 'EQ' }
		.lt { 'LT' }
		.le { 'LE' }
		.jmp { 'JMP' }
		.test { 'TEST' }
		.get_field { 'GET_FIELD' }
		.set_field { 'SET_FIELD' }
		.call_builtin { 'CALL_BUILTIN' }
		.ret { 'RET' }
	}
}

@[inline]
pub fn encode_abc(op Opcode, a u8, b u8, c u8) u32 {
	return u32(u8(op)) | (u32(a) << 8) | (u32(b) << 16) | (u32(c) << 24)
}

@[inline]
pub fn encode_abx(op Opcode, a u8, bx u16) u32 {
	return u32(u8(op)) | (u32(a) << 8) | (u32(bx) << 16)
}

@[inline]
pub fn fits_sbx(sbx int) bool {
	return sbx >= -sbx_bias && sbx <= 65535 - sbx_bias
}

// An out-of-range offset is a compiler error; panic here instead of silently clipping it.
pub fn encode_asbx(op Opcode, a u8, sbx int) u32 {
	if !fits_sbx(sbx) {
		panic('sBx out of range: ${sbx}')
	}
	return encode_abx(op, a, u16(sbx + sbx_bias))
}

// The compiler guarantees validity; for an unknown byte use opcode_from.
@[inline]
pub fn decode_op(i u32) Opcode {
	return unsafe { Opcode(u8(i & 0xFF)) }
}

@[inline]
pub fn arg_a(i u32) u8 {
	return u8((i >> 8) & 0xFF)
}

@[inline]
pub fn arg_b(i u32) u8 {
	return u8((i >> 16) & 0xFF)
}

@[inline]
pub fn arg_c(i u32) u8 {
	return u8(i >> 24)
}

@[inline]
pub fn arg_bx(i u32) u16 {
	return u16(i >> 16)
}

@[inline]
pub fn arg_sbx(i u32) int {
	return int(i >> 16) - sbx_bias
}
