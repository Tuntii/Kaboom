module vscript

fn const_str(v Value) string {
	return match tag(v) {
		.f64_ { '${as_f64(v)}' }
		.nil { 'nil' }
		.bool_ { '${as_bool(v)}' }
		.i32_ { '${as_i32(v)}i' }
		.entity { 'entity(${u64(as_entity(v))})' }
		.symbol { 'sym(${as_symbol(v)})' }
	}
}

fn field_str(c Chunk, idx u8) string {
	if int(idx) >= c.fields.len {
		return ''
	}
	f := c.fields[idx]
	return ' ; comp=${f.comp} field=${f.field} ${f.typ.name()}'
}

// Buyruk başına bir satır; golden testlerde kullanılır.
pub fn disasm(c Chunk) string {
	mut out := []string{}
	for pc, i in c.code {
		op := opcode_from(u8(i & 0xFF)) or {
			out << '${pc:04} ??? 0x${i:08x}'
			continue
		}
		a, b, cc := arg_a(i), arg_b(i), arg_c(i)
		args := match op {
			.move, .neg, .not { 'R${a} R${b}' }
			.loadk {
				k := int(arg_bx(i))
				'R${a} K${k}' + if k < c.consts.len { ' ; ${const_str(c.consts[k])}' } else { '' }
			}
			.loadnil { 'R${a} n=${b}' }
			.loadbool { 'R${a} ${b != 0}' }
			.add, .sub, .mul, .div, .mod, .eq, .lt, .le { 'R${a} R${b} R${cc}' }
			.jmp, .test {
				s := arg_sbx(i)
				target := pc + 1 + s
				lead := if op == .test { 'R${a} ' } else { '' }
				'${lead}${if s >= 0 { '+' } else { '' }}${s} -> ${target:04}'
			}
			.get_field { 'R${a} R${b} F${cc}' + field_str(c, cc) }
			.set_field { 'R${a} F${b} R${cc}' + field_str(c, b) }
			.call_builtin { 'R${a} fn=${b} argc=${cc}' }
			.ret { '' }
		}
		out << '${pc:04} ${op.name():-12} ${args}'.trim_right(' ')
	}
	return out.join('\n') + if out.len > 0 { '\n' } else { '' }
}
