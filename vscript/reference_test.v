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
