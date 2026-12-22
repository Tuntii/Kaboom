module vscript

import os
import ecs

// Test component: the Health from the spec example.
struct Health {
	hp f32
}

fn build_reg() ecs.Registry {
	mut r := ecs.core_registry() or { panic(err) }
	r.register[Health]() or { panic(err) }
	return r
}

fn comp(src string) CompileResult {
	reg := build_reg()
	return compile('t', src, &reg)
}

// Golden: handler headers + disasm.
fn render_chunk(c Chunk) string {
	mut s := ''
	for h in c.handlers {
		s += 'handler ${h.event} with=${h.with} entry=${h.entry} nregs=${h.nregs} line=${h.line}\n'
	}
	return s + disasm(c)
}

fn first_err(src string) CompileError {
	res := comp(src)
	assert res.errors.len > 0, 'expected an error: ${src}'
	return res.errors[0]
}

fn check_err(src string, code ErrCode, line u32, col u32) CompileError {
	e := first_err(src)
	assert e.code == code, '${e.code} ${e.message}'
	assert e.line == line, '${e.code} ${e.message}'
	assert e.col == col, '${e.code} ${e.message}'
	return e
}

fn h(body string) string {
	return '@event on_tick(e) {\n${body}\n}'
}

// VSCRIPT_UPDATE_GOLDEN=1 writes missing or old .out files; they are then reviewed by hand.
fn test_disasm_goldens() {
	dir := os.join_path(os.dir(@FILE), 'testdata')
	update := os.getenv('VSCRIPT_UPDATE_GOLDEN') == '1'
	files := os.glob(os.join_path(dir, 'ok_*.vs')) or { panic(err) }
	assert files.len >= 7
	for f in files {
		src := os.read_file(f) or { panic(err) }
		res := comp(src)
		assert res.errors.len == 0, '${f}: ${res.errors}'
		ch := res.chunk or { panic('${f}: no chunk') }
		got := render_chunk(ch)
		out := f.replace('.vs', '.out')
		if update {
			os.write_file(out, got) or { panic(err) }
			continue
		}
		want := os.read_file(out) or { panic('${out} is missing') }
		assert got == want.replace('\r\n', '\n'), f
	}
}

fn test_field_table() {
	res := comp(os.read_file(os.join_path(os.dir(@FILE), 'testdata', 'ok_fields.vs')) or {
		panic(err)
	})
	ch := res.chunk or { panic('no chunk') }
	hid := u16(6) // Health, after the core components
	assert ch.fields[0] == FieldRef{
		comp:  hid
		field: 0
		typ:   .f32_
	}
	assert ch.handlers[0].with == [hid, ecs.sprite_id]
	assert ch.handlers[1].event == .on_collision
	assert ch.lines.len == ch.code.len
	assert ch.cols.len == ch.code.len
}

fn test_builtin_ids_stable() {
	names := builtins.map(it.name)
	assert names == ['abs', 'min', 'max', 'clamp', 'floor', 'sqrt', 'dt', 'tick', 'despawn', 'add',
		'remove', 'has', 'log', 'key', 'clone']
}

fn test_err_syntax() {
	e := check_err(h('    x := 1 +'), .e_syntax, 3, 1)
	assert e.code.name() == 'E_SYNTAX'
	check_err(h('    x := 1 2'), .e_syntax, 2, 12)
	check_err('x := 1', .e_syntax, 1, 1)
	check_err('', .e_syntax, 1, 1)
	check_err('@component Foo {}', .e_bad_component, 1, 12)
	check_err('x := 1\n@event on_tick(e) {}', .e_syntax, 1, 1)
}

fn test_err_bad_token() {
	e := check_err(h('    x := 1 # 2'), .e_bad_token, 2, 12)
	assert e.len == 1
	check_err(h('    x := "a"'), .e_bad_token, 2, 10)
}

fn test_err_unknown_component() {
	e := check_err(h('    hp := e.Healt.hp'), .e_unknown_component, 2, 13)
	assert e.len == 5
	assert e.hint == 'Health'
	w := check_err('@event on_tick(e) with Sprit {\n}', .e_unknown_component, 1, 24)
	assert w.hint == 'Sprite'
	check_err(h('    add(e, Bdy)'), .e_unknown_component, 2, 12)
}

fn test_err_unknown_field() {
	e := check_err(h('    hp := e.Health.pp'), .e_unknown_field, 2, 20)
	assert e.hint == 'hp'
}

