module protocol

import ecs
import math
import sim
import vscript

// script.* ve schema.script. Yükleme yalnız tick dışında olur: sunucu istekleri tek tek, step'ten ayrı işler
// (kilit yok); bu yöntemler komut kuyruğuna hiçbir şey itmez.

// Yüklü betiğin kaynak hash'i, handler adları, yolu, kaynağı ve son başarısız derlemenin hataları (Sim bunları saklamaz).
// Anahtar betik adı; list yalnız Sim'in yüklü adlarını dolaşır, sim.reset sonrası kalan kayıtlar görünmez.
// Tüm dizeler ve diziler V heap kopyalarıdır (istek arenasından bağımsız); yerine yazılırken ve unload'da free_meta bırakır.
// path boş: betik source ile yüklendi (script.reload yapılamaz). source her zaman saklanır: düzen göçünde başka betikler yeniden derlenir.
struct ScriptMeta {
	hash           string
	handlers       []string
	path           string
	source         string
	compile_errors []vscript.CompileError
}

// handlers öğeleri enum adı sabitleridir: yalnız dizi bırakılır.
fn free_meta(m ScriptMeta) {
	unsafe {
		m.hash.free()
		m.handlers.free()
		m.path.free()
		m.source.free()
		free_errors(m.compile_errors)
	}
}

fn free_errors(errs []vscript.CompileError) {
	unsafe {
		for e in errs {
			e.message.free()
			e.hint.free()
		}
		errs.free()
	}
}

fn clone_errors(errs []vscript.CompileError) []vscript.CompileError {
	mut out := []vscript.CompileError{cap: errs.len}
	for e in errs {
		out << vscript.CompileError{
			line:    e.line
			col:     e.col
			len:     e.len
			code:    e.code
			message: e.message.clone()
			hint:    e.hint.clone()
		}
	}
	return out
}

// Editör için salt okunur görünüm: dizeler sunucuya bakar (bir sonraki yeniden yüklemeye dek geçerli), hemen kopyalanmalı.
pub struct ScriptInfo {
pub:
	name     string
	path     string // boş: source ile yüklendi
	handlers int
	ok       bool // son derleme başarılı
	nerrors  int
}

// Yükleme sırasıyla yüklü betikler.
pub fn (s &Server) script_infos() []ScriptInfo {
	mut out := []ScriptInfo{cap: s.engine.script_count()}
	for i in 0 .. s.engine.script_count() {
		n := s.engine.script_name_at(i)
		m := s.script_meta[n] or { ScriptMeta{} }
		out << ScriptInfo{
			name:     n
			path:     m.path
			handlers: m.handlers.len
			ok:       m.compile_errors.len == 0
			nerrors:  m.compile_errors.len
		}
	}
	return out
}

// Son başarısız yeniden yüklemenin derleme hataları (başarıdan sonra boş); yüklü olmayan ad için boş. Dizeler sunucuya bakar.
pub fn (s &Server) script_compile_errors(name string) []vscript.CompileError {
	m := s.script_meta[name] or { return []vscript.CompileError{} }
	return m.compile_errors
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
	name := string_param(p, 'name')!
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
	return s.reload_script(name, src, file)
}

// script.reload {name}: betiğin yüklendiği yolu yeniden okur ve script.load ile aynı atomik yoldan geçirir.
fn (mut s Server) script_reload(p Val) !Val {
	only_keys(p, ['name'], 'params')!
	name := string_param(p, 'name')!
	if s.script_slot(name) < 0 {
		return invalid_params('no script named "${name}" is loaded; see script.list')
	}
	m := s.script_meta[name] or { ScriptMeta{} }
	if m.path == '' {
		return invalid_params('kaynakla yüklendi; script.load ile yeniden gönder')
	}
	// m.path yeniden yükleme sırasında bırakılabilir: yerel kopya.
	path := m.path.clone()
	src := load_scene_text(path) or {
		unsafe { path.free() }
		return io_error(m.path,
			'could not read file; check that the path exists and is readable, then retry script.reload')
	}
	defer {
		unsafe {
			src.free()
			path.free()
		}
	}
	return s.reload_script(name, src, path)
}

