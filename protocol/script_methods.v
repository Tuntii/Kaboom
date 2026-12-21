module protocol

import ecs
import math
import sim
import vscript
import winfile

// script.* ve schema.script. Yükleme yalnız tick dışında olur: sunucu istekleri tek tek, step'ten ayrı işler
// (kilit yok); bu yöntemler komut kuyruğuna hiçbir şey itmez.

// Yüklü betiğin kaynak hash'i, handler adları, yolu, kaynağı ve son başarısız derlemenin hataları (Sim bunları saklamaz).
// Anahtar betik adı; list yalnız Sim'in yüklü adlarını dolaşır, sim.reset sonrası kalan kayıtlar görünmez.
// Tüm dizeler ve diziler V heap kopyalarıdır (istek arenasından bağımsız); yerine yazılırken ve unload'da free_meta bırakır.
// path boş: betik source ile yüklendi (script.reload yapılamaz). source her zaman saklanır: düzen göçünde başka betikler yeniden derlenir.
struct ScriptMeta {
mut:
	hash     string
	handlers []string
	path     string
	source   string
	// Son başarısız yeniden yüklemenin hataları; compile_error_files paralel dizidir: hatanın file'ı (boşsa betiğin kendi konumu).
	// Başka bir betik yüzünden reddedilen yeniden yüklemede o betiğin hataları ve file değerleri de buraya yazılır.
	compile_errors      []vscript.CompileError
	compile_error_files []string
	// İzleyici: stamp yüklenen (ya da derlenemeyip denenen) dosya damgası, seen önceki yoklamanınki (debounce);
	// retry: 1008/1017 ile reddedildi, sonraki yoklamada yeniden denenir; missing: dosya yok (betik yüklü kalır).
	stamp   winfile.FileStamp
	seen    winfile.FileStamp
	retry   bool
	missing bool
	// refusal: izleyici yeniden yüklemesinin neden beklediği (refusal_*; 0 yok); editör satırda gösterir. Başarı, derleme sonucu ya da
	// reddedilmeyen bir deneme siler. read_fails: art arda okunamayan yoklama sayısı (watch_read_tries dolunca damga değişene dek beklenir).
	refusal    u8
	read_fails u8
}

pub const refusal_none = u8(0)
pub const refusal_recording = u8(1) // 1008: kayıt sürüyor
pub const refusal_busy = u8(2) // 1017: editör düzenlemesi sürüyor
pub const refusal_budget = u8(3) // 1015: bileşen bütçesi aşıldı
pub const refusal_unreadable = u8(4) // dosya var ama okunamıyor

// İzleyicinin okunamayan dosyayı art arda deneme sayısı (250 ms aralıkla ~2 sn).
const watch_read_tries = u8(8)

// handlers öğeleri enum adı sabitleridir: yalnız dizi bırakılır. []string.free() öğeleri de bırakır (öğeler klondur).
// Meta yapıları işaretçidir: V, map'e yapı değeri yazarken/okurken her seferinde V heap'e geçici kopya ayırıp sızdırıyordu.
fn free_meta(m &ScriptMeta) {
	unsafe {
		m.hash.free()
		m.handlers.free()
		m.path.free()
		m.source.free()
		free_errors(m.compile_errors)
		m.compile_error_files.free()
	}
}

// Alanları ve yapının kendisini bırakır (map'ten çıkarıldıktan sonra).
fn release_meta(m &ScriptMeta) {
	free_meta(m)
	unsafe { free(m) }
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
	missing  bool // dosya yok (betik yüklü kalır)
	refusal  u8   // refusal_*: izleyici yeniden yüklemesi bekliyor
}

// Yükleme sırasıyla yüklü betikler.
pub fn (s &Server) script_infos() []ScriptInfo {
	mut out := []ScriptInfo{cap: s.engine.script_count()}
	for i in 0 .. s.engine.script_count() {
		out << s.script_info_at(i)
	}
	return out
}

// Yüklü betik sayısı; tahsis yok (editör boşta kareleri script_infos'un dizisini ayırmaz).
pub fn (s &Server) script_count() int {
	return s.engine.script_count()
}

