module vscript

import cmd
import ecs
import math
import memory

const reg_count = 256

pub struct LogEntry {
pub:
	value Value
	line  u32
}

// Runtime error. message is a fixed template (no allocation); the detail is in the typed fields.
pub struct RuntimeError {
pub:
	line    u32
	col     u32
	code    ErrCode
	entity  ecs.EntityID
	message string
}

pub struct RunResult {
pub:
	ok  bool
	err ?RuntimeError
}

// The register file and the log buffer come from the caller's arena; run does not allocate.
// dt and tick are written by the caller before run.
pub struct Vm {
mut:
	// nil in a zero-valued Vm (a Sim whose script runtime is not set up yet); Vm.new sets it up before run.
	regs    &Value    = unsafe { nil }
	log_buf &LogEntry = unsafe { nil }
	log_cap u32
	fault   ecs.EntityID // the entity involved in a builtin error
pub mut:
	// Key mask (bit i = input_keys[i]); Sim writes it at the start of the script stage.
	input_mask  u8
	dt          f64
	tick        u64
	log_len     u32
	log_dropped u32 // number of records dropped while the log is full (not an error)
}

// The most bytes Vm.new takes from the arena (alignment padding included).
pub fn Vm.bytes_needed(log_capacity u32) u64 {
	return u64(reg_count) * 8 + u64(log_capacity) * u64(sizeof(LogEntry)) + 16
}

pub fn Vm.new(mut parent memory.LinearArena, log_capacity u32) ?Vm {
	m := parent.mark()
	regs := parent.alloc_aligned(u64(reg_count) * 8, 8) or {
		parent.rewind(m)
		return none
	}
	logs := parent.alloc_aligned(u64(log_capacity) * u64(sizeof(LogEntry)), 8) or {
		parent.rewind(m)
		return none
	}
	return Vm{
		regs:    unsafe { &Value(regs) }
		log_buf: unsafe { &LogEntry(logs) }
		log_cap: log_capacity
	}
}

pub fn (vm &Vm) log_at(i u32) LogEntry {
	if i >= vm.log_len {
		return LogEntry{}
	}
	return unsafe { vm.log_buf[i] }
}

pub fn (mut vm Vm) clear_log() {
	vm.log_len = 0
	vm.log_dropped = 0
}

// Runtime (non-compile) codes: the range e_type..e_bad_pc and the later-added e_capacity.
pub fn is_runtime(code ErrCode) bool {
	return (u8(code) >= u8(ErrCode.e_type) && u8(code) <= u8(ErrCode.e_bad_pc)) || code == .e_capacity
}

// Fixed message of a runtime error code; sim uses it to report commands rejected at the apply barrier.
pub fn err_message(code ErrCode) string {
	return match code {
		.e_type { msg_rt_type }
		.e_div_zero { msg_rt_div_zero }
		.e_missing_component { msg_rt_missing_component }
		.e_dead_entity { msg_rt_dead_entity }
		.e_fuel { msg_rt_fuel }
		.e_queue_full { msg_rt_queue_full }
		.e_bad_pc { msg_rt_bad_pc }
		.e_capacity { msg_rt_capacity }
		else { 'runtime error' }
	}
}

fn fail(mut q cmd.CommandQueue, mark u32, ch &Chunk, pc int, code ErrCode, entity ecs.EntityID) RunResult {
	q.truncate(mark)
	mut line := u32(0)
	mut col := u32(0)
	if pc >= 0 && pc < ch.lines.len && pc < ch.cols.len {
		line = ch.lines[pc]
		col = ch.cols[pc]
	}
	return RunResult{
		ok:  false
		err: RuntimeError{
			line:    line
			col:     col
			code:    code
			entity:  entity
			message: err_message(code)
		}
	}
}

@[inline]
fn is_num(v Value) bool {
	t := tag(v)
	return t == .f64_ || t == .i32_
}

@[inline]
fn num(v Value) f64 {
	if tag(v) == .i32_ {
		return f64(as_i32(v))
	}
	return as_f64(v)
}

struct ArithOut {
	v  Value
	st int // 0 ok, 1 type error, 2 division by zero
}