// Başka betiğin yeniden derlenmiş chunk'ı (ad Sim'in kendi dizesidir).
struct PendingChunk {
	name  string
	chunk vscript.Chunk
}

fn free_pending(pend []PendingChunk) {
	for pc in pend {
		mut c := pc.chunk
		free_chunk_arrays(mut c)
	}
	unsafe { pend.free() }
}

// Derleyicinin V heap kopyası olan ad ve alan dizeleri.
fn free_schema_strings(cs ecs.ComponentSchema) {
	unsafe {
		cs.name.free()
		for f in cs.fields {
			f.name.free()
			f.unit.free()
			f.desc.free()
		}
	}
}

// Yüklenmeyecek chunk: yeni bileşen dizeleri (define_component kendi kopyasını almıştır), redefined_owned ise yeniden tanım
// dizeleri (kayıt devraldıysa false) ve tüm diziler.
fn discard_chunk(mut chunk vscript.Chunk, free_redefined_strings bool) {
	for cs in chunk.components {
		free_schema_strings(cs)
	}
	if free_redefined_strings {
		for cs in chunk.redefined {
			free_schema_strings(cs)
		}
	}
	free_chunk_arrays(mut chunk)
}

fn (mut s Server) define_new(comps []ecs.ComponentSchema) ! {
	for cs in comps {
		id := s.define_component(cs.name, cs.fields)!
		assert id == cs.id, 'script.load: bileşen id uyuşmuyor (${id} != ${cs.id})'
	}
}

// Göç yapılmadan bırakılan eski alan dizisi kopyaları (dizeler kayıtta kalır).
fn free_old_fields(old_fields [][]ecs.FieldSchema) {
	for of in old_fields {
		unsafe { of.free() }
	}
	unsafe { old_fields.free() }
}

fn reload_failure(errs Val) Val {
	out := obj()
	out.set('ok', bool_val(false))
	out.set('script_id', null_val())
	out.set('errors', errs)
	out.set('migrated', arr())
	return out
}

// Son başarısız derlemenin hatalarını (yüklüyse) yerine koyar; eskileri bırakır.
fn (mut s Server) store_compile_errors(name string, errs []vscript.CompileError) {
	m := s.script_meta[name] or { return }
	s.script_meta[name] = ScriptMeta{
		...m
		compile_errors: clone_errors(errs)
	}
	free_errors(m.compile_errors)
}