fn test_err_readonly() {
	check_err(h('    e.Transform.prev_x = 1'), .e_readonly, 2, 17)
}

fn test_err_unknown_builtin() {
	e := check_err(h('    despawm(e)'), .e_unknown_builtin, 2, 5)
	assert e.hint == 'despawn'
}

fn test_err_arity() {
	check_err(h('    x := abs(1, 2)'), .e_arity, 2, 10)
	check_err(h('    x := dt(1)'), .e_arity, 2, 10)
}

fn test_err_undeclared() {
	check_err(h('    y = 1'), .e_undeclared, 2, 5)
	assert comp(h('    y')).errors.len == 1 // no extra "cannot be used as a statement" error
	e := check_err(h('    xx := 1\n    z := xy'), .e_undeclared, 3, 10)
	assert e.hint == 'xx'
}

fn test_err_shadow() {
	check_err(h('    x := 1\n    if x > 0 {\n        x := 2\n    }'), .e_shadow, 4, 9)
	check_err('@event on_collision(a, a) {\n}', .e_shadow, 1, 24)
	check_err(h('    for e in 0 .. 3 {\n    }'), .e_shadow, 2, 9)
}

fn test_err_bad_event() {
	e := check_err('@event on_tik(e) {\n}', .e_bad_event, 1, 8)
	assert e.hint == 'on_tick'
	check_err('@event on_collision(a) {\n}', .e_bad_event, 1, 8)
	check_err('@event on_tick(a, b) {\n}', .e_bad_event, 1, 8)
}

fn test_err_duplicate_with() {
	e := check_err('@event on_tick(e) with Transform, Body, Transform {\n}', .e_bad_event, 1, 41)
	assert e.message == "component 'Transform' is already in the 'with' list"
}

fn test_test_op_position_is_condition() {
	for src, want in {
		h('    if e.Transform.x > 0 {\n    }'):       [u32(2), 8]
		h('    for e.Transform.x > 0 {\n    }'):      [u32(2), 9]
		h('    if true {\n    } else if e.Transform.y > 0 {\n    }'): [u32(3), 15]
	} {
		res := comp(src)
		assert res.errors.len == 0, '${res.errors}'
		ch := res.chunk or { panic('no chunk') }
		mut found := false
		for i, ins in ch.code {
			if decode_op(ins) == .test && ch.lines[i] == want[0] && ch.cols[i] == want[1] {
				found = true
			}
		}
		assert found, 'TEST is not at the position of the condition: ${src}'
	}
}

fn test_err_outside_loop() {
	check_err(h('    break'), .e_outside_loop, 2, 5)
	check_err(h('    continue'), .e_outside_loop, 2, 5)
}

fn test_err_too_many_locals() {
	mut b := []string{}
	for i in 0 .. 300 {
		b << '    v${i} := 0'
	}
	// e=R0, v0..v254=R1..R255; no register is left for v255
	// the error is reported at the variable name (v255), not at the initializer
	check_err(h(b.join('\n')), .e_too_many_locals, 257, 5)
}

fn test_err_too_many_locals_in_for_range() {
	mut b := []string{}
	for i in 0 .. 254 {
		b << '    v${i} := 0'
	}
	b << '    for i in 0 .. 3 {'
	b << '    }'
	// e + 254 locals = 255 registers; the for loop needs 3 more: the error is at the loop variable name (line 256, column 9)
	check_err(h(b.join('\n')), .e_too_many_locals, 256, 9)
}

fn test_err_too_many_consts() {
	mut terms := []string{}
	for i in 0 .. 65537 {
		terms << '${i}'
	}
	line := '    log(${terms.join(' + ')})'
	col := u32(line.index('65536') or { 0 } + 1)
	check_err(h(line), .e_too_many_consts, 2, col)
}

fn test_err_too_many_fields() {
	reg := build_reg()
	mut c := new_compiler('', &reg)
	t := Token{.ident, 0, 0, 7, 3}
	for i in 0 .. 256 {
		assert c.field_ref(u16(i / 16), u16(i % 16), .f32_, t) == i
	}
	assert c.errors.len == 0
	assert c.field_ref(u16(0), u16(0), .f32_, t) == 0 // a repeated entry does not get a new slot
	c.field_ref(u16(16), u16(0), .f32_, t)
	assert c.errors.len == 1
	assert c.errors[0].code == .e_too_many_fields
	assert c.errors[0].line == 7
	assert c.errors[0].col == 3
}