fn arith(op Opcode, a Value, b Value) ArithOut {
	if !is_num(a) || !is_num(b) {
		return ArithOut{val_nil, 1}
	}
	if tag(a) == .i32_ && tag(b) == .i32_ {
		x := as_i32(a)
		y := as_i32(b)
		if (op == .div || op == .mod) && y == 0 {
			return ArithOut{val_nil, 2}
		}
		r := match op {
			.add {
				i32(u32(x) + u32(y))
			}
			.sub {
				i32(u32(x) - u32(y))
			}
			.mul {
				i32(u32(x) * u32(y))
			}
			// y == -1: i32.min / -1 would overflow; the wrapped result is returned.
			.div {
				if y == -1 { i32(u32(0) - u32(x)) } else { x / y }
			}
			else {
				if y == -1 { i32(0) } else { x % y }
			}
		}

		return ArithOut{val_i32(r), 0}
	}
	x := num(a)
	y := num(b)
	r := match op {
		.add { x + y }
		.sub { x - y }
		.mul { x * y }
		.div { x / y }
		else { math.fmod(x, y) }
	}

	return ArithOut{val_f64(r), 0}
}

fn values_eq(a Value, b Value) bool {
	if is_num(a) && is_num(b) {
		return num(a) == num(b)
	}
	if tag(a) != tag(b) {
		return false
	}
	return u64(a) == u64(b)
}

fn unbox_field(typ ecs.FieldType, bits u64) Value {
	return match typ {
		.f32_ { val_f64(f64(math.f32_from_bits(u32(bits)))) }
		.i32_ { val_i32(i32(u32(bits))) }
		.bool_ { val_bool(bits & 1 != 0) }
		.entity { val_entity(ecs.EntityID(bits)) }
		.symbol { val_symbol(u32(bits)) }
	}
}

// Conversion to the field type; if it cannot convert, none (E_TYPE).
fn box_field(typ ecs.FieldType, v Value) ?u64 {
	t := tag(v)
	match typ {
		.f32_ {
			if is_num(v) {
				return u64(math.f32_bits(f32(num(v))))
			}
		}
		.i32_ {
			if t == .i32_ {
				return u64(u32(as_i32(v)))
			}
			if t == .f64_ {
				x := as_f64(v)
				if x == math.floor(x) && x >= -2147483648.0 && x <= 2147483647.0 {
					return u64(u32(i32(x)))
				}
			}
		}
		.bool_ {
			if t == .bool_ {
				return if as_bool(v) { u64(1) } else { u64(0) }
			}
		}
		.entity {
			if t == .entity {
				return u64(as_entity(v))
			}
		}
		.symbol {
			if t == .symbol {
				return u64(as_symbol(v))
			}
		}
	}

	return none
}

// Builtin ids are the order of vscript.builtins (vm_test checks this).
const b_abs = 0
const b_min = 1
const b_max = 2
const b_clamp = 3
const b_floor = 4
const b_sqrt = 5
const b_dt = 6
const b_tick = 7
const b_despawn = 8
const b_add = 9
const b_remove = 10
const b_has = 11
const b_log = 12
const b_key = 13
const b_clone = 14