// script.load ve script.reload'un tek atomik yolu (C2). src derlenir (CompileOpts{redefine: true}); düzeni değişen betik
// bileşenleri için önerilen kayıt kurulur, alanlarına başvuran DİĞER betikler kendi kaynaklarından yeni kayda göre
// yeniden derlenir. Herhangi bir derleme hatasında hiçbir şey değişmez ve hatalar (her biri kendi file'ıyla) döner.
// Aksi halde önce göç (yalnız düzen değiştiyse), sonra yeni bileşenler, sonra tüm chunk'lar Sim'e yüklenir (aynı ad
// yerinde değişir, script_id korunur). file hata konumudur: yoldan yüklendiyse yol (meta'ya path olarak da yazılır), yoksa ad.
// shortcut: göçten sonra yeni bileşen tanımı başarısız olursa (arena doldu) dünya göçmüş kalır; çakışma çıkmaması için
// eski chunk kaldırılır ve diğer betikler yüklenir; tanımları önceden ölçen Sim yardımcısı gerekince ekle.
fn (mut s Server) reload_script(name string, src string, file string) !Val {
	res := vscript.compile_with(name, src, s.reg(), vscript.CompileOpts{ redefine: true })
	mut chunk := res.chunk or {
		s.store_compile_errors(name, res.errors)
		errs := arr()
		for e in res.errors {
			errs.push(compile_error_val(file, e))
		}
		unsafe { res.errors.free() }
		return reload_failure(errs)
	}
	changed := chunk.redefined.len > 0
	if (changed || chunk.components.len > 0) && s.engine.recorder.is_active() {
		discard_chunk(mut chunk, true)
		return record_error('a recording is active; call record.stop before changing components')
	}
	if changed && s.editor_depth > 0 {
		discard_chunk(mut chunk, true)
		return rpc_error(code_busy, 'busy', hint_data('editör düzenlemesi sürüyor'))
	}

	mut proposed := ecs.Registry{}
	mut pend := []PendingChunk{}
	// Eski düzenin alan dizileri (dizeleriyle): göç başarılı olunca dizeler bırakılır. []string kullanılmaz: V dizeleri klonlar ve free() öğeleri de bırakır.
	mut old_fields := [][]ecs.FieldSchema{}
	if changed {
		proposed = s.reg().clone()
		for cs in chunk.redefined {
			proposed.redefine(cs.id, cs.fields) or {
				proposed.free()
				discard_chunk(mut chunk, true)
				return invalid_params(err.msg())
			}
		}
		mut ids := []u16{cap: chunk.redefined.len}
		old_fields = [][]ecs.FieldSchema{cap: chunk.redefined.len}
		for cs in chunk.redefined {
			ids << cs.id
			if oc := s.reg().component(cs.id) {
				old_fields << oc.fields.clone()
			}
		}
		errs := arr()
		mut nerr := 0
		for si in 0 .. s.engine.script_count() {
			n := s.engine.script_name_at(si)
			if n == name {
				continue
			}
			och := s.engine.script_chunk(n) or { continue }
			if !och.fields.any(it.comp in ids) {
				continue
			}
			m := s.script_meta[n] or {
				unsafe {
					ids.free()
					free_old_fields(old_fields)
				}
				free_pending(pend)
				proposed.free()
				discard_chunk(mut chunk, true)
				return invalid_params('script "${n}" uses a changed component but has no stored source; send it again with script.load')
			}
			mfile := if m.path == '' { n } else { m.path }
			r := vscript.compile_with(n, m.source, &proposed, vscript.CompileOpts{})
			mut nch := r.chunk or {
				for e in r.errors {
					errs.push(compile_error_val(mfile, e))
					nerr++
				}
				unsafe { r.errors.free() }
				continue
			}
			// Başka bir betik yeni bileşen tanımlayamaz (zaten yüklüydü); diziler yine de bırakılır.
			free_component_arrays(mut nch)
			pend << PendingChunk{
				name:  n
				chunk: nch
			}
		}
		unsafe { ids.free() }
		if nerr > 0 {
			free_pending(pend)
			proposed.free()
			free_old_fields(old_fields)
			discard_chunk(mut chunk, true)
			return reload_failure(errs)
		}
	}
	migrated := arr()
	if changed {
		s.engine.migrate_components(&proposed) or {
			free_pending(pend)
			proposed.free()
			free_old_fields(old_fields)
			discard_chunk(mut chunk, true)
			if err.code() == sim.err_record_active {
				return record_error('a recording is active; call record.stop before changing a component layout')
			}
			if err.code() == sim.err_component_budget {
				return rpc_error(code_component_budget, 'component budget', hint_data('${err.msg()}; the previous world is kept'))
			}
			return internal_error(err.msg())
		}
		// Kayıt yeni dizeleri devraldı (proposed klonu); eski düzenin dizeleri ve derleyicinin kullanılmayan adları bırakılır.
		for cs in chunk.redefined {
			migrated.push(str_val(cs.name))
			unsafe { cs.name.free() }
		}
		for of in old_fields {
			for f in of {
				unsafe {
					f.name.free()
					f.unit.free()
					f.desc.free()
				}
			}
			unsafe { of.free() }
		}
		unsafe { old_fields.free() }
		proposed.free()
		s.layout_gen++
		s.changes++
	}
	return s.finish_reload(name, src, file, mut chunk, mut pend, changed, migrated)
}