// i. yüklü betiğin görünümü (yükleme sırası); tahsis yok, dizeler sunucuya bakar.
pub fn (s &Server) script_info_at(i int) ScriptInfo {
	n := s.engine.script_name_at(i)
	if m := s.script_meta[n] {
		return ScriptInfo{
			name:     n
			path:     m.path
			handlers: m.handlers.len
			ok:       m.compile_errors.len == 0
			nerrors:  m.compile_errors.len
			missing:  m.missing
			refusal:  m.refusal
		}
	}
	return ScriptInfo{
		name: n
		ok:   true
	}
}

// Son başarısız yeniden yüklemenin derleme hataları (başarıdan sonra boş); yüklü olmayan ad için boş. Dizeler sunucuya bakar.
pub fn (s &Server) script_compile_errors(name string) []vscript.CompileError {
	if m := s.script_meta[name] {
		return m.compile_errors
	}
	return []vscript.CompileError{}
}

// i. hatanın file'ı: başka betik yüzünden reddedildiyse o betiğin konumu, yoksa betiğin kendi yolu (ya da adı).
pub fn (s &Server) script_compile_error_file(name string, i int) string {
	if m := s.script_meta[name] {
		return script_error_file(name, m.path, m.compile_error_files, i)
	}
	return ''
}

// Hata listesinin JSON görünümü (her hata kendi file'ıyla). Ayrı işlev: m'nin alanlarına döngüde başvurmak ScriptMeta kopyasını
// her çağrıda V heap'e kaçırıp sızdırıyordu.
fn compile_errors_val(name string, path string, files []string, errs []vscript.CompileError) Val {
	out := arr()
	for ei in 0 .. errs.len {
		out.push(compile_error_val(script_error_file(name, path, files, ei), errs[ei]))
	}
	return out
}

fn script_error_file(name string, path string, files []string, i int) string {
	if i < files.len && files[i] != '' {
		return files[i]
	}
	return if path == '' { name } else { path }
}

// shortcut: 64 bit FNV-1a, Sim durum hash'inin (sim/hash.v) sabitleriyle; kaynak kimliği için yeter, güvenlik amaçlı değil.
fn source_hash(src string) u64 {
	mut h := u64(0xcbf29ce484222325)
	// src.bytes() her çağrıda kaynağın bir kopyasını ayırıp sızdırırdı: indeksle gezilir.
	for i in 0 .. src.len {
		h = (h ^ u64(src[i])) * u64(0x100000001b3)
	}
	return h
}

fn compile_error_val(file string, e vscript.CompileError) Val {
	o := obj()
	o.set('file', str_val(file))
	o.set('line', num(f64(e.line)))
	o.set('col', num(f64(e.col)))
	o.set('len', num(f64(e.len)))
	// name() her çağrıda yeni dize ayırır (to_upper); cJSON kopyaladığı için hemen bırakılır.
	code_name := e.code.name()
	o.set('code', str_val(code_name))
	unsafe { code_name.free() }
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
	// Damga içerikten ÖNCE alınır: okumayla yazım arasında kayan dosya sonraki yoklamada yeniden yüklenir.
	mut stamp := winfile.FileStamp{}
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
		stamp = winfile.file_stamp(path) or { winfile.FileStamp{} }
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
	return s.reload_script(name, src, file, from_path, stamp)
}

// Sabit dizi: satır içi dizi literali her istekte V heap'te ayrılırdı.
const script_reload_keys = ['name']

// script.reload {name}: betiğin yüklendiği yolu yeniden okur ve script.load ile aynı atomik yoldan geçirir.
fn (mut s Server) script_reload(p Val) !Val {
	only_keys(p, script_reload_keys, 'params')!
	name := string_param(p, 'name')!
	if s.script_slot(name) < 0 {
		return invalid_params('no script named "${name}" is loaded; see script.list')
	}
	// Yerel kopya: yeniden yükleme meta'yı (ve yolunu) bırakabilir.
	path := s.meta_path(name)
	if path == '' {
		return invalid_params('kaynakla yüklendi; script.load ile yeniden gönder')
	}
	stamp := winfile.file_stamp(path) or { winfile.FileStamp{} }
	src := load_scene_text(path) or {
		e := io_error(path,
			'could not read file; check that the path exists and is readable, then retry script.reload')
		unsafe { path.free() }
		return e
	}
	defer {
		unsafe {
			src.free()
			path.free()
		}
	}
	return s.reload_script(name, src, path, true, stamp)
}