fn test_err_jump_too_far() {
	body := '    if true {\n' + '        log(1)\n'.repeat(16500) + '    }'
	check_err(h(body), .e_jump_too_far, 2, 5)
}

fn test_err_too_deep() {
	src := h('    x := ' + '('.repeat(10000) + '1' + ')'.repeat(10000))
	e := first_err(src)
	assert e.code == .e_too_deep
	assert e.line == 2
	assert e.col == 266 // 257th '(' (the first is at column 10); 256 nested expressions fit
	assert e.message == 'expression nesting limit exceeded (256)'
	assert comp(src).errors.len == 1
}

fn test_err_too_deep_block() {
	// the handler block is depth 1; the { of the n-th if opens depth n+1, and the error is at the first token of the
	// next line
	deep := comp(h('    if true {\n'.repeat(400)))
	assert deep.errors.map(it.code) == [ErrCode.e_too_deep]
	e := deep.errors[0]
	assert e.line == 258 // 257th block: 1 handler + 256 ifs; the first if is on line 2
	assert e.col == 5
	assert e.message == 'block nesting limit exceeded (256)'
}

// Block and expression counters are separate: 200 parentheses inside 200 blocks exceed neither limit.
fn test_depth_counters_independent() {
	body := '    if true {\n'.repeat(200) + '    x := ' + '('.repeat(200) + '1' + ')'.repeat(200) + '\n' +
		'    }\n'.repeat(200)
	assert comp(h(body)).errors.len == 0
}

fn test_collects_multiple_errors() {
	src := '@event on_tick(e) {
    a := e.Healt.hp
    c := 1 + * 2
    break
}

@event on_spawn(e) {
    q = 1
}'
	res := comp(src)
	assert res.chunk == none
	assert res.errors.map('${it.code}@${it.line}:${it.col}') == [
		'e_unknown_component@2:12',
		'e_syntax@3:14',
		'e_outside_loop@4:5',
		'e_undeclared@8:5',
	]
}

fn test_error_cap() {
	src := h('    q = 1\n'.repeat(40))
	assert comp(src).errors.len == max_errors
}

fn test_lexer_error_message_empty_token() {
	l := new_lexer('')
	assert l.error_message(Token{.error, 0, 0, 1, 1}) != ''
}

// Review Focus 2: broken sources return an error; they never panic or read out of bounds.
fn test_compiler_fuzz_corpus() {
	dir := os.join_path(os.dir(@FILE), 'testdata')
	mut corpus := ['', '@', '@event', '@event on_tick', '@event on_tick(', '@event on_tick(e)',
		'@event on_tick(e) {', '"abc', '/* abc', '}}}}', '{{{{', 'x := 1', '\xff\xfe\x80',
		h('    x := ' + '('.repeat(10000)), h('    if true {\n'.repeat(5000)),
		h('    x := ' + '-'.repeat(10000) + '1'), h('    e' + '.Health'.repeat(500)),
		h('    for i in 0 .. {'), h('    for {'), h('    x := e.'),
		h('    log(,)'), h('    else {'), h('    add(e, 1)'),
		h('    e.Health.hp = = 1'), '@event on_tick(e) with {']
	mut b := []string{}
	for i in 0 .. 300 {
		b << '    v${i} := ${i}'
	}
	corpus << h(b.join('\n'))
	files := os.glob(os.join_path(dir, 'ok_*.vs')) or { panic(err) }
	mut seeds := []string{}
	for f in files {
		seeds << os.read_file(f) or { panic(err) }
	}
	for s in seeds {
		for n in 0 .. s.len {
			corpus << s[..n]
			corpus << s[..n] + s[n + 1..]
		}
	}
	// deterministic byte mutation with an LCG
	mut x := u32(12345)
	alphabet := '(){}.,:=+-*/%<>!&|@ \n\t0123456789abcdexyz_"#\xff'
	for s in seeds {
		for _ in 0 .. 300 {
			mut bs := s.bytes()
			for _ in 0 .. 3 {
				x = x * 1103515245 + 12345
				p := int((x >> 8) % u32(bs.len))
				x = x * 1103515245 + 12345
				bs[p] = alphabet[int((x >> 8) % u32(alphabet.len))]
			}
			corpus << bs.bytestr()
		}
	}
	for src in corpus {
		res := comp(src)
		has_chunk := res.chunk != none
		assert has_chunk != (res.errors.len > 0), src
		assert res.errors.len <= max_errors
		for e in res.errors {
			assert e.line >= 1 && e.col >= 1, src
			assert e.message != ''
		}
	}
}

