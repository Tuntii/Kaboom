module vscript

import os
import ecs

// Test bileşeni: spec örneğindeki Health.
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

// Golden: handler başlığı + disasm.
fn render_chunk(c Chunk) string {
	mut s := ''
	for h in c.handlers {
		s += 'handler ${h.event} with=${h.with} entry=${h.entry} nregs=${h.nregs} line=${h.line}\n'
	}
	return s + disasm(c)
}

fn first_err(src string) CompileError {
	res := comp(src)
	assert res.errors.len > 0, 'hata bekleniyordu: ${src}'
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

// VSCRIPT_UPDATE_GOLDEN=1 eksik/eski .out dosyalarını yazar; çıktı elle gözden geçirilir.
fn test_disasm_goldens() {
	dir := os.join_path(os.dir(@FILE), 'testdata')
	update := os.getenv('VSCRIPT_UPDATE_GOLDEN') == '1'
	files := os.glob(os.join_path(dir, 'ok_*.vs')) or { panic(err) }
	assert files.len >= 7
	for f in files {
		src := os.read_file(f) or { panic(err) }
		res := comp(src)
		assert res.errors.len == 0, '${f}: ${res.errors}'
		ch := res.chunk or { panic('${f}: chunk yok') }
		got := render_chunk(ch)
		out := f.replace('.vs', '.out')
		if update {
			os.write_file(out, got) or { panic(err) }
			continue
		}
		want := os.read_file(out) or { panic('${out} yok') }
		assert got == want.replace('\r\n', '\n'), f
	}
}

fn test_field_table() {
	res := comp(os.read_file(os.join_path(os.dir(@FILE), 'testdata', 'ok_fields.vs')) or {
		panic(err)
	})
	ch := res.chunk or { panic('chunk yok') }
	hid := u16(6) // Health core bileşenlerinden sonra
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
		'remove', 'has', 'log']
}

fn test_err_syntax() {
	e := check_err(h('    x := 1 +'), .e_syntax, 3, 1)
	assert e.code.name() == 'E_SYNTAX'
	check_err(h('    x := 1 2'), .e_syntax, 2, 12)
	check_err('x := 1', .e_syntax, 1, 1)
	check_err('', .e_syntax, 1, 1)
	check_err('@component Foo {}', .e_syntax, 1, 1)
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
	assert comp(h('    y')).errors.len == 1 // ek "deyim olarak kullanılamaz" hatası yok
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

fn test_err_outside_loop() {
	check_err(h('    break'), .e_outside_loop, 2, 5)
	check_err(h('    continue'), .e_outside_loop, 2, 5)
}

fn test_err_too_many_locals() {
	mut b := []string{}
	for i in 0 .. 300 {
		b << '    v${i} := 0'
	}
	// e=R0, v0..v254=R1..R255; v255 için kayıtçı kalmaz
	check_err(h(b.join('\n')), .e_too_many_locals, 257, 13)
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
	assert c.field_ref(u16(0), u16(0), .f32_, t) == 0 // tekrar eden girdi yeni yer açmaz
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
	assert e.col == 265 // 256. '(' (ilki sütun 10)
	assert comp(src).errors.len == 1
	// iç içe bloklar da aynı sınıra takılır
	deep := comp(h('    if true {\n'.repeat(400)))
	assert deep.errors.map(it.code) == [ErrCode.e_too_deep]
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

// Review Focus 2: bozuk kaynaklar hata döner, asla panik ya da sınır dışı okuma olmaz.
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
	// deterministik LCG ile bayt değiştirme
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