// Betiğin kayıtlı yolunun kopyası; yoksa ya da kaynakla yüklendiyse ''.
fn (s &Server) meta_path(name string) string {
	if m := s.script_meta[name] {
		return m.path.clone()
	}
	return ''
}

// Derleme sonucunu parçalar: CompileResult'a or bloğunda başvurmak sonucu her çağrıda V heap'e kaçırıp sızdırıyordu.
fn compile_parts(name string, src string, reg &ecs.Registry, redefine bool) (?vscript.Chunk, []vscript.CompileError) {
	res := vscript.compile_with(name, src, reg, vscript.CompileOpts{ redefine: redefine })
	return res.chunk, res.errors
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

// Hata listesini (ve paralel file dizisini) yerine koyar; eski liste bırakılır. errs ve files'ın sahipliği meta'ya geçer.
fn (mut s Server) set_compile_errors(name string, errs []vscript.CompileError, files []string) {
	if mut m := s.script_meta[name] {
		old_errs := m.compile_errors
		old_files := m.compile_error_files
		m.compile_errors = errs
		m.compile_error_files = files
		free_errors(old_errs)
		unsafe { old_files.free() }
	} else {
		free_errors(errs)
		unsafe { files.free() }
	}
}

// Betiğin kendi derleme hatalarını (errs, boş olabilir) kopyalayarak saklar; file'lar betiğin kendi konumudur.
// Boş dizi değerleri `[]T{}` ile değil sıfırlanarak kurulur (`[]T{}` her çalışmada V heap'e küçük bir tampon ayırıp sızdırır).
fn (mut s Server) store_compile_errors(name string, errs []vscript.CompileError) {
	if mut m := s.script_meta[name] {
		old_errs := m.compile_errors
		old_files := m.compile_error_files
		if errs.len > 0 {
			m.compile_errors = clone_errors(errs)
		} else {
			unsafe { vmemset(&m.compile_errors, 0, int(sizeof(m.compile_errors))) }
		}
		unsafe { vmemset(&m.compile_error_files, 0, int(sizeof(m.compile_error_files))) }
		free_errors(old_errs)
		unsafe { old_files.free() }
	}
}

// Başarılı kendi derlemesinden sonra eski hatalar kalmasın (yeniden yükleme başka nedenle reddedilse bile).
fn (mut s Server) clear_compile_errors(name string) {
	if mut m := s.script_meta[name] {
		if m.compile_errors.len > 0 {
			old_errs := m.compile_errors
			old_files := m.compile_error_files
			unsafe {
				vmemset(&m.compile_errors, 0, int(sizeof(m.compile_errors)))
				vmemset(&m.compile_error_files, 0, int(sizeof(m.compile_error_files)))
			}
			free_errors(old_errs)
			unsafe { old_files.free() }
		}
	}
}

// Reddedilen yeniden yüklemenin tüm geçici sahipliklerini bırakır (hiçbir şey değişmemiştir).
fn abort_reload(mut chunk vscript.Chunk, mut proposed ecs.Registry, pend []PendingChunk, old_fields [][]ecs.FieldSchema) {
	free_pending(pend)
	free_old_fields(old_fields)
	proposed.free()
	discard_chunk(mut chunk, true)
}

// script.load ve script.reload'un tek atomik yolu (C2). Aynı adla yüklü betik yeniden yüklenirken src
// CompileOpts{redefine: true} ile derlenir: düzeni değişen betik bileşenleri için önerilen kayıt (proposed) kurulur,
// yeni bileşenler de ona eklenir; BAŞKA yüklü her betik kayıtlı kaynağından proposed'a göre yeniden derlenir (bildirimi
// eski düzende kalan betik E_COMPONENT_CONFLICT alır). Yeni ad yeniden tanım yapamaz. Tüm derlemeler ve chunk
// denetimleri (Sim.check_chunk) ilk değişiklikten ÖNCE biter: herhangi biri başarısızsa hiçbir şey değişmez ve hatalar
// (her biri kendi file'ıyla) döner. Sonra göç (Sim.migrate_components: sığmazsa hiçbir şey değişmez), diğer chunk'lar ve
// betiğin kendisi yerinde yüklenir (script_id korunur). file hata konumudur; from_path ise meta'ya path olarak da yazılır.
fn (mut s Server) reload_script(name string, src string, file string, from_path bool, stamp winfile.FileStamp) !Val {
	loaded := s.script_slot(name) >= 0
	// key() kullanan betik derlenmeden önce Input tanımlanır (agent ve editör yolu da): aksi halde girdi varlığı kurulamazdı.
	if src.contains('key(') {
		if id := s.reg().find(ecs.input_name) {
			if !s.input_layout_ok(id) {
				// Düzen farklı: key() yanlış alanı okurdu; betik yüklenmez.
				cerrs := [
					vscript.CompileError{
						line:    1
						col:     1
						code:    .e_component_conflict
						message: "'Input' bileşeni zaten tanımlı ve düzeni farklı; key() için düzen: left, right, up, down, action, restart (hepsi bool)".clone()
						hint:    ''.clone()
					},
				]
				s.store_compile_errors(name, cerrs)
				errs := arr()
				errs.push(compile_error_val(file, cerrs[0]))
				free_errors(cerrs)
				return reload_failure(errs)
			}
		} else {
			s.ensure_input()!
		}
	}
	opt_chunk, cerrs := compile_parts(name, src, s.reg(), loaded)
	mut chunk := opt_chunk or {
		s.store_compile_errors(name, cerrs)
		errs := arr()
		for ei in 0 .. cerrs.len {
			errs.push(compile_error_val(file, cerrs[ei]))
		}
		free_errors(cerrs)
		return reload_failure(errs)
	}
	s.clear_compile_errors(name)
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
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return invalid_params(err.msg())
			}
		}
		// Yeni bileşenler de önerilen kayda eklenir: bütçe/sınır hatası ilk değişiklikten önce görünür.
		for cs in chunk.components {
			id := proposed.define(cs.name, cs.fields) or {
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return rpc_error(code_component_budget, 'component budget', hint_data(err.msg()))
			}
			assert id == cs.id, 'script.load: bileşen id uyuşmuyor (${id} != ${cs.id})'
		}
		old_fields = [][]ecs.FieldSchema{cap: chunk.redefined.len}
		for cs in chunk.redefined {
			if oc := s.reg().component(cs.id) {
				old_fields << oc.fields.clone()
			}
		}
		s.engine.check_chunk(name, chunk, &proposed) or {
			abort_reload(mut chunk, mut proposed, pend, old_fields)
			return invalid_params(err.msg())
		}
		errs := arr()
		mut dep_errs := []vscript.CompileError{cap: vscript.max_errors}
		mut dep_files := []string{cap: vscript.max_errors}
		count := s.engine.script_count()
		pend = []PendingChunk{cap: count}
		for si in 0 .. count {
			n := s.engine.script_name_at(si)
			if n == name {
				continue
			}
			m := s.script_meta[n] or {
				free_errors(dep_errs)
				unsafe { dep_files.free() }
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return invalid_params('script "${n}" has no stored source; send it again with script.load before changing a component layout')
			}
			mfile := if m.path == '' { n } else { m.path }
			r := vscript.compile_with(n, m.source, &proposed, vscript.CompileOpts{})
			mut nch := r.chunk or {
				for e in r.errors {
					if dep_errs.len < vscript.max_errors {
						errs.push(compile_error_val(mfile, e))
						dep_errs << vscript.CompileError{
							line:    e.line
							col:     e.col
							len:     e.len
							code:    e.code
							message: e.message.clone()
							hint:    e.hint.clone()
						}
						dep_files << mfile
					}
				}
				free_errors(r.errors)
				continue
			}
			s.engine.check_chunk(n, nch, &proposed) or {
				discard_chunk(mut nch, true)
				free_errors(dep_errs)
				unsafe { dep_files.free() }
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return invalid_params(err.msg())
			}
			// Daha önce yüklü betik yeni bileşen tanımlayamaz; diziler yine de bırakılır.
			free_component_arrays(mut nch)
			pend << PendingChunk{
				name:  n
				chunk: nch
			}
		}
		if dep_errs.len > 0 {
			// Düzenli betiğin kendi listesinde de görünür: editör nedenini gösterebilsin.
			s.set_compile_errors(name, dep_errs, dep_files)
			abort_reload(mut chunk, mut proposed, pend, old_fields)
			return reload_failure(errs)
		}
		unsafe {
			dep_errs.free()
			dep_files.free()
		}
	}

	migrated := arr()
	if changed {
		s.engine.migrate_components(&proposed) or {
			abort_reload(mut chunk, mut proposed, pend, old_fields)
			if err.code() == sim.err_record_active {
				return record_error('a recording is active; call record.stop before changing a component layout')
			}
			if err.code() == sim.err_component_budget {
				return rpc_error(code_component_budget, 'component budget', hint_data('${err.msg()}; the previous world is kept'))
			}
			return internal_error(err.msg())
		}
		// Kayıt yeni dizeleri (yeniden tanımlar ve yeni bileşenler) devraldı; eski düzenin dizeleri ve derleyicinin
		// kullanılmayan adları bırakılır.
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
	if !changed {
		// Boş başlangıç değerleri de ayrılmış dizilerdir: göçsüz yolda bırakılır.
		unsafe { old_fields.free() }
		proposed.free()
	}
	return s.finish_reload(name, src, file, from_path, stamp, mut chunk, mut pend, changed, migrated)
}