// E_TOO_MANY_FIELDS end to end: 16 components x 16 fields = 256 distinct pairs; the 257th pair is Health.hp.

struct Wide0 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide1 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide2 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide3 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide4 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide5 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide6 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide7 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide8 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide9 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide10 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide11 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide12 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide13 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide14 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

struct Wide15 {
	a0 f32
	a1 f32
	a2 f32
	a3 f32
	a4 f32
	a5 f32
	a6 f32
	a7 f32
	a8 f32
	a9 f32
	a10 f32
	a11 f32
	a12 f32
	a13 f32
	a14 f32
	a15 f32
}

fn wide_reg() ecs.Registry {
	mut r := build_reg()
	r.register[Wide0]() or { panic(err) }
	r.register[Wide1]() or { panic(err) }
	r.register[Wide2]() or { panic(err) }
	r.register[Wide3]() or { panic(err) }
	r.register[Wide4]() or { panic(err) }
	r.register[Wide5]() or { panic(err) }
	r.register[Wide6]() or { panic(err) }
	r.register[Wide7]() or { panic(err) }
	r.register[Wide8]() or { panic(err) }
	r.register[Wide9]() or { panic(err) }
	r.register[Wide10]() or { panic(err) }
	r.register[Wide11]() or { panic(err) }
	r.register[Wide12]() or { panic(err) }
	r.register[Wide13]() or { panic(err) }
	r.register[Wide14]() or { panic(err) }
	r.register[Wide15]() or { panic(err) }
	return r
}

fn test_err_too_many_fields_from_source() {
	reg := wide_reg()
	mut lines := []string{}
	for c in 0 .. 16 {
		for f in 0 .. 16 {
			lines << '    log(e.Wide${c}.a${f})'
		}
	}
	// 256 distinct pairs fit
	assert compile('t', h(lines.join('\n')), &reg).errors.len == 0
	// the 257th pair is an error; the position is at the field-name token
	lines << '    log(e.Health.hp)'
	res := compile('t', h(lines.join('\n')), &reg)
	assert res.errors.len == 1, '${res.errors}'
	e := res.errors[0]
	assert e.code == .e_too_many_fields
	assert e.line == 258
	assert e.col == 18
	assert e.message == 'field table limit exceeded (256 distinct fields)'
}

// ---- M6b Task 5: @component ----

const health_src = "@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] armor i32 }\n@event on_tick(e) with Health { e.Health.hp = e.Health.hp - 1 }"

fn test_component_block_compiles_and_resolves() {
	reg := ecs.core_registry() or { panic(err) } // Health is not static here
	res := compile('t', health_src, &reg)
	assert res.errors.len == 0, '${res.errors}'
	ch := res.chunk or { panic('no chunk') }
	assert ch.components.len == 1
	cs := ch.components[0]
	assert cs.id == reg.count() && cs.name == 'Health' && cs.script
	assert cs.fields.len == 2
	assert cs.fields[0].min == 0 && cs.fields[0].max == 100 && cs.fields[0].unit == 'hp' && cs.fields[0].ranged
	assert cs.fields[1].typ == .i32_ && !cs.fields[1].ranged
	assert ch.handlers[0].with == [cs.id]
	assert ch.fields.all(it.comp == cs.id)
}

fn test_components_only_file_is_valid() {
	res := comp('@component Mana { mp f32 }')
	assert res.errors.len == 0, '${res.errors}'
	assert (res.chunk or { panic('') }).handlers.len == 0
}

fn test_component_attributes() {
	res := comp("@component C { a i32 @[min: -5, max: 5, readonly, desc: 'x y'] b bool c entity d symbol }")
	assert res.errors.len == 0, '${res.errors}'
	cs := (res.chunk or { panic('') }).components[0]
	assert cs.fields[0].min == -5 && cs.fields[0].max == 5 && cs.fields[0].readonly && cs.fields[0].desc == 'x y'
	assert cs.fields[1].typ == .bool_ && cs.fields[2].typ == .entity && cs.fields[3].typ == .symbol
}

fn test_two_components_in_file_see_each_other() {
	res := comp('@component A { x f32 }\n@component B { y f32 }\n@event on_tick(e) with A, B { e.B.y = e.A.x }')
	assert res.errors.len == 0, '${res.errors}'
	ch := res.chunk or { panic('') }
	assert ch.components.len == 2 && ch.components[1].id == ch.components[0].id + 1
}

