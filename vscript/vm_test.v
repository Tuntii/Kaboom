module vscript

import cmd
import ecs
import math
import memory

struct Env {
	region &u8
mut:
	w       ecs.World
	q       cmd.CommandQueue
	vm      Vm
	ent     ecs.EntityID
	spawned bool
}

fn new_env() Env {
	reg := ecs.core_registry() or { panic(err) }
	region := memory.reserve(1 << 20) or { panic('reserve') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	w := ecs.World.new(mut a, &reg, 16) or { panic('world') }
	q := cmd.CommandQueue.new(mut a, 64) or { panic('queue') }
	vm := Vm.new(mut a, 8) or { panic('vm') }
	return Env{
		region: region
		w:      w
		q:      q
		vm:     vm
	}
}

fn (mut en Env) close() {
	en.w.free()
	memory.release(en.region)
}

// One fully equipped entity per Env (capacity is small; eval is called many times).
fn (mut en Env) spawn_full() ecs.EntityID {
	if en.spawned {
		return en.ent
	}
	en.spawned = true
	e := en.w.spawn() or { panic('spawn') }
	for c in [ecs.transform_id, ecs.body_id, ecs.sprite_id] {
		assert en.w.add_component(e, c) == .ok
	}
	en.w.set_field(e, ecs.transform_id, 0, u64(math.f32_bits(f32(1.5))))
	en.ent = e
	return e
}

fn build(src string) Chunk {
	reg := ecs.core_registry() or { panic(err) }
	res := compile('t', src, &reg)
	assert res.errors.len == 0, '${res.errors}'
	return res.chunk or { panic('no chunk') }
}

fn (mut en Env) go(ch &Chunk, args []Value, fuel u32) RunResult {
	return en.vm.run(ch, &ch.handlers[0], args, &en.w, mut en.q, fuel)
}

// Runs the source with one entity; returns the log output.
fn (mut en Env) eval(body string) (RunResult, []Value) {
	e := en.spawn_full()
	ch := build('@event on_tick(e) {\n' + body + '\n}')
	en.vm.clear_log()
	r := en.go(&ch, [val_entity(e)], 10000)
	mut out := []Value{}
	for i in 0 .. en.vm.log_len {
		out << en.vm.log_at(i).value
	}
	return r, out
}

fn (mut en Env) one(expr string) Value {
	r, out := en.eval('log(${expr})')
	assert r.ok, '${r.err or { RuntimeError{} }}'
	assert out.len == 1
	return out[0]
}

fn test_arith_and_compare_f64() {
	mut en := new_env()
	defer { en.close() }
	assert as_f64(en.one('1 + 2')) == 3
	assert as_f64(en.one('7 / 2')) == 3.5
	assert as_f64(en.one('7 % 4')) == 3
	assert as_f64(en.one('2 - 5')) == -3
	assert as_f64(en.one('3 * 4')) == 12
	assert as_f64(en.one('-(2 + 1)')) == -3
	assert as_bool(en.one('1 < 2')) && !as_bool(en.one('2 < 1'))
	assert as_bool(en.one('2 <= 2')) && as_bool(en.one('3 > 2')) && as_bool(en.one('2 >= 2'))
	assert as_bool(en.one('1 == 1')) && as_bool(en.one('1 != 2')) && !as_bool(en.one('1 == 2'))
	assert as_bool(en.one('!false')) && !as_bool(en.one('!true'))
	assert as_bool(en.one('true && true')) && !as_bool(en.one('true && false'))
	assert as_bool(en.one('false || true')) && !as_bool(en.one('false || false'))
	// Different types are not equal; no error.
	assert !as_bool(en.one('nil == 0'))
	assert as_bool(en.one('nil == nil'))
	assert !as_bool(en.one('true == 1'))
	assert u64(en.one('0 / 0')) == u64(canon(math.nan()))
}

fn test_short_circuit_skips_rhs() {
	mut en := new_env()
	defer { en.close() }
	// If the right side ran, it would give a type error on 1 < true, not on e.Sprite.size ...
	assert !as_bool(en.one('false && (1 < true)'))
	assert as_bool(en.one('true || (1 < true)'))
}

fn test_control_flow() {
	mut en := new_env()
	defer { en.close() }
	r, out := en.eval('s := 0\nfor i in 0 .. 5 {\n s = s + i\n}\nlog(s)')
	assert r.ok && as_f64(out[0]) == 10
	r2, out2 :=
		en.eval('s := 0\nfor i in 0 .. 10 {\n if i == 3 {\n continue\n }\n if i == 6 {\n break\n }\n s = s + i\n}\nlog(s)')
	assert r2.ok && as_f64(out2[0]) == 0 + 1 + 2 + 4 + 5
	r3, out3 :=
		en.eval('x := 5\nif x < 3 {\n log(1)\n} else if x < 10 {\n log(2)\n} else {\n log(3)\n}')
	assert r3.ok && out3.len == 1 && as_f64(out3[0]) == 2
	r4, out4 := en.eval('n := 0\nfor n < 4 {\n n = n + 1\n}\nlog(n)\nreturn\nlog(99)')
	assert r4.ok && out4.len == 1 && as_f64(out4[0]) == 4
}

fn test_get_and_set_field() {
	mut en := new_env()
	defer { en.close() }
	e := en.spawn_full()
	ch := build('@event on_tick(e) {\n e.Body.vx = e.Transform.x * 2\n e.Sprite.shape = 1\n}')
	r := en.go(&ch, [val_entity(e)], 1000)
	assert r.ok
	assert en.q.len() == 2
	c := en.q.command(0)
	assert c.kind == .set_field && c.source == .script && c.comp == ecs.body_id && c.field == 0
	assert c.entity == e
	assert math.f32_from_bits(u32(c.value)) == f32(3.0)
	assert en.q.command(1).comp == ecs.sprite_id
	// The world is not affected by the write: the command is applied at the next barrier.
	assert en.w.get_field(e, ecs.body_id, 0) or { 99 } == 0
}

fn test_reads_see_tick_start() {
	mut en := new_env()
	defer { en.close() }
	r, out := en.eval('e.Transform.x = 9\nlog(e.Transform.x)')
	assert r.ok && as_f64(out[0]) == 1.5
	assert en.q.len() == 1
}

fn test_builtins_math() {
	mut en := new_env()
	defer { en.close() }
	en.vm.dt = 0.25
	en.vm.tick = 42
	assert as_f64(en.one('abs(-3)')) == 3
	assert as_f64(en.one('min(2, 5)')) == 2 && as_f64(en.one('max(2, 5)')) == 5
	assert as_f64(en.one('clamp(9, 0, 4)')) == 4 && as_f64(en.one('clamp(-9, 0, 4)')) == 0
	assert as_f64(en.one('clamp(2, 0, 4)')) == 2
	assert as_f64(en.one('floor(2.7)')) == 2 && as_f64(en.one('floor(-2.1)')) == -3
	assert as_f64(en.one('sqrt(9)')) == 3
	assert u64(en.one('sqrt(-1)')) == u64(canon(math.nan()))
	assert as_f64(en.one('dt()')) == 0.25
	assert as_f64(en.one('tick()')) == 42
}

fn test_builtins_commands() {
	mut en := new_env()
	defer { en.close() }
	r, out := en.eval('log(has(e, Sprite))\nremove(e, Sprite)\nadd(e, Wall)\ndespawn(e)')
	assert r.ok
	assert as_bool(out[0])
	assert en.q.len() == 3
	assert en.q.command(0).kind == .remove_component && en.q.command(0).comp == ecs.sprite_id
	assert en.q.command(1).kind == .add_component && en.q.command(1).comp == ecs.wall_id
	assert en.q.command(2).kind == .despawn
	for i in 0 .. 3 {
		assert en.q.command(u32(i)).source == .script
	}
	// has sees the tick-start state; remove has not been applied yet.
	r2, out2 := en.eval('remove(e, Sprite)\nlog(has(e, Sprite))\nlog(has(e, Wall))')
	assert r2.ok && as_bool(out2[0]) && !as_bool(out2[1])
}

fn test_builtin_ids_match_names() {
	assert builtins[b_abs].name == 'abs' && builtins[b_min].name == 'min'
	assert builtins[b_max].name == 'max' && builtins[b_clamp].name == 'clamp'
	assert builtins[b_floor].name == 'floor' && builtins[b_sqrt].name == 'sqrt'
	assert builtins[b_dt].name == 'dt' && builtins[b_tick].name == 'tick'
	assert builtins[b_despawn].name == 'despawn' && builtins[b_add].name == 'add'
	assert builtins[b_remove].name == 'remove' && builtins[b_has].name == 'has'
	assert builtins[b_log].name == 'log' && builtins[b_key].name == 'key'
}

fn test_key_reads_mask_bits() {
	mut en := new_env()
	defer { en.close() }
	en.vm.input_mask = 0b100101 // left, up, restart
	for i, k in input_keys {
		want := (en.vm.input_mask >> u8(i)) & 1 == 1
		assert as_bool(en.one("key('${k}')")) == want, k
	}
	en.vm.input_mask = 0
	assert !as_bool(en.one("key('left')"))
}

fn test_input_keys_match_input_fields() {
	assert ecs.input_fields().map(it.name) == input_keys
}

// Hand-built chunk: i32 operands do not come from the language surface.
fn mk_chunk(code []u32, consts []Value) Chunk {
	mut lines := []u32{}
	mut cols := []u32{}
	for i in 0 .. code.len {
		lines << u32(10 + i)
		cols << u32(3)
	}
	return Chunk{
		code:     code
		consts:   consts
		lines:    lines
		cols:     cols
		handlers: [Handler{
			entry: 0
			nregs: 8
		}]
	}
}

fn (mut en Env) bin(op Opcode, x Value, y Value) (RunResult, Value) {
	c := mk_chunk([encode_abx(.loadk, 0, 0), encode_abx(.loadk, 1, 1),
		encode_abc(op, 4, 0, 1), encode_abc(.call_builtin, 3, u8(b_log), 1),
		encode_abc(.ret, 0, 0, 0)], [x, y])
	en.vm.clear_log()
	r := en.go(&c, []Value{}, 100)
	v := if en.vm.log_len > 0 { en.vm.log_at(0).value } else { val_nil }
	return r, v
}

fn test_i32_semantics() {
	mut en := new_env()
	defer { en.close() }
	_, v := en.bin(.add, val_i32(2), val_i32(3))
	assert tag(v) == .i32_ && as_i32(v) == 5
	_, v2 := en.bin(.add, val_i32(2147483647), val_i32(1))
	assert as_i32(v2) == -2147483648
	_, v3 := en.bin(.mul, val_i32(65536), val_i32(65536))
	assert tag(v3) == .i32_ && as_i32(v3) == 0
	_, v4 := en.bin(.div, val_i32(7), val_i32(2))
	assert tag(v4) == .i32_ && as_i32(v4) == 3
	_, v5 := en.bin(.mod, val_i32(-7), val_i32(3))
	assert as_i32(v5) == -1
	_, v6 := en.bin(.div, val_i32(-2147483648), val_i32(-1))
	assert as_i32(v6) == -2147483648
	// Mixed: f64 result.
	_, v7 := en.bin(.add, val_i32(2), val_f64(0.5))
	assert tag(v7) == .f64_ && as_f64(v7) == 2.5
	_, v8 := en.bin(.eq, val_i32(2), val_f64(2.0))
	assert as_bool(v8)
	_, v9 := en.bin(.lt, val_i32(2), val_f64(2.5))
	assert as_bool(v9)
	_, v10 := en.bin(.eq, val_i32(0), val_nil)
	assert !as_bool(v10)
	// Division by zero.
	r, _ := en.bin(.div, val_i32(1), val_i32(0))
	assert !r.ok
	e := r.err or { panic('no error') }
	assert e.code == .e_div_zero && e.line == 12 && e.col == 3
	assert e.message.len > 0
	r2, _ := en.bin(.mod, val_i32(1), val_i32(0))
	assert (r2.err or { panic('') }).code == .e_div_zero
	// f64 division by zero is not an error.
	r3, v11 := en.bin(.div, val_f64(1), val_i32(0))
	assert r3.ok && math.is_inf(as_f64(v11), 1)
	// Type errors.
	r4, _ := en.bin(.add, val_i32(1), val_bool(true))
	assert (r4.err or { panic('') }).code == .e_type
	r5, _ := en.bin(.lt, val_nil, val_i32(1))
	assert (r5.err or { panic('') }).code == .e_type
}

fn test_neg_i32_wraps_and_not_strict() {
	mut en := new_env()
	defer { en.close() }
	mut c := mk_chunk([encode_abx(.loadk, 0, 0), encode_abc(.neg, 4, 0, 0),
		encode_abc(.call_builtin, 3, u8(b_log), 1), encode_abc(.ret, 0, 0, 0)], [
		val_i32(-2147483648),
	])
	r := en.go(&c, []Value{}, 100)
	assert r.ok && as_i32(en.vm.log_at(0).value) == -2147483648
	c2 := mk_chunk([encode_abx(.loadk, 0, 0), encode_abc(.not, 1, 0, 0),
		encode_abc(.ret, 0, 0, 0)], [val_i32(1)])
	r2 := en.go(&c2, []Value{}, 100)
	assert (r2.err or { panic('') }).code == .e_type
}

fn test_conditions_are_strict() {
	mut en := new_env()
	defer { en.close() }
	r, _ := en.eval('if 1 {\n log(1)\n}')
	assert (r.err or { panic('') }).code == .e_type
	r2, _ := en.eval('for 0 {\n }')
	assert (r2.err or { panic('') }).code == .e_type
	r3, _ := en.eval('log(1 && true)')
	assert (r3.err or { panic('') }).code == .e_type
}

fn test_type_error_on_write() {
	mut en := new_env()
	defer { en.close() }
	r, _ := en.eval('e.Sprite.size = 2\ne.Sprite.r = true')
	assert !r.ok
	e := r.err or { panic('') }
	assert e.code == .e_type && e.line == 3
	assert en.q.len() == 0, 'the first write must also be rolled back'
}

fn test_missing_and_dead() {
	mut en := new_env()
	defer { en.close() }
	e := en.w.spawn() or { panic('') }
	en.w.add_component(e, ecs.transform_id)
	ch := build('@event on_tick(e) {\n e.Transform.x = 1\n log(e.Sprite.size)\n}')
	r := en.go(&ch, [val_entity(e)], 100)
	er := r.err or { panic('') }
	assert er.code == .e_missing_component && er.entity == e && en.q.len() == 0
	// No component on the write either.
	ch2 := build('@event on_tick(e) {\n e.Sprite.size = 1\n}')
	r2 := en.go(&ch2, [val_entity(e)], 100)
	assert (r2.err or { panic('') }).code == .e_missing_component
	// Dead entity.
	assert en.w.despawn(e)
	r3 := en.go(&ch, [val_entity(e)], 100)
	assert (r3.err or { panic('') }).code == .e_dead_entity
	ch3 := build('@event on_tick(e) {\n despawn(e)\n}')
	r4 := en.go(&ch3, [val_entity(e)], 100)
	assert (r4.err or { panic('') }).code == .e_dead_entity
	// Field access on a value that is not an entity.
	r5 := en.go(&ch, [val_f64(1)], 100)
	assert (r5.err or { panic('') }).code == .e_type
}

fn test_fuel_out_truncates() {
	mut en := new_env()
	defer { en.close() }
	e := en.spawn_full()
	// A command queued earlier stays below the mark.
	assert en.q.push(cmd.Command{ kind: .despawn, source: .agent, entity: e }) == .ok
	ch := build('@event on_tick(e) {\n e.Sprite.size = 1\n for true {\n }\n}')
	r := en.go(&ch, [val_entity(e)], 500)
	assert !r.ok
	er := r.err or { panic('') }
	assert er.code == .e_fuel
	assert en.q.len() == 1
	// The next run is normal.
	ok := build('@event on_tick(e) {\n e.Sprite.size = 2\n}')
	r2 := en.go(&ok, [val_entity(e)], 500)
	assert r2.ok && en.q.len() == 2
	// The full budget is enough, one less is not: every instruction counts (LOADK, SET_FIELD and RET).
	n := ok.code.len
	en.q.truncate(1)
	assert en.go(&ok, [val_entity(e)], u32(n)).ok
	assert !en.go(&ok, [val_entity(e)], u32(n - 1)).ok
}

fn test_log_overflow_counted() {
	mut en := new_env()
	defer { en.close() }
	r, _ := en.eval('for i in 0 .. 12 {\n log(i)\n}')
	assert r.ok
	assert en.vm.log_len == 8 && en.vm.log_dropped == 4
	assert en.vm.log_at(7).line == 3
	assert as_f64(en.vm.log_at(7).value) == 7
}

fn test_queue_full_rolls_back() {
	mut en := new_env()
	defer { en.close() }
	e := en.spawn_full()
	ch := build('@event on_tick(e) {\n for i in 0 .. 100 {\n  e.Sprite.size = 1\n }\n}')
	r := en.go(&ch, [val_entity(e)], 100000)
	assert (r.err or { panic('') }).code == .e_queue_full
	assert en.q.len() == 0
}

fn test_vm_no_alloc() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: run with -d track_heap')
		return
	}
	mut en := new_env()
	defer { en.close() }
	e := en.spawn_full()
	ok :=
		build('@event on_tick(e) {\n x := e.Transform.x\n if x > 0 {\n  e.Body.vx = clamp(x * dt(), 0, 5)\n }\n log(x)\n has(e, Sprite)\n}')
	bad := build('@event on_tick(e) {\n e.Sprite.r = true\n}')
	spin := build('@event on_tick(e) {\n for true {\n }\n}')
	en.vm.dt = 0.5
	// The arr[..] slice of the [x]! array allocates on every call; the caller fills in place a []Value buffer
	// allocated at setup.
	mut arr := []Value{len: 1}
	arr[0] = val_entity(e)
	// Warm-up: the first calls must not do lazy initialization.
	_ = en.go(&ok, arr, 100)
	en.q.truncate(0)
	before := memory.heap_alloc_count()
	for i in 0 .. 10000 {
		r := en.go(&ok, arr, 100)
		assert r.ok
		en.q.truncate(0)
		en.vm.clear_log()
		if i % 100 == 0 {
			r2 := en.go(&bad, arr, 100)
			assert !r2.ok
			r3 := en.go(&spin, arr, 50)
			assert !r3.ok
		}
	}
	assert memory.heap_alloc_count() == before
}