// Göçten sonra yüklenemeyen bağımlı betik eski düzene bakan chunk'ı tutmasın diye kaldırılır.
fn (mut s Server) load_pending(mut pend []PendingChunk) bool {
	mut all_ok := true
	for pc in pend {
		s.engine.load_script(pc.name, pc.chunk) or {
			mut c := pc.chunk
			free_chunk_arrays(mut c)
			s.drop_script(pc.name)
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
		release_meta(m)
	}
}

// reload_script'in göç sonrası yarısı: (göç yoksa) yeni bileşenler, diğer betiklerin yeni chunk'ları, betiğin kendisi, meta.
fn (mut s Server) finish_reload(name string, src string, file string, from_path bool, stamp winfile.FileStamp, mut chunk vscript.Chunk, mut pend []PendingChunk, changed bool, migrated Val) !Val {
	existing := s.engine_name(name)
	if !changed {
		// shortcut: göçsüz yolda tanım listenin ortasında başarısız olursa (arena doldu) önceki yeni bileşenler tanımlı kalır; yeniden denemede aynı düzen no-op'tur, tüm tanımları önceden ölçen yardımcı gerekince ekle.
		s.define_new(chunk.components) or {
			free_pending(pend)
			discard_chunk(mut chunk, false)
			return err
		}
		for cs in chunk.components {
			free_schema_strings(cs)
		}
	}
	// Göçte kayıt bileşen dizelerini devraldı (proposed'a eklendi); yalnız diziler bırakılır.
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
		// enum.str() her çağrıda geçici dize ayırır; sabit ad kullanılır (diziye eklenirken klonlanır).
		hs << match h.event {
			.on_tick { 'on_tick' }
			.on_spawn { 'on_spawn' }
			.on_collision { 'on_collision' }
		}
	}
	hash := hash_val(source_hash(src)).str().clone()
	mpath := if from_path { file.clone() } else { '' }
	msrc := src.clone()
	if mut old := s.script_meta[name] {
		// Aynı yapı yerinde güncellenir (yeni yapı ayırmaz): eski dizeler bırakılır, hata listesi sıfırlanır.
		old_hash, old_hs, old_path, old_src := old.hash, old.handlers, old.path, old.source
		old_errs, old_files := old.compile_errors, old.compile_error_files
		old.hash = hash
		old.handlers = hs
		old.path = mpath
		old.source = msrc
		old.stamp, old.seen, old.retry, old.missing = stamp, stamp, false, false
		old.refusal, old.read_fails = refusal_none, 0
		unsafe {
			vmemset(&old.compile_errors, 0, int(sizeof(old.compile_errors)))
			vmemset(&old.compile_error_files, 0, int(sizeof(old.compile_error_files)))
		}
		unsafe {
			old_hash.free()
			old_hs.free()
			old_path.free()
			old_src.free()
		}
		free_errors(old_errs)
		unsafe { old_files.free() }
	} else {
		s.script_meta[name] = &ScriptMeta{
			hash:     hash
			handlers: hs
			path:     mpath
			source:   msrc
			stamp:    stamp
			seen:     stamp
		}
	}
	if !pend_ok {
		return internal_error('script ${name} was reloaded but a dependent script could not be loaded and was unloaded; see script.list')
	}
	s.arm_blocked(name)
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
		release_meta(m)
	}
	return empty_object()
}