fn test_err_bad_component() {
	e := check_err('@component Foo {\n    hp float\n}', .e_bad_component, 2, 8)
	assert e.message.contains('float')
	check_err('@component Foo {\n    hp f32\n    hp i32\n}', .e_bad_component, 3, 5)
	mut many := '@component Foo {\n'
	for i in 0 .. 17 {
		many += '    f${i} f32\n'
	}
	check_err(many + '}', .e_bad_component, 18, 5)
	check_err('@component Foo {\n    hp f32 @[mn: 0]\n}', .e_bad_component, 2, 14)
	check_err('@component Foo {\n    ok bool @[min: 0]\n}', .e_bad_component, 2, 15)
	check_err('@component Foo {\n    hp f32 @[min: 5, max: 1]\n}', .e_bad_component, 2, 5)
	check_err('@component Foo {\n    n i32 @[max: 99999999999]\n}', .e_bad_component, 1, 12)
}

fn test_err_component_bad_number() {
	// not min > max but a number error: E_SYNTAX at the number token
	e := check_err('@component Foo {\n    hp f32 @[min: 1e999]\n}', .e_syntax, 2, 19)
	assert e.message.contains('invalid number')
	assert comp('@component Foo {\n    hp f32 @[min: 1e999]\n}').errors.len == 1
}

fn test_err_component_syntax() {
	check_err("@component Foo {\n    hp f32 @[unit 'x']\n}", .e_syntax, 2, 19)
	check_err('@component Foo {\n    hp f32 @[unit: x]\n}', .e_syntax, 2, 20)
	check_err("@component Foo {\n    hp f32 @[unit: 'x\n}", .e_bad_token, 2, 20)
	check_err('@event on_tick(e) {\n    x := \'a\'\n}', .e_syntax, 2, 10)
}

fn test_err_component_conflict() {
	e := check_err('@component Transform { x f32 }', .e_component_conflict, 1, 12)
	assert e.len == 9
	mut reg := build_reg()
	reg.define('Mana', [ecs.default_field('mp', .f32_)]) or { panic(err) }
	// same layout as in the registry: no-op, not in the chunk, the name is resolved from the registry
	ok := compile('t', '@component Mana { mp f32 }\n@event on_tick(e) with Mana { e.Mana.mp = 1 }', &reg)
	assert ok.errors.len == 0, '${ok.errors}'
	assert (ok.chunk or { panic('') }).components.len == 0
	// different layout
	bad := compile('t', '@component Mana { mp i32 }', &reg)
	assert bad.errors.len == 1 && bad.errors[0].code == .e_component_conflict
	// same name twice, different layout
	dup := comp('@component A { x f32 }\n@component A { x i32 }')
	assert dup.errors.len == 1 && dup.errors[0].code == .e_component_conflict && dup.errors[0].line == 2
}

// ---- M6c Task 2: redefine mode ----

fn redef_reg() ecs.Registry {
	mut reg := ecs.core_registry() or { panic(err) }
	reg.define('Health', [ecs.default_field('hp', .f32_)]) or { panic(err) }
	return reg
}

const redef_src = '@component Health { hp f32 shield f32 }\n@event on_tick(e) with Health { e.Health.shield = e.Health.hp }'

