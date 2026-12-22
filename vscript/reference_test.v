module vscript

import os
import ecs

const doc_begin = '<!-- vscript-reference:begin -->'
const doc_end = '<!-- vscript-reference:end -->'

fn doc_path() string {
	return os.join_path(os.dir(@FILE), '..', 'docs', 'vscript.md')
}

// The generated section of docs/vscript.md must match the reference.v output.
// To regenerate: v -gc none -subsystem console -d regen_vscript_doc test vscript
fn test_doc_matches_table() {
	path := doc_path()
	doc := os.read_file(path) or { panic(err) }.replace('\r\n', '\n')
	b := doc.index(doc_begin) or { panic('docs/vscript.md: no begin marker') }
	e := doc.index(doc_end) or { panic('docs/vscript.md: no end marker') }
	want := render_reference_md()
	$if regen_vscript_doc ? {
		os.write_file(path, doc[..b + doc_begin.len] + '\n' + want + doc[e..]) or { panic(err) }
		return
	}
	got := doc[b + doc_begin.len..e].trim_left('\n')
	assert got == want, 'the docs/vscript.md reference section does not match reference.v; to regenerate: v -gc none -subsystem console -d regen_vscript_doc test vscript'
}

fn test_every_error_code_has_row() {
	mut n := 0
	$for v in ErrCode.values {
		n++
		assert error_docs.any(it.code.name() == v.name.to_upper()), 'error code missing from the table: ${v.name}'
	}
	assert error_docs.len == n, 'error table has extra or duplicate rows'
}

// Runtime code rows show the message the VM produces (the same msg_rt_ constant).
fn test_runtime_rows_match_vm_messages() {
	mut n := 0
	for d in error_docs {
		if is_runtime(d.code) {
			assert d.template != '' && d.template == err_message(d.code), '${d.code.name()}: template does not match the VM message'
			n++
		} else {
			assert d.template == '', '${d.code.name()}: compile code templates come from compile_msgs'
		}
	}
	assert n == 8
}

fn test_every_builtin_has_row() {
	for b in builtins {
		d := builtin_doc(b.name) or { panic('builtin missing from the table: ${b.name}') }
		assert d.args.len == b.arity, '${b.name}: argument type list does not match the arity'
	}
	for d in builtin_docs {
		assert builtins.any(it.name == d.name), 'builtin in the table but not in the compiler: ${d.name}'
	}
}

fn test_events_match_compiler() {
	assert event_docs.len == event_names.len, 'event table does not match the compiler'
	for n in event_names {
		assert event_docs.any(it.name == n), 'event missing from the table: ${n}'
	}
}

fn test_every_opcode_has_row() {
	mut n := 0
	for i in 0 .. 256 {
		if op := opcode_from(u8(i)) {
			n++
			assert opcode_docs.any(it.op == op), 'opcode missing from the table: ${op.name()}'
		}
	}
	assert opcode_docs.len == n, 'opcode table has extra or duplicate rows'
}

// Every ```v example in docs/vscript.md must compile in M6a (core components only).
fn test_doc_examples_compile() {
	doc := os.read_file(doc_path()) or { panic(err) }.replace('\r\n', '\n')
	reg := ecs.core_registry() or { panic(err) }
	mut n := 0
	for part in doc.split('```v\n')[1..] {
		end := part.index('```') or { panic('docs/vscript.md: unclosed example block') }
		res := compile('doc', part[..end], &reg)
		assert res.errors.len == 0, 'docs/vscript.md example does not compile: ${res.errors}\n${part[..end]}'
		n++
	}
	assert n >= 2, 'no examples found in docs/vscript.md'
}

// ---- B7: message templates, one source ----

// Treats each '{name}' placeholder as '*' to check whether the message fits the template.
fn tmpl_matches(tmpl string, msg string) bool {
	mut parts := []string{}
	mut rest := tmpl
	for {
		i := rest.index('{') or { break }
		j := rest.index('}') or { break }
		parts << rest[..i]
		rest = rest[j + 1..]
	}
	parts << rest
	if parts.len == 1 {
		return msg == tmpl
	}
	if !msg.starts_with(parts[0]) || !msg.ends_with(parts.last()) {
		return false
	}
	mut at := parts[0].len
	for p in parts[1..] {
		k := msg.index_after(p, at + 1) or { return false } // a placeholder cannot be left empty
		at = k + p.len
	}
	return true
}

// All production sources in the vscript directory (except the tests, errors.v and reference.v): a new file
// cannot escape the scan.
fn scanned_sources(dir string) []string {
	mut out := []string{}
	for f in os.ls(dir) or { panic(err) } {
		if f.ends_with('.v') && !f.ends_with('_test.v') && f !in ['errors.v', 'reference.v'] {
			out << f
		}
	}
	assert out.len >= 5
	return out
}

// Whether name appears in src as a whole word (msg_undeclared does not match inside msg_undeclared_assign).
fn has_word(src string, name string) bool {
	mut from := 0
	for {
		i := src.index_after(name, from) or { return false }
		k := i + name.len
		if k >= src.len || !(src[k].is_letter() || src[k].is_digit() || src[k] == `_`) {
			return true
		}
		from = k
	}
	return false
}

