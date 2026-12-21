module vscript

import os
import ecs

const doc_begin = '<!-- vscript-reference:begin -->'
const doc_end = '<!-- vscript-reference:end -->'

fn doc_path() string {
	return os.join_path(os.dir(@FILE), '..', 'docs', 'vscript.md')
}

// docs/vscript.md içindeki üretilmiş bölüm reference.v çıktısıyla aynı olmalı.
// Yenilemek için: v -gc none -subsystem console -d regen_vscript_doc test vscript
fn test_doc_matches_table() {
	path := doc_path()
	doc := os.read_file(path) or { panic(err) }.replace('\r\n', '\n')
	b := doc.index(doc_begin) or { panic('docs/vscript.md: başlangıç işareti yok') }
	e := doc.index(doc_end) or { panic('docs/vscript.md: bitiş işareti yok') }
	want := render_reference_md()
	$if regen_vscript_doc ? {
		os.write_file(path, doc[..b + doc_begin.len] + '\n' + want + doc[e..]) or { panic(err) }
		return
	}
	got := doc[b + doc_begin.len..e].trim_left('\n')
	assert got == want, 'docs/vscript.md başvuru bölümü reference.v ile uyuşmuyor; yenilemek için: v -gc none -subsystem console -d regen_vscript_doc test vscript'
}

fn test_every_error_code_has_row() {
	mut n := 0
	$for v in ErrCode.values {
		n++
		assert error_docs.any(it.code.name() == v.name.to_upper()), 'hata kodu tabloda yok: ${v.name}'
	}
	assert error_docs.len == n, 'hata tablosunda fazla ya da çift satır var'
}

// Çalışma zamanı kodlarının satırı VM'in ürettiği mesajı gösterir (aynı msg_rt_ sabiti).
fn test_runtime_rows_match_vm_messages() {
	mut n := 0
	for d in error_docs {
		if (u8(d.code) >= u8(ErrCode.e_type) && u8(d.code) <= u8(ErrCode.e_bad_pc)) || d.code == .e_capacity {
			assert d.template != '' && d.template == err_message(d.code), '${d.code.name()}: şablon VM mesajıyla uyuşmuyor'
			n++
		} else {
			assert d.template == '', '${d.code.name()}: derleme kodunun şablonu compile_msgs\'ten gelir'
		}
	}
	assert n == 8
}

fn test_every_builtin_has_row() {
	for b in builtins {
		d := builtin_doc(b.name) or { panic('yerleşik tabloda yok: ${b.name}') }
		assert d.args.len == b.arity, '${b.name}: tip listesi arity ile uyuşmuyor'
	}
	for d in builtin_docs {
		assert builtins.any(it.name == d.name), 'tabloda derleyicide olmayan yerleşik: ${d.name}'
	}
}

fn test_events_match_compiler() {
	assert event_docs.len == event_names.len, 'olay tablosu derleyiciyle uyuşmuyor'
	for n in event_names {
		assert event_docs.any(it.name == n), 'olay tabloda yok: ${n}'
	}
}

fn test_every_opcode_has_row() {
	mut n := 0
	for i in 0 .. 256 {
		if op := opcode_from(u8(i)) {
			n++
			assert opcode_docs.any(it.op == op), 'opcode tabloda yok: ${op.name()}'
		}
	}
	assert opcode_docs.len == n, 'opcode tablosunda fazla ya da çift satır var'
}

// docs/vscript.md içindeki her ```v örneği M6a'da derlenebilmeli (yalnız çekirdek bileşenler).
fn test_doc_examples_compile() {
	doc := os.read_file(doc_path()) or { panic(err) }.replace('\r\n', '\n')
	reg := ecs.core_registry() or { panic(err) }
	mut n := 0
	for part in doc.split('```v\n')[1..] {
		end := part.index('```') or { panic('docs/vscript.md: kapanmayan örnek bloğu') }
		res := compile('doc', part[..end], &reg)
		assert res.errors.len == 0, 'docs/vscript.md örneği derlenmiyor: ${res.errors}\n${part[..end]}'
		n++
	}
	assert n >= 2, 'docs/vscript.md örnek bulunamadı'
}

// ---- B7: mesaj şablonları tek kaynak ----

// '{ad}' yer tutucularını '*' sayarak mesajın şablona uyup uymadığına bakar.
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
		k := msg.index_after(p, at + 1) or { return false } // yer tutucu boş kalamaz
		at = k + p.len
	}
	return true
}

// vscript dizinindeki tüm üretim kaynakları (test, errors.v ve reference.v hariç): yeni dosya taramadan kaçmaz.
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

// name, src içinde sözcük sınırıyla geçiyor mu (msg_undeclared, msg_undeclared_assign'ı saymaz).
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

// Derleyicideki her add_err/syntax çağrısı errors.v'deki bir şablonu kullanmalı (msg_ sabiti).
fn test_every_diagnostic_call_uses_declared_template() {
	dir := os.dir(@FILE)
	errs_src := os.read_file(os.join_path(dir, 'errors.v')) or { panic(err) }
	mut names := []string{}
	for l in errs_src.split_into_lines() {
		if l.starts_with('const msg_') && !l.starts_with('const msg_rt_') {
			names << l.all_after('const ').all_before(' ')
		}
	}
	assert names.len == compile_msgs.len, 'errors.v msg_ sabitleri ile compile_msgs uyuşmuyor'
	for n in names {
		assert errs_src.count(', ${n}}') == 1, 'şablon compile_msgs içinde tam bir kez olmalı: ${n}'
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
					from = k // syntax() içindeki aktarım; mesaj çağıranda denetlenir
					continue
				}
				assert call.contains('msg_') || call.contains('error_message('), '${f}: şablonsuz tanı mesajı: ${call}'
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
		assert used[n], 'bildirilmiş ama kullanılmayan şablon: ${n}'
	}
}

// Gerçek derleyici çıktısı, kodunun bildirilmiş şablonlarından birine uymalı.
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
			assert ok, 'mesaj bildirilmiş şablona uymuyor: ${er.code} "${er.message}"'
			seen[er.message] = true
		}
	}
	assert seen.len >= 15
}

fn test_fill_and_tmpl_matches() {
	assert fill('{a} ve {b}', 'a', '1', 'b', '2') == '1 ve 2'
	assert tmpl_matches('{ad} zaten var', 'x zaten var')
	assert !tmpl_matches('{ad} zaten var', 'x yok')
	assert tmpl_matches('sabit', 'sabit')
	assert !tmpl_matches('sabit', 'sabit ve fazlası')
	assert !tmpl_matches('sabit', 'önce sabit')
}

// Lexer.error_message'ın her dalı bildirilmiş bir e_bad_token şablonuna uymalı.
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
		assert compile_msgs.any(it.code == .e_bad_token && tmpl_matches(it.tmpl, msg)), 'lexer mesajı şablona uymuyor: "${msg}"'
	}
	l := new_lexer('x')
	msg := l.error_message(Token{})
	assert compile_msgs.any(it.code == .e_bad_token && tmpl_matches(it.tmpl, msg)), 'len 0 mesajı şablona uymuyor: "${msg}"'
}