// With 254 locals, the dt()/tick() call base lands on 255; regs[256] must not be read.
// An overread cannot be caught by behavior (dt/tick do not use the operand); this is only a correctness test (B3).
fn test_builtin_at_top_register() {
	mut en := new_env()
	defer { en.close() }
	en.vm.dt = 0.25
	en.vm.tick = 42
	mut lets := ''
	for i in 0 .. 254 {
		lets += 'v${i} := ${i}\n'
	}
	r, _ := en.eval(lets + 'v0 = dt()\nv1 = tick()\ne.Transform.x = v0\ne.Transform.y = v1')
	assert r.ok, '${r.err or { RuntimeError{} }}'
	assert en.q.len() == 2
	assert en.q.command(0).value == u64(math.f32_bits(f32(0.25)))
	assert en.q.command(1).value == u64(math.f32_bits(f32(42)))
}

// Broken chunk: code that ends without ret, an entry outside the code, and a jump out give E_BAD_PC; the queue
// is rolled back.
fn test_pc_out_of_range_is_error() {
	mut en := new_env()
	defer { en.close() }
	e := en.spawn_full()
	ends := mk_chunk([encode_abx(.loadk, 0, 0)], [val_f64(1)])
	r := en.go(&ends, [val_entity(e)], 100)
	assert !r.ok
	err := r.err or { panic('no error') }
	assert err.code == .e_bad_pc
	assert err.message == msg_rt_bad_pc
	assert err.line == 0
	mut entry := mk_chunk([encode_abc(.ret, 0, 0, 0)], []Value{})
	entry.handlers = [Handler{
		entry: 5
		nregs: 8
	}]
	assert (en.go(&entry, []Value{}, 100).err or { panic('no error') }).code == .e_bad_pc
	before := en.q.len()
	jump := mk_chunk([encode_abc(.call_builtin, 0, u8(b_despawn), 1), encode_asbx(.jmp, 0, 10)],
		[]Value{})
	rj := en.go(&jump, [val_nil, val_entity(e)], 100)
	assert (rj.err or { panic('no error') }).code == .e_bad_pc
	assert en.q.len() == before
}

fn test_clone_pushes_command_and_rejects_bad_args() {
	mut en := new_env()
	defer { en.close() }
	assert builtins[b_clone].name == 'clone'
	r, _ := en.eval('clone(e)')
	assert r.ok
	assert en.q.len() == 1 && en.q.command(0).kind == .clone && en.q.command(0).source == .script
	assert en.q.command(0).entity == en.ent
	// A non-entity argument gives E_TYPE; a dead template gives E_DEAD_ENTITY (the queue is rolled back).
	r2, _ := en.eval('clone(1)')
	assert (r2.err or { panic('') }).code == .e_type
	ch := build('@event on_tick(e) {\n clone(e)\n}')
	assert en.w.despawn(en.ent)
	r3 := en.go(&ch, [val_entity(en.ent)], 100)
	assert (r3.err or { panic('') }).code == .e_dead_entity
}