// R[a] = builtin[id](R[a+1 ..= a+argc]). If there is an error, its code is returned; otherwise none.
fn (mut vm Vm) builtin(id int, a int, argc int, w &ecs.World, mut q cmd.CommandQueue, line u32) ?ErrCode {
	regs := vm.regs
	vm.fault = ecs.null_entity
	if a + argc >= reg_count {
		return .e_type
	}
	x := if argc >= 1 { unsafe { regs[a + 1] } } else { val_nil }
	match id {
		b_abs, b_floor, b_sqrt {
			if argc < 1 || !is_num(x) {
				return .e_type
			}
			n := num(x)
			r := match id {
				b_abs { math.abs(n) }
				b_floor { math.floor(n) }
				else { math.sqrt(n) }
			}

			unsafe {
				regs[a] = val_f64(r)
			}
		}
		b_min, b_max {
			y := if argc >= 2 { unsafe { regs[a + 2] } } else { val_nil }
			if argc < 2 || !is_num(x) || !is_num(y) {
				return .e_type
			}
			p := num(x)
			r := num(y)
			lo := if r < p { r } else { p }
			hi := if r < p { p } else { r }
			unsafe {
				regs[a] = val_f64(if id == b_min { lo } else { hi })
			}
		}
		b_clamp {
			lo := if argc >= 3 { unsafe { regs[a + 2] } } else { val_nil }
			hi := if argc >= 3 { unsafe { regs[a + 3] } } else { val_nil }
			if argc < 3 || !is_num(x) || !is_num(lo) || !is_num(hi) {
				return .e_type
			}
			n := num(x)
			r := if n < num(lo) {
				num(lo)
			} else if n > num(hi) {
				num(hi)
			} else {
				n
			}
			unsafe {
				regs[a] = val_f64(r)
			}
		}
		b_dt {
			unsafe {
				regs[a] = val_f64(vm.dt)
			}
		}
		b_tick {
			unsafe {
				regs[a] = val_f64(f64(vm.tick))
			}
		}
		b_despawn, b_add, b_remove, b_has, b_clone {
			if argc < 1 || tag(x) != .entity {
				return .e_type
			}
			e := as_entity(x)
			vm.fault = e
			if id == b_has {
				comp := if argc >= 2 { unsafe { regs[a + 2] } } else { val_nil }
				if argc < 2 || tag(comp) != .i32_ {
					return .e_type
				}
				unsafe {
					regs[a] = val_bool(w.has(e, u16(as_i32(comp))))
				}
				return none
			}
			if !w.is_alive(e) {
				return .e_dead_entity
			}
			mut c := cmd.Command{
				kind:   .despawn
				source: .script
				entity: e
			}
			if id == b_clone {
				c.kind = .clone
			} else if id != b_despawn {
				comp := if argc >= 2 { unsafe { regs[a + 2] } } else { val_nil }
				if argc < 2 || tag(comp) != .i32_ {
					return .e_type
				}
				c.kind = if id == b_add {
					cmd.CommandKind.add_component
				} else {
					cmd.CommandKind.remove_component
				}
				c.comp = u16(as_i32(comp))
			}
			if q.push(c) != .ok {
				return .e_queue_full
			}
			unsafe {
				regs[a] = val_nil
			}
		}
		b_key {
			if argc != 1 || tag(x) != .i32_ {
				return .e_type
			}
			unsafe {
				regs[a] = val_bool((vm.input_mask >> u8(as_i32(x) & 7)) & 1 == 1)
			}
		}
		b_log {
			if argc < 1 {
				return .e_type
			}
			if vm.log_len < vm.log_cap {
				unsafe {
					vm.log_buf[vm.log_len] = LogEntry{
						value: x
						line:  line
					}
				}
				vm.log_len++
			} else {
				vm.log_dropped++
			}
			unsafe {
				regs[a] = val_nil
			}
		}
		else {
			return .e_type
		}
	}

	return none
}

