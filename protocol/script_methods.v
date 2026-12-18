module protocol

import math
import sim
import vscript

// script.* ve schema.script. Yükleme yalnız tick dışında olur: sunucu istekleri tek tek, step'ten ayrı işler
// (kilit yok); bu yöntemler komut kuyruğuna hiçbir şey itmez.

// Yüklü betiğin kaynak hash'i ve handler adları (Sim bunları saklamaz). Anahtar betik adı; list yalnız
// Sim'in yüklü adlarını dolaşır, sim.reset sonrası kalan kayıtlar görünmez.
struct ScriptMeta {
	hash     string
	handlers []string
}

// shortcut: 64 bit FNV-1a, Sim durum hash'inin (sim/hash.v) sabitleriyle; kaynak kimliği için yeter, güvenlik amaçlı değil.
fn source_hash(src string) u64 {
	mut h := u64(0xcbf29ce484222325)
	for c in src.bytes() {
		h = (h ^ u64(c)) * u64(0x100000001b3)
	}
	return h
}

fn compile_error_val(file string, e vscript.CompileError) Val {
	o := obj()
	o.set('file', str_val(file))
	o.set('line', num(f64(e.line)))
	o.set('col', num(f64(e.col)))
	o.set('len', num(f64(e.len)))
	o.set('code', str_val(e.code.name()))
	o.set('message', str_val(e.message))
	o.set('hint', str_val(e.hint))
	return o
}

fn (mut s Server) script_load(p Val) !Val {
	// Sim ad'ı (ve hata halkası) saklar: istek arenasındaki görünüm bir sonraki istekte bozulur, kopya şart.
	name := string_param(p, 'name')!.clone()
	if name == '' {
		return invalid_params('name must not be empty')
	}
	mut file := name
	mut src := ''
	from_path := p.get('path') != none
	// Dosyadan okunan metin V heap'tedir ve işlev sonunda bırakılır; source istek arenasından gelir, serbest bırakılmaz.
	defer {
		if from_path {
			unsafe { src.free() }
		}
	}
	if from_path {
		if p.get('source') != none {
			return invalid_params('give either source or path, not both')
		}
		path := s.path_param(p)!
		// scene.load ile aynı yol kuralı: uzunluk sınırı, kök denetimi ve aynı okuyucu.
		if path.len > last_path_cap {
			return invalid_params('script path is longer than ${last_path_cap} bytes')
		}
		src = load_scene_text(path) or {
			return io_error(path,
				'could not read file; check that the path exists and is readable, then retry script.load')
		}
		file = path
	} else {
		src = string_param(p, 'source') or {
			return invalid_params('source (string) or path (string) is required')
		}
	}
	res := vscript.compile(name, src, s.reg())
	out := obj()
	mut chunk := res.chunk or {
		out.set('ok', bool_val(false))
		out.set('script_id', null_val())
		errs := arr()
		for e in res.errors {
			errs.push(compile_error_val(file, e))
		}
		out.set('errors', errs)
		return out
	}

	// Yeni bileşenler sırayla tanımlanır; kayıt aktifse ilk define 1008 ile henüz hiçbir şey yüklenmeden döner.
	// Derleyici yalnız 64 bileşen sınırını önceden denetler; geçici id'ler kayıtla aynı sırada atandığından eşleşmeli.
	// shortcut: 1015 ya da load_script hatası listenin ortasında olursa önceki bileşenler tanımlı kalır; yeniden denemede aynı düzen no-op'tur; tüm bileşenlerin yerini önceden ölçen Sim yardımcısı gerekince ekle
	for cs in chunk.components {
		id := s.define_component(cs.name, cs.fields) or {
			free_chunk_arrays(mut chunk)
			return err
		}
		assert id == cs.id, 'script.load: bileşen id uyuşmuyor (${id} != ${cs.id})'
	}
	// Chunk'taki ad ve alan dizileri derleyicinin V heap kopyalarıdır; define_component kendi kopyasını aldı, bunlar bırakılır.
	free_component_arrays(mut chunk)

	// shortcut: bölge ayrılamazsa derlenmiş chunk bırakılmaz (sızar), ender bellek yetersizliği; yeniden denemede yeniden derlenir.
	s.engine.load_script(name, chunk) or {
		if err.code() == sim.err_script_region {
			return internal_error(err.msg())
		}
		return invalid_params(err.msg())
	}
	mut hs := []string{}
	for h in chunk.handlers {
		hs << h.event.str()
	}
	s.script_meta[name] = ScriptMeta{
		hash:     hash_val(source_hash(src)).str().clone()
		handlers: hs
	}
	out.set('ok', bool_val(true))
	out.set('script_id', num(f64(s.script_slot(name))))
	out.set('errors', arr())
	return out
}

fn (s &Server) script_slot(name string) int {
	for i, n in s.engine.scripts() {
		if n == name {
			return i
		}
	}
	return -1
}

fn (mut s Server) script_unload(p Val) !Val {
	name := string_param(p, 'name')!
	if !s.engine.unload_script(name) {
		return invalid_params('no script named "${name}" is loaded; see script.list')
	}
	s.script_meta.delete(name)
	return empty_object()
}

fn (s &Server) script_list() Val {
	list := arr()
	for i, n in s.engine.scripts() {
		m := s.script_meta[n] or { ScriptMeta{} }
		o := obj()
		o.set('script_id', num(f64(i)))
		o.set('name', str_val(n))
		hs := arr()
		for h in m.handlers {
			hs.push(str_val(h))
		}
		o.set('handlers', hs)
		o.set('source_hash', str_val(m.hash))
		list.push(o)
	}
	return kv('scripts', list)
}