fn test_redefine_mode_accepts_layout_change() {
	reg := redef_reg()
	id := reg.find('Health') or { panic('missing') }
	res := compile_with('t', redef_src, &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 0, '${res.errors}'
	ch := res.chunk or { panic('no chunk') }
	assert ch.components.len == 0
	assert ch.redefined.len == 1
	assert ch.redefined[0].id == id && ch.redefined[0].name == 'Health' && ch.redefined[0].script
	assert ch.redefined[0].fields.len == 2
	// shield is field 1 of the new layout
	assert ch.fields.any(it.comp == id && it.field == 1)
	assert ch.handlers[0].with == [id]
}

fn test_redefine_mode_metadata_only_change() {
	reg := redef_reg()
	res := compile_with('t', "@component Health { hp f32 @[unit: 'hp'] }", &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 0, '${res.errors}'
	assert (res.chunk or { panic('') }).redefined.len == 1
}

fn test_redefine_mode_same_layout_is_noop() {
	reg := redef_reg()
	res := compile_with('t', '@component Health { hp f32 }', &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 0, '${res.errors}'
	ch := res.chunk or { panic('') }
	assert ch.redefined.len == 0 && ch.components.len == 0
}

fn test_redefine_mode_static_name_conflicts() {
	reg := redef_reg()
	res := compile_with('t', '@component Transform { x f32 }', &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 1 && res.errors[0].code == .e_component_conflict
}

fn test_default_mode_still_conflicts() {
	reg := redef_reg()
	res := compile('t', '@component Health { hp f32 shield f32 }', &reg)
	assert res.errors.len == 1 && res.errors[0].code == .e_component_conflict
}

fn test_redefine_after_use_error() {
	reg := redef_reg()
	src := '@event on_tick(e) with Health { e.Health.hp = 1 }\n@component Health { hp f32 shield f32 }'
	res := compile_with('t', src, &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 1, '${res.errors}'
	e := res.errors[0]
	assert e.code == .e_redefine_after_use && e.line == 2 && e.col == 12 && e.len == 6
	assert e.message == msg_redefine_after_use
	// if the redefined component is not used, order does not matter: the block can come last without an error
	ok := compile_with('t', '@event on_tick(e) with Transform { e.Transform.x = 1 }\n@component Health { hp f32 shield f32 }', &reg, CompileOpts{ redefine: true })
	assert ok.errors.len == 0, '${ok.errors}'
}

fn test_redefine_duplicate_in_file() {
	reg := redef_reg()
	res := compile_with('t', '@component Health { hp f32 shield f32 }\n@component Health { hp i32 }', &reg, CompileOpts{ redefine: true })
	assert res.errors.len == 1 && res.errors[0].code == .e_component_conflict && res.errors[0].line == 2
}

fn redef_err(src string) []CompileError {
	reg := redef_reg()
	return compile_with('t', src, &reg, CompileOpts{ redefine: true }).errors
}

const redef_blk = '@component Health { hp f32 shield f32 }'

fn test_redefine_after_use_variants() {
	// only with
	assert redef_err('@event on_tick(e) with Health { }\n' + redef_blk)[0].code == .e_redefine_after_use
	// only builtins (has / add)
	assert redef_err('@event on_tick(e) { x := has(e, Health) }\n' + redef_blk)[0].code == .e_redefine_after_use
	assert redef_err('@event on_tick(e) { add(e, Health) }\n' + redef_blk)[0].code == .e_redefine_after_use
	// a handler that is not the first
	e := redef_err('@event on_tick(e) { }\n@event on_tick(e) with Health { }\n' + redef_blk)
	assert e.len == 1 && e[0].code == .e_redefine_after_use && e[0].line == 3
}

fn test_redefine_same_file_noop_then_different() {
	e := redef_err('@component Health { hp f32 }\n' + redef_blk)
	assert e.len == 1 && e[0].code == .e_component_conflict && e[0].line == 2
	// same layout twice: no error
	assert redef_err('@component Health { hp f32 }\n@component Health { hp f32 }').len == 0
}

fn test_redefine_readonly_enforced() {
	e := redef_err('@component Health { hp f32 @[readonly] }\n@event on_tick(e) with Health { e.Health.hp = 1 }')
	assert e.len == 1 && e[0].code == .e_readonly
}

// ---- Arena Task 1: key() ----

fn test_unknown_key_is_compile_error() {
	e := first_err(h("if key('jump') {\n log(1)\n}"))
	assert e.code == .e_unknown_key
	assert e.message == "unknown key 'jump'; valid: left, right, up, down, action, restart", e.message
	assert e.hint == 'up'
	e2 := first_err(h("if key('actoin') {\n log(1)\n}"))
	assert e2.code == .e_unknown_key
	assert e2.hint == 'action'
	// Non-literal argument.
	e3 := first_err(h('x := 1\nif key(x) {\n log(1)\n}'))
	assert e3.code == .e_type
	assert comp(h("if key('left') && !key('restart') {\n log(1)\n}")).errors.len == 0
}

fn test_key_compiles_to_index_const() {
	res := comp(h("log(key('action'))"))
	assert res.errors.len == 0
	ch := res.chunk or { panic('no chunk') }
	assert ch.consts.any(it == val_i32(4))
}

fn test_string_literal_elsewhere_still_syntax_error() {
	assert first_err(h("x := 'left'")).code == .e_syntax
	assert first_err(h("log('left')")).code == .e_syntax
}