fn (mut s Server) load_pending(mut pend []PendingChunk) bool {
	mut all_ok := true
	for pc in pend {
		s.engine.load_script(pc.name, pc.chunk) or {
			mut c := pc.chunk
			free_chunk_arrays(mut c)
			all_ok = false
		}
	}
	unsafe { pend.free() }
	return all_ok
}

// Sim'in sakladığı ad dizesi (ring kayıtları ona bakar): yeniden yüklemede aynı dize yeniden kullanılır, sızıntı olmaz.
fn (s &Server) engine_name(name string) ?string {
	for i in 0 .. s.engine.script_count() {
		n := s.engine.script_name_at(i)
		if n == name {
			return n
		}
	}
	return none
}

fn (mut s Server) drop_script(name string) {
	_ = s.engine.unload_script(name)
	if m := s.script_meta[name] {
		s.script_meta.delete(name)
		free_meta(m)
	}
}

// reload_script'in göç sonrası yarısı: yeni bileşenler, diğer betiklerin yeni chunk'ları, betiğin kendisi, meta.
fn (mut s Server) finish_reload(name string, src string, file string, mut chunk vscript.Chunk, mut pend []PendingChunk, changed bool, migrated Val) !Val {
	existing := s.engine_name(name)
	s.define_new(chunk.components) or {
		if changed {
			// Göç oldu: eski chunk eski düzene bakar, kaldırılır; bağımlı betikler yeni düzenle yüklenir.
			_ = s.load_pending(mut pend)
			if existing != none {
				s.drop_script(name)
			}
		} else {
			free_pending(pend)
		}
		discard_chunk(mut chunk, false)
		return err
	}
	for cs in chunk.components {
		free_schema_strings(cs)
	}
	// Chunk'taki ad ve alan dizileri derleyicinin V heap kopyalarıdır; define_component kendi kopyasını aldı, bunlar bırakılır.
	free_component_arrays(mut chunk)
	pend_ok := s.load_pending(mut pend)
	// Sim adı (ve hata halkası) saklar: istek arenasındaki görünüm bir sonraki istekte bozulur; yeni ad kopyalanır.
	kname := existing or { name.clone() }
	// shortcut: bölge ayrılamazsa (ender bellek yetersizliği) chunk bırakılır, yeniden denemede yeniden derlenir.
	s.engine.load_script(kname, chunk) or {
		free_chunk_arrays(mut chunk)
		if existing == none {
			unsafe { kname.free() }
		} else if changed {
			s.drop_script(name)
		}
		if err.code() == sim.err_script_region {
			return internal_error(err.msg())
		}
		return invalid_params(err.msg())
	}
	mut hs := []string{cap: chunk.handlers.len}
	for h in chunk.handlers {
		hs << h.event.str()
	}
	old := s.script_meta[name] or { ScriptMeta{} }
	s.script_meta[name] = ScriptMeta{
		hash:     hash_val(source_hash(src)).str().clone()
		handlers: hs
		path:     if file == name { '' } else { file.clone() }
		source:   src.clone()
	}
	free_meta(old)
	if !pend_ok {
		return internal_error('script ${name} was reloaded but a dependent script could not be loaded; see script.list')
	}
	out := obj()
	out.set('ok', bool_val(true))
	out.set('script_id', num(f64(s.script_slot(name))))
	out.set('errors', arr())
	out.set('migrated', migrated)
	return out
}

fn (s &Server) script_slot(name string) int {
	for i in 0 .. s.engine.script_count() {
		if s.engine.script_name_at(i) == name {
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
	if m := s.script_meta[name] {
		s.script_meta.delete(name)
		free_meta(m)
	}
	return empty_object()
}

fn (s &Server) script_list() Val {
	list := arr()
	for i in 0 .. s.engine.script_count() {
		n := s.engine.script_name_at(i)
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
		o.set('path', if m.path == '' { null_val() } else { str_val(m.path) })
		errs := arr()
		for e in m.compile_errors {
			errs.push(compile_error_val(if m.path == '' { n } else { m.path }, e))
		}
		o.set('compile_errors', errs)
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