// Sonlu olmayan sayı JSON'da yazılamaz: "inf", "-inf", "nan" metni (null yalnız nil).
fn f64_val(x f64) Val {
	if math.is_nan(x) {
		return str_val('nan')
	}
	if math.is_inf(x, 1) {
		return str_val('inf')
	}
	if math.is_inf(x, -1) {
		return str_val('-inf')
	}
	return num(x)
}

fn script_value(v vscript.Value) Val {
	return match vscript.tag(v) {
		.f64_ { f64_val(vscript.as_f64(v)) }
		.bool_ { bool_val(vscript.as_bool(v)) }
		.i32_ { num(f64(vscript.as_i32(v))) }
		.entity { num(f64(u64(vscript.as_entity(v)))) }
		.symbol { num(f64(vscript.as_symbol(v))) }
		.nil { null_val() }
	}
}

fn (s &Server) script_errors(p Val) !Val {
	mut since := u64(0)
	if p.get('since_tick') != none {
		since = u64(int_param(p, 'since_tick', 0, 2_000_000_000)!)
	}
	list := arr()
	for r in s.engine.runtime_errors(since) {
		o := obj()
		o.set('tick', num(f64(r.tick)))
		o.set('script', str_val(r.script))
		o.set('kind', str_val(if r.kind == .info { 'info' } else { 'error' }))
		o.set('line', num(f64(r.line)))
		o.set('col', num(f64(r.col)))
		o.set('entity', num(f64(u64(r.entity))))
		if r.kind == .info {
			o.set('value', script_value(r.value))
		} else {
			o.set('code', str_val(r.code.name()))
		}
		o.set('message', str_val(r.message))
		list.push(o)
	}
	out := obj()
	out.set('errors', list)
	out.set('dropped', num(f64(s.engine.runtime_errors_dropped())))
	return out
}

// schema.script: reference.v tablolarının JSON görünümü (docs/vscript.md ile aynı kaynak).
fn schema_script() Val {
	out := obj()
	evs := arr()
	for e in vscript.event_docs {
		o := obj()
		o.set('name', str_val(e.name))
		o.set('params', str_val(e.params))
		o.set('desc', str_val(e.desc))
		evs.push(o)
	}
	out.set('events', evs)
	sts := arr()
	for d in vscript.stmt_docs {
		o := obj()
		o.set('syntax', str_val(d.syntax))
		o.set('desc', str_val(d.desc))
		sts.push(o)
	}
	out.set('statements', sts)
	exs := arr()
	for d in vscript.expr_docs {
		o := obj()
		o.set('prec', str_val(d.prec))
		o.set('syntax', str_val(d.syntax))
		o.set('desc', str_val(d.desc))
		exs.push(o)
	}
	out.set('expressions', exs)
	tys := arr()
	for d in vscript.type_docs {
		o := obj()
		o.set('name', str_val(d.name))
		o.set('desc', str_val(d.desc))
		tys.push(o)
	}
	out.set('types', tys)
	bs := arr()
	for i, b in vscript.builtins {
		mut d := vscript.BuiltinDoc{}
		for x in vscript.builtin_docs {
			if x.name == b.name {
				d = x
			}
		}
		o := obj()
		o.set('id', num(f64(i)))
		o.set('name', str_val(b.name))
		o.set('arity', num(f64(b.arity)))
		args := arr()
		for a in d.args {
			args.push(str_val(a))
		}
		o.set('args', args)
		o.set('ret', str_val(d.ret))
		o.set('desc', str_val(d.desc))
		bs.push(o)
	}
	out.set('builtins', bs)
	es := arr()
	for d in vscript.error_docs {
		o := obj()
		o.set('code', str_val(d.code.name()))
		o.set('template', str_val(d.template))
		o.set('desc', str_val(d.desc))
		es.push(o)
	}
	out.set('error_codes', es)
	ops := arr()
	for d in vscript.opcode_docs {
		o := obj()
		o.set('name', str_val(d.op.name()))
		o.set('value', num(f64(u8(d.op))))
		o.set('format', str_val(match d.op.format() {
			.abc { 'iABC' }
			.abx { 'iABx' }
			.asbx { 'iAsBx' }
		}))
		o.set('meaning', str_val(d.meaning))
		ops.push(o)
	}
	out.set('opcodes', ops)
	return out
}

// Chunk'taki derleyici kopyası bileşen tanımlarını bırakır; define_component kendi kopyasını almıştır.
fn free_component_arrays(mut chunk vscript.Chunk) {
	for cs in chunk.components {
		unsafe { cs.fields.free() }
	}
	unsafe { chunk.components.free() }
	chunk.components = []
	for cs in chunk.redefined {
		unsafe { cs.fields.free() }
	}
	unsafe { chunk.redefined.free() }
	chunk.redefined = []
}

// Yüklenemeyen chunk'ın tüm V heap dizilerini bırakır (define_component hatası; chunk'a kimse başvurmaz).
fn free_chunk_arrays(mut chunk vscript.Chunk) {
	free_component_arrays(mut chunk)
	unsafe {
		for h in chunk.handlers {
			h.with.free()
		}
		chunk.handlers.free()
		chunk.code.free()
		chunk.consts.free()
		chunk.fields.free()
		chunk.lines.free()
		chunk.cols.free()
	}
}
