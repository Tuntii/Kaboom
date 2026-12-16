module vscript

import ecs

fn test_abc_roundtrip() {
	for op in [Opcode.move, .add, .get_field, .ret] {
		for t in [[u8(0), 0, 0], [u8(1), 2, 3], [u8(255), 255, 255], [u8(7), 0, 200]] {
			i := encode_abc(op, t[0], t[1], t[2])
			assert decode_op(i) == op
			assert arg_a(i) == t[0]
			assert arg_b(i) == t[1]
			assert arg_c(i) == t[2]
		}
	}
}

fn test_abx_roundtrip() {
	for bx in [u16(0), 1, 32767, 65535] {
		i := encode_abx(.loadk, 9, bx)
		assert decode_op(i) == .loadk
		assert arg_a(i) == 9
		assert arg_bx(i) == bx
	}
}

fn test_asbx_extremes() {
	// sBx = Bx - 32767: Bx 0 -> -32767, Bx 65535 -> 32768
	for sbx in [-32767, -1, 0, 1, 32768] {
		assert fits_sbx(sbx)
		i := encode_asbx(.jmp, 3, sbx)
		assert decode_op(i) == .jmp
		assert arg_a(i) == 3
		assert arg_sbx(i) == sbx
	}
	assert encode_asbx(.jmp, 0, -32767) >> 16 == 0
	assert encode_asbx(.jmp, 0, 32768) >> 16 == 65535
	assert !fits_sbx(-32768)
	assert !fits_sbx(32769)
}

fn test_opcode_numbers_are_stable() {
	assert u8(Opcode.move) == 0x01
	assert u8(Opcode.loadk) == 0x02
	assert u8(Opcode.call_builtin) == 0x13
	assert u8(Opcode.ret) == 0xFF
}

fn test_disasm_golden() {
	mut c := Chunk{}
	c.consts = [val_f64(0.0), val_f64(100.0), val_i32(7), val_bool(true), val_nil]
	c.fields = [
		FieldRef{
			comp:  1
			field: 0
			typ:   .i32_
		},
		FieldRef{
			comp:  2
			field: 1
			typ:   .f32_
		},
	]
	c.code = [
		encode_abc(.get_field, 1, 0, 0),
		encode_abx(.loadk, 2, 0),
		encode_abc(.le, 3, 1, 2),
		encode_asbx(.test, 3, 4),
		encode_abx(.loadk, 4, 1),
		encode_abc(.div, 5, 1, 4),
		encode_abc(.set_field, 0, 1, 5),
		encode_abc(.loadnil, 6, 1, 0),
		encode_abc(.loadbool, 8, 1, 0),
		encode_abc(.move, 9, 8, 0),
		encode_abc(.neg, 9, 9, 0),
		encode_abc(.call_builtin, 2, 3, 1),
		encode_asbx(.jmp, 0, -2),
		encode_abc(.ret, 0, 0, 0),
		u32(0x7E),
	]
	want := '0000 GET_FIELD    R1 R0 F0 ; comp=1 field=0 i32
0001 LOADK        R2 K0 ; 0.0
0002 LE           R3 R1 R2
0003 TEST         R3 +4 -> 0008
0004 LOADK        R4 K1 ; 100.0
0005 DIV          R5 R1 R4
0006 SET_FIELD    R0 F1 R5 ; comp=2 field=1 f32
0007 LOADNIL      R6 n=1
0008 LOADBOOL     R8 true
0009 MOVE         R9 R8
0010 NEG          R9 R9
0011 CALL_BUILTIN R2 fn=3 argc=1
0012 JMP          -2 -> 0011
0013 RET
0014 ??? 0x0000007e
'
	assert disasm(c) == want
}

fn test_handler_and_refs() {
	h := Handler{
		event: .on_collision
		with:  [u16(1), 2]
		entry: 4
		nregs: 6
		line:  12
	}
	assert h.event == .on_collision
	assert h.with.len == 2
	_ := ecs.FieldType.f32_
}