// Every add_err/syntax call in the compiler must use a template from errors.v (msg_ constant).
fn test_every_diagnostic_call_uses_declared_template() {
	dir := os.dir(@FILE)
	errs_src := os.read_file(os.join_path(dir, 'errors.v')) or { panic(err) }
	mut names := []string{}
	for l in errs_src.split_into_lines() {
		if l.starts_with('const msg_') && !l.starts_with('const msg_rt_') {
			names << l.all_after('const ').all_before(' ')
		}
	}
	assert names.len == compile_msgs.len, 'msg_ constants in errors.v do not match compile_msgs'
	for n in names {
		assert errs_src.count(', ${n}}') == 1, 'template must appear exactly once in compile_msgs: ${n}'
	}
	mut used := map[string]bool{}
	mut calls := 0
	for f in scanned_sources(dir) {
		src := os.read_file(os.join_path(dir, f)) or { panic(err) }
		for key in ['.add_err(', '.syntax('] {
			mut from := 0
			for {
				i := src.index_after(key, from) or { break }
				mut depth := 1
				mut k := i + key.len
				for k < src.len && depth > 0 {
					match src[k] {
						`(` { depth++ }
						`)` { depth-- }
						else {}
					}
					k++
				}
				call := src[i..k]
				if call == ".add_err(t, code, msg, '')" {
					from = k // the pass-through inside syntax(); the message is checked at the caller
					continue
				}
				assert call.contains('msg_') || call.contains('error_message('), '${f}: diagnostic message without a template: ${call}'
				for n in names {
					if has_word(call, n) {
						used[n] = true
					}
				}
				calls++
				from = k
			}
		}
	}
	lex_src := os.read_file(os.join_path(dir, 'lexer.v')) or { panic(err) }
	for n in names {
		if has_word(lex_src, n) {
			used[n] = true
		}
	}
	assert calls > 20
	for n in names {
		assert used[n], 'declared but unused template: ${n}'
	}
}

// Real compiler output must match one of the declared templates for its code.
fn test_emitted_messages_match_templates() {
	reg := ecs.core_registry() or { panic(err) }
	srcs := [
		'@event on_tick(e) {\n    x := \n}',
		'@event on_tick(e) {\n    x := 1 2\n}',
		'@event on_tick(e) {\n    x := 99999999999999999999.5.5\n}',
		'@event x(e) {\n}',
		'e',
		'',
		'@event on_tick(e) {\n    1 + 2\n}',
		'@event on_tick(e) {\n    x := "a"\n}',
		'@event on_tick(e) {\n    x := /* a\n}',
		'@event on_tick(e) {\n    x := é\n}',
		'@event on_tick(e) {\n    x := $\n}',
		'@event on_tick(e) {\n    log(e.Nope.x)\n}',
		'@event on_tick(e) {\n    log(e.Transform.zz)\n}',
		'@event on_tick(e) {\n    e.Transform.prev_x = 1\n}',
		'@event on_tick(e) {\n    nope(1)\n}',
		'@event on_tick(e) {\n    log(1, 2)\n}',
		'@event on_tick(e) {\n    log(zz)\n}',
		'@event on_tick(e) {\n    zz = 1\n}',
		'@event on_tick(e) {\n    e := 1\n}',
		'@event on_tik(e) {\n}',
		'@event on_collision(a) {\n}',
		'@event on_tick(e) with Body, Body {\n}',
		'@event on_tick(e) {\n    break\n}',
		'@event on_tick(e) {\n    if true {\n        log(1)\n    }\n    ' + '('.repeat(300) + '1' + ')'.repeat(300) + '\n}',
		'@event on_tick(e) {\n' + '    if true {\n'.repeat(300),
	]
	mut seen := map[string]bool{}
	for src in srcs {
		for er in compile('t', src, &reg).errors {
			ok := compile_msgs.any(it.code == er.code && tmpl_matches(it.tmpl, er.message))
			assert ok, 'message does not match the declared template: ${er.code} "${er.message}"'
			seen[er.message] = true
		}
	}
	assert seen.len >= 15
}

fn test_fill_and_tmpl_matches() {
	assert fill('{a} and {b}', 'a', '1', 'b', '2') == '1 and 2'
	assert tmpl_matches('{name} already exists', 'x already exists')
	assert !tmpl_matches('{name} already exists', 'x is missing')
	assert tmpl_matches('constant', 'constant')
	assert !tmpl_matches('constant', 'constant and more')
	assert !tmpl_matches('constant', 'before constant')
}

// Every branch of Lexer.error_message must match a declared e_bad_token template.
fn test_lexer_error_messages_match_templates() {
	for src in ['"', "'x", '/*', '\xC3', '$'] {
		l := new_lexer(src)
		msg := l.error_message(Token{
			kind:  .error
			start: 0
			len:   1
			line:  1
			col:   1
		})
		assert compile_msgs.any(it.code == .e_bad_token && tmpl_matches(it.tmpl, msg)), 'lexer message does not match the template: "${msg}"'
	}
	l := new_lexer('x')
	msg := l.error_message(Token{})
	assert compile_msgs.any(it.code == .e_bad_token && tmpl_matches(it.tmpl, msg)), 'len 0 message does not match the template: "${msg}"'
}