// Runs handler h. args are copied into the locals (parameters) starting at register 0.
// On error or fuel exhaustion the queue returns to its length at the start of run (atomic handler).
pub fn (mut vm Vm) run(ch &Chunk, h &Handler, args []Value, w &ecs.World, mut q cmd.CommandQueue, fuel u32) RunResult {
	mark := q.mark()
	regs := vm.regs
	nreg := if int(h.nregs) < reg_count { int(h.nregs) } else { reg_count }
	for i in 0 .. nreg {
		unsafe {
			regs[i] = val_nil
		}
	}
	for i in 0 .. args.len {
		if i >= reg_count {
			break
		}
		unsafe {
			regs[i] = args[i]
		}
	}
	mut pc := int(h.entry)
	mut left := fuel
	null_e := ecs.null_entity
	for {
		// The compiler ends every handler with ret; leaving the code means a corrupt chunk.
		if pc < 0 || pc >= ch.code.len {
			return fail(mut q, mark, ch, pc, .e_bad_pc, null_e)
		}
		if left == 0 {
			return fail(mut q, mark, ch, pc, .e_fuel, null_e)
		}
		left--
		at := pc
		ins := ch.code[pc]
		pc++
		a := int(arg_a(ins))
		b := int(arg_b(ins))
		c := int(arg_c(ins))
		match decode_op(ins) {
			.move {
				unsafe {
					regs[a] = regs[b]
				}
			}
			.loadk {
				bx := int(arg_bx(ins))
				if bx >= ch.consts.len {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				unsafe {
					regs[a] = ch.consts[bx]
				}
			}
			.loadnil {
				for i in 0 .. b {
					if a + i < reg_count {
						unsafe {
							regs[a + i] = val_nil
						}
					}
				}
			}
			.loadbool {
				unsafe {
					regs[a] = val_bool(b != 0)
				}
			}
			.add, .sub, .mul, .div, .mod {
				x := unsafe { regs[b] }
				y := unsafe { regs[c] }
				r := arith(decode_op(ins), x, y)
				if r.st != 0 {
					return fail(mut q, mark, ch, at, if r.st == 1 {
						ErrCode.e_type
					} else {
						ErrCode.e_div_zero
					}, null_e)
				}
				unsafe {
					regs[a] = r.v
				}
			}
			.neg {
				v := unsafe { regs[b] }
				if tag(v) == .i32_ {
					unsafe {
						regs[a] = val_i32(i32(u32(0) - u32(as_i32(v))))
					}
				} else if tag(v) == .f64_ {
					unsafe {
						regs[a] = val_f64(-as_f64(v))
					}
				} else {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
			}
			.not {
				v := unsafe { regs[b] }
				if tag(v) != .bool_ {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				unsafe {
					regs[a] = val_bool(!as_bool(v))
				}
			}
			.eq {
				unsafe {
					regs[a] = val_bool(values_eq(regs[b], regs[c]))
				}
			}
			.lt, .le {
				x := unsafe { regs[b] }
				y := unsafe { regs[c] }
				if !is_num(x) || !is_num(y) {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				r := if decode_op(ins) == .lt { num(x) < num(y) } else { num(x) <= num(y) }
				unsafe {
					regs[a] = val_bool(r)
				}
			}
			.jmp {
				pc += arg_sbx(ins)
			}
			.test {
				v := unsafe { regs[a] }
				if tag(v) != .bool_ {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				if !as_bool(v) {
					pc += arg_sbx(ins)
				}
			}
			.get_field {
				o := unsafe { regs[b] }
				if tag(o) != .entity || c >= ch.fields.len {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				e := as_entity(o)
				f := ch.fields[c]
				if !w.is_alive(e) {
					return fail(mut q, mark, ch, at, .e_dead_entity, e)
				}
				bits := w.get_field(e, f.comp, f.field) or {
					return fail(mut q, mark, ch, at, .e_missing_component, e)
				}
				unsafe {
					regs[a] = unbox_field(f.typ, bits)
				}
			}
			.set_field {
				o := unsafe { regs[a] }
				if tag(o) != .entity || b >= ch.fields.len {
					return fail(mut q, mark, ch, at, .e_type, null_e)
				}
				e := as_entity(o)
				f := ch.fields[b]
				if !w.is_alive(e) {
					return fail(mut q, mark, ch, at, .e_dead_entity, e)
				}
				if !w.has(e, f.comp) {
					return fail(mut q, mark, ch, at, .e_missing_component, e)
				}
				bits := box_field(f.typ, unsafe { regs[c] }) or {
					return fail(mut q, mark, ch, at, .e_type, e)
				}
				pr := q.push(cmd.Command{
					kind:   .set_field
					source: .script
					comp:   f.comp
					field:  f.field
					entity: e
					value:  bits
				})
				if pr != .ok {
					return fail(mut q, mark, ch, at, .e_queue_full, e)
				}
			}
			.call_builtin {
				if code := vm.builtin(b, a, c, w, mut q, if at < ch.lines.len { ch.lines[at] } else { u32(0) }) {
					return fail(mut q, mark, ch, at, code, vm.fault)
				}
			}
			.ret {
				return RunResult{
					ok: true
				}
			}
		}
	}
	return RunResult{
		ok: true
	}
}