fn (s &Server) script_list() Val {
	list := arr()
	for i in 0 .. s.engine.script_count() {
		n := s.engine.script_name_at(i)
		o := obj()
		o.set('script_id', num(f64(i)))
		o.set('name', str_val(n))
		hs := arr()
		if m := s.script_meta[n] {
			for h in m.handlers {
				hs.push(str_val(h))
			}
			o.set('handlers', hs)
			o.set('source_hash', str_val(m.hash))
			o.set('path', if m.path == '' { null_val() } else { str_val(m.path) })
			o.set('compile_errors', compile_errors_val(n, m.path, m.compile_error_files, m.compile_errors))
			o.set('missing', bool_val(m.missing))
		} else {
			o.set('handlers', hs)
			o.set('source_hash', str_val(''))
			o.set('path', null_val())
			o.set('compile_errors', arr())
			o.set('missing', bool_val(false))
		}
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
	rows := s.engine.runtime_errors(since)
	// Her çağrıda yeni dizi ve ad dizeleri ayrılır; editörün düzenli yoklaması sızdırmasın diye bırakılır.
	defer {
		unsafe { rows.free() }
	}
	for r in rows {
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
			code_name := r.code.name()
			o.set('code', str_val(code_name))
			unsafe { code_name.free() }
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
	unsafe {
		chunk.components.free()
		for cs in chunk.redefined {
			cs.fields.free()
		}
		chunk.redefined.free()
		// Boş dizi değeri (data nil): `= []` her çağrıda yeni bir dizi ayırıp sızdırırdı; ikinci çağrı da zararsız kalır.
		vmemset(&chunk.components, 0, int(sizeof(chunk.components)))
		vmemset(&chunk.redefined, 0, int(sizeof(chunk.redefined)))
	}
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

// Betik dosyalarının yoklama aralığı.
const watch_interval_ns = i64(250_000_000)

// Yoklamanın sonucunu kaydeder (betik reload sırasında düşmüş olabilir: ad yeniden aranır).
fn (mut s Server) watch_mark(name string, st winfile.FileStamp, retry bool) {
	if mut m := s.script_meta[name] {
		m.stamp = if retry { m.stamp } else { st }
		m.seen = st
		m.retry = retry
		m.refusal = refusal_none
		if !retry {
			m.read_fails = 0
		}
	}
}

fn (mut s Server) set_refusal(name string, r u8) {
	if mut m := s.script_meta[name] {
		m.refusal = r
	}
}

// Reddedilmiş yeniden yüklemenin kutulanmış hata nesnesini (V heap) bırakır: her yoklamada tekrarlanabilir.
// shortcut: IError'ın ilk alanı kutulanmış nesne göstericisidir (V iç düzeni); V sürümü değişirse bu serbest bırakma yeniden doğrulanmalı.
fn free_boxed_err(err IError) {
	unsafe {
		obj := *(&voidptr(&err))
		free(obj)
	}
}

// Dosyadan yüklenen betikleri en fazla her 250 ms'de bir yoklar (pencereli döngüler çağırır; headless'ta izleyici yok).
// Damgası yüklenenden farklı olan ve bir önceki yoklamadakiyle aynı kalan betik yeniden yüklenir: o bir yoklamalık
// uyuşma debounce'tur (yarım yazılmış dosya yüklenmez). İçerik aynıysa yalnız damga güncellenir. Derleme hatası saklanır
// ve damga değişene dek yeniden denenmez; 1008/1017 reddi sonraki yoklamalarda yeniden denenir. Dosya yoksa betik yüklü
// kalır (missing), deneme yapılmaz. Dönüş: denenen yeniden yükleme sayısı.
pub fn (mut s Server) poll_scripts(now_ns i64) int {
	if now_ns - s.watch_last < watch_interval_ns {
		return 0
	}
	s.watch_last = now_ns
	mut tried := 0
	mut i := 0
	// Yeniden yükleme başka betiği düşürebilir: sayı her turda yeniden okunur (atlanan betik sonraki yoklamada görülür).
	for i < s.engine.script_count() {
		n := s.engine.script_name_at(i)
		i++
		mut m := s.script_meta[n] or { continue }
		if m.path == '' {
			continue
		}
		st := winfile.file_stamp(m.path) or {
			m.missing = true
			continue
		}
		m.missing = false
		// Hâlâ değişiyor (ya da dosya geri geldi): yeniden denemede bile bir yoklama beklenir (yarım yazılmış dosya yüklenmez).
		if st != m.seen {
			m.seen = st
			continue
		}
		if !m.retry && st == m.stamp {
			continue
		}
		if s.poll_reload(n, st) {
			tried++
		}
		// Düşen bir bağımlı dizini kaydırır: dizin ad üzerinden yeniden eşlenir.
		for j in 0 .. s.engine.script_count() {
			if s.engine.script_name_at(j) == n {
				i = j + 1
				break
			}
		}
	}
	return tried
}

// Tek betiğin yeniden yüklemesi; true: yeniden yükleme denendi.
fn (mut s Server) poll_reload(name string, st winfile.FileStamp) bool {
	path := s.meta_path(name)
	defer {
		unsafe { path.free() }
	}
	src := load_scene_text(path) or {
		free_boxed_err(err)
		// Yazan süreç dosyayı tutuyor olabilir: birkaç yoklama yeniden denenir, sonra damga değişene dek beklenir.
		mut give_up := true
		if mut m := s.script_meta[name] {
			m.read_fails++
			give_up = m.read_fails >= watch_read_tries
		}
		s.watch_mark(name, st, !give_up)
		s.set_refusal(name, refusal_unreadable)
		return false
	}
	defer {
		unsafe { src.free() }
	}
	same := if m := s.script_meta[name] { src == m.source } else { true }
	if same {
		s.watch_mark(name, st, false)
		// Yüklü kaynağa dönüş: eski hatalar kalmaz.
		s.clear_compile_errors(name)
		return false
	}
	// Yanıt Val'ları istek arenasında kurulur; önceki istek çoktan yazılmıştır.
	arena_reset()
	_ = s.reload_script(name, src, path, true, st) or {
		busy := err.code() == code_record_state || err.code() == code_busy
		s.watch_mark(name, st, busy)
		// Yalnız kayıt/meşgul/bütçe reddi gösterilir; derleme hatası zaten compile_errors'ta görünür.
		if busy || err.code() == code_component_budget {
			s.set_refusal(name, match err.code() {
				code_record_state { refusal_recording }
				code_busy { refusal_busy }
				else { refusal_budget }
			})
		}
		free_boxed_err(err)
		return true
	}
	s.watch_mark(name, st, false)
	return true
}

// Başarılı bir yeniden yüklemeden sonra, hataları başka bir dosyayı gösteren (o dosya yüzünden reddedilmiş) betikler bir kez
// yeniden denenir: neden artık kalkmış olabilir. Tek deneme: başarısızsa retry kapanır (yoklama fırtınası yok).
fn (mut s Server) arm_blocked(except string) {
	for i in 0 .. s.engine.script_count() {
		n := s.engine.script_name_at(i)
		if n == except {
			continue
		}
		mut m := s.script_meta[n] or { continue }
		if m.path == '' {
			continue
		}
		for f in m.compile_error_files {
			if f != '' && f != m.path {
				m.retry = true
				break
			}
		}
	}
}
