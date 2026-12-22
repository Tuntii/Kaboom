module protocol

import ecs
import math
import sim
import vscript
import winfile

// script.* and schema.script. Loading happens only outside the tick: the server handles requests one at a time, separate from step
// (no lock); these methods push nothing onto the command queue.

// The loaded script's source hash, handler names, path, source and the errors of the last failed compile (Sim does not store these).
// The key is the script name; list only walks the names Sim has loaded, so entries left after sim.reset are not
// visible.
// All strings and arrays are V heap copies (independent of the request arena); free_meta releases them when they are overwritten and on unload.
// An empty path means the script was loaded with source (script.reload is not possible). source is always stored: on a layout migration, other scripts are recompiled.
struct ScriptMeta {
mut:
	hash     string
	handlers []string
	path     string
	source   string
	// The errors of the last failed reload; compile_error_files is a parallel array: the file of each error (empty means the script's own location).
	// In a reload rejected because of another script, that script's errors and file values are also written here.
	compile_errors      []vscript.CompileError
	compile_error_files []string
	// Watcher: stamp is the file stamp of the file loaded (or attempted after failing to compile), seen is the one from the previous poll (debounce);
	// retry: rejected with 1008/1017, retried at the next poll; missing: the file does not exist (the script stays loaded).
	stamp   winfile.FileStamp
	seen    winfile.FileStamp
	retry   bool
	missing bool
	// refusal: why the watcher's reload is waiting (refusal_*; 0 means none); the editor shows it in the script's row.
	// A success, a compile result or an attempt that is not rejected clears it. read_fails: the number of consecutive
	// unreadable polls (when watch_read_tries is reached, it waits until the stamp changes).
	refusal    u8
	read_fails u8
}

pub const refusal_none = u8(0)
pub const refusal_recording = u8(1) // 1008: recording in progress
pub const refusal_busy = u8(2) // 1017: an editor edit is in progress
pub const refusal_budget = u8(3) // 1015: component budget exceeded
pub const refusal_unreadable = u8(4) // the file exists but cannot be read

// The number of consecutive attempts the watcher makes on an unreadable file (about 2 s at 250 ms intervals).
const watch_read_tries = u8(8)

// handlers elements are enum name constants: only the array is released. []string.free() releases the elements too (the elements are clones).
// Meta structs are pointers: when a struct value was written to or read from the map, V allocated a temporary V heap copy each time and leaked it.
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

// Releases the fields and the struct itself (after it has been removed from the map).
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

// A read-only view for the editor: the strings point into the server (valid until the next reload), so they must be copied immediately.
pub struct ScriptInfo {
pub:
	name     string
	path     string // empty: loaded with source
	handlers int
	ok       bool // the last compile succeeded
	nerrors  int
	missing  bool // the file is missing (the script stays loaded)
	refusal  u8   // refusal_*: the watcher's reload is waiting
}

// Loaded scripts, in load order.
pub fn (s &Server) script_infos() []ScriptInfo {
	mut out := []ScriptInfo{cap: s.engine.script_count()}
	for i in 0 .. s.engine.script_count() {
		out << s.script_info_at(i)
	}
	return out
}

// The number of loaded scripts; no allocation (the editor's idle frames do not allocate the script_infos array).
pub fn (s &Server) script_count() int {
	return s.engine.script_count()
}

// View of the i-th loaded script (load order); no allocation, the strings point into the server.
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

// The compile errors of the last failed reload (empty after a success); empty for a name that is not loaded. The strings point into the server.
pub fn (s &Server) script_compile_errors(name string) []vscript.CompileError {
	if m := s.script_meta[name] {
		return m.compile_errors
	}
	return []vscript.CompileError{}
}

// file of the i-th error: if it was rejected because of another script, that script's location; otherwise the script's own path (or name).
pub fn (s &Server) script_compile_error_file(name string, i int) string {
	if m := s.script_meta[name] {
		return script_error_file(name, m.path, m.compile_error_files, i)
	}
	return ''
}

// The JSON view of the error list (each error with its own file). A separate function: referring to m's fields in a loop
// leaked a ScriptMeta copy into the V heap on every call.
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

// shortcut: 64-bit FNV-1a, with the constants of Sim's state hash (sim/hash.v); enough for source identity, not for security purposes.
fn source_hash(src string) u64 {
	mut h := u64(0xcbf29ce484222325)
	// src.bytes() would allocate and leak a copy of the source on every call, so the source is walked by index.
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
	// name() allocates a new string on every call (to_upper); cJSON copies it, so it is released immediately.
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
	// The stamp is taken BEFORE the content: a file that changes between the read and the write is reloaded at the next poll.
	mut stamp := winfile.FileStamp{}
	from_path := p.get('path') != none
	// The text read from the file lives on the V heap and is released at the end of the function; source comes from the request arena and is not freed.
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
		// The same path rule as scene.load: length limit, root check and the same reader.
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

// Constant array: an inline array literal would be allocated on the V heap on every request.
const script_reload_keys = ['name']

// script.reload {name}: rereads the path the script was loaded from and passes it through the same atomic path as script.load.
fn (mut s Server) script_reload(p Val) !Val {
	only_keys(p, script_reload_keys, 'params')!
	name := string_param(p, 'name')!
	if s.script_slot(name) < 0 {
		return invalid_params('no script named "${name}" is loaded; see script.list')
	}
	// Local copy: the reload may release the meta (and its path).
	path := s.meta_path(name)
	if path == '' {
		return invalid_params('loaded from source; resend with script.load')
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

// A copy of the script's stored path; '' if there is none or it was loaded from source.
fn (s &Server) meta_path(name string) string {
	if m := s.script_meta[name] {
		return m.path.clone()
	}
	return ''
}

// Splits the compile result: referring to CompileResult in an or block allocated and leaked the result on the V heap on every call.
fn compile_parts(name string, src string, reg &ecs.Registry, redefine bool) (?vscript.Chunk, []vscript.CompileError) {
	res := vscript.compile_with(name, src, reg, vscript.CompileOpts{ redefine: redefine })
	return res.chunk, res.errors
}

// Another script's recompiled chunk (the name is Sim's own string).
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

// Name and field strings: the compiler's V heap copies.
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

// A chunk that will not be loaded: releases the new component strings (define_component has taken its own copy), the
// redefinition strings if free_redefined_strings (false if the registry took them), and all arrays.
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
		assert id == cs.id, 'script.load: component id does not match (${id} != ${cs.id})'
	}
}

// Old field array copies released without a migration (the strings stay in the registry).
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

// Replaces the error list (and the parallel file array); the old list is released. The ownership of errs and files passes to meta.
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

// Stores the script's own compile errors (errs, may be empty) as copies; the files are the script's own location.
// Empty array values are built by zeroing, not with `[]T{}` (`[]T{}` allocates a small buffer on the V heap every run and leaks it).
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

// After its own successful compile, no old errors remain (even if the reload is rejected for another reason).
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

// Releases everything a rejected reload temporarily owned (nothing has changed).
fn abort_reload(mut chunk vscript.Chunk, mut proposed ecs.Registry, pend []PendingChunk, old_fields [][]ecs.FieldSchema) {
	free_pending(pend)
	free_old_fields(old_fields)
	proposed.free()
	discard_chunk(mut chunk, true)
}

// The single atomic path of script.load and script.reload (C2). When a script loaded under the same name is reloaded,
// src is compiled with CompileOpts{redefine: true}: a proposed registry (proposed) is built for script components whose
// layout changed, and new components are added to it too. EVERY OTHER loaded script is recompiled from its stored
// source against proposed (a script whose declaration stays in the old layout gets E_COMPONENT_CONFLICT). A new name
// cannot redefine. All compiles and chunk checks (Sim.check_chunk) finish BEFORE the first change: if any of them
// fails, nothing changes and the errors (each with its own file) are returned. Then the migration runs
// (Sim.migrate_components: if it does not fit, nothing changes), and the other chunks and the script itself are loaded
// in place (script_id is kept). file is the error location; if from_path is set, file is also stored in meta as the
// path.
fn (mut s Server) reload_script(name string, src string, file string, from_path bool, stamp winfile.FileStamp) !Val {
	loaded := s.script_slot(name) >= 0
	// Input is defined before a script that uses key() is compiled (on the agent and editor paths too): otherwise the
	// input entity could not be created.
	if src.contains('key(') {
		if id := s.reg().find(ecs.input_name) {
			if !s.input_layout_ok(id) {
				// The layout differs: key() would read the wrong field; the script is not loaded.
				cerrs := [
					vscript.CompileError{
						line:    1
						col:     1
						code:    .e_component_conflict
						message: "'Input' component is already defined with a different layout; the layout for key() is: left, right, up, down, action, restart (all bool)".clone()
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
		return rpc_error(code_busy, 'busy', hint_data('editor edit in progress'))
	}

	mut proposed := ecs.Registry{}
	mut pend := []PendingChunk{}
	// The old layout's field arrays (with their strings): the strings are released when the migration succeeds. []string is not used: V clones the strings and free() releases the elements too.
	mut old_fields := [][]ecs.FieldSchema{}
	if changed {
		proposed = s.reg().clone()
		for cs in chunk.redefined {
			proposed.redefine(cs.id, cs.fields) or {
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return invalid_params(err.msg())
			}
		}
		// New components are also added to the proposed registry: a budget/limit error is visible before the first
		// change.
		for cs in chunk.components {
			id := proposed.define(cs.name, cs.fields) or {
				abort_reload(mut chunk, mut proposed, pend, old_fields)
				return rpc_error(code_component_budget, 'component budget', hint_data(err.msg()))
			}
			assert id == cs.id, 'script.load: component id does not match (${id} != ${cs.id})'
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
			// A script loaded earlier cannot define a new component; the arrays are still released.
			free_component_arrays(mut nch)
			pend << PendingChunk{
				name:  n
				chunk: nch
			}
		}
		if dep_errs.len > 0 {
			// Also appears in the edited script's own error list, so the editor can show the reason.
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
		// The registry took the new strings (redefinitions and new components); the old layout's strings and the
		// compiler's unused names are released.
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
		// Empty initial values are also allocated arrays: they are released on the path without a migration.
		unsafe { old_fields.free() }
		proposed.free()
	}
	return s.finish_reload(name, src, file, from_path, stamp, mut chunk, mut pend, changed, migrated)
}

// So that a dependent script that cannot be loaded after the migration does not keep a chunk pointing at the old layout, it is removed.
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

// The name string Sim stores (ring records refer to it): on reload the same string is reused, so nothing leaks.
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

// The second half of reload_script, after the migration: (if there was no migration) new components, the new chunks of other scripts, the script itself, meta.
fn (mut s Server) finish_reload(name string, src string, file string, from_path bool, stamp winfile.FileStamp, mut chunk vscript.Chunk, mut pend []PendingChunk, changed bool, migrated Val) !Val {
	existing := s.engine_name(name)
	if !changed {
		// shortcut: a failure midway through the definition list (arena full) leaves the earlier new components defined; a retry is a no-op for the same layout; add a helper that measures all definitions up front when needed.
		s.define_new(chunk.components) or {
			free_pending(pend)
			discard_chunk(mut chunk, false)
			return err
		}
		for cs in chunk.components {
			free_schema_strings(cs)
		}
	}
	// On migration the registry took the component strings (added to proposed); only the arrays are released.
	free_component_arrays(mut chunk)
	pend_ok := s.load_pending(mut pend)
	// Sim keeps the name (and so does the error ring): the view in the request arena becomes invalid on the next
	// request; the new name is copied.
	kname := existing or { name.clone() }
	// shortcut: if the region cannot be allocated (rare memory exhaustion), the chunk is dropped and recompiled on retry.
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
		// enum.str() allocates a temporary string on every call; a constant name is used (it is cloned when added to the array).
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
		// The same struct is updated in place (no new struct is allocated): the old strings are released and the error list is reset.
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

// A non-finite number cannot be written in JSON: the text "inf", "-inf", "nan" (null only for nil).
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
	// A new array and name strings are allocated on every call; they are released so that the editor's periodic poll does not leak.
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

// schema.script: the JSON view of the reference.v tables (the same source as docs/vscript.md).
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

// Releases the component definitions in the chunk that are the compiler's copies; define_component has taken its own
// copy.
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
		// Empty array value (data nil): `= []` would allocate and leak a new array on every call; this also makes a
		// second call harmless.
		vmemset(&chunk.components, 0, int(sizeof(chunk.components)))
		vmemset(&chunk.redefined, 0, int(sizeof(chunk.redefined)))
	}
}

// Releases all V heap arrays of a chunk that could not be loaded (define_component error; no one refers to the chunk).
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

// The polling interval for the script files.
const watch_interval_ns = i64(250_000_000)

// Records the result of the poll (the script may have been dropped during the reload: the name is looked up again).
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

// Releases the boxed error object (V heap) of a rejected reload: a rejection can repeat at every poll.
// shortcut: the first field of IError is a pointer to the boxed object (V internal layout); if the V version changes, this release must be re-verified.
fn free_boxed_err(err IError) {
	unsafe {
		obj := *(&voidptr(&err))
		free(obj)
	}
}

// Polls the scripts loaded from files at most every 250 ms (windowed loops call it; headless has no watcher).
// A script whose stamp differs from the loaded one, and stays the same as in the previous poll, is reloaded: that one-poll
// agreement is a debounce (a half-written file is not loaded). If the content is the same, only the stamp is updated. A compile error is stored
// and is not retried until the stamp changes; a 1008/1017 rejection is retried at the next polls. If the file does not exist, the script stays
// loaded (missing) and no attempt is made. Returns: the number of reload attempts made.
pub fn (mut s Server) poll_scripts(now_ns i64) int {
	if now_ns - s.watch_last < watch_interval_ns {
		return 0
	}
	s.watch_last = now_ns
	mut tried := 0
	mut i := 0
	// A reload may drop another script: the count is re-read every round (a skipped script is seen at the next poll).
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
		// Still changing (or the file came back): even on a retry, one poll is waited for (a half-written file is not loaded).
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
		// A dropped dependent shifts the index: the index is looked up again by name.
		for j in 0 .. s.engine.script_count() {
			if s.engine.script_name_at(j) == n {
				i = j + 1
				break
			}
		}
	}
	return tried
}

// Reload of a single script; true: the reload was attempted.
fn (mut s Server) poll_reload(name string, st winfile.FileStamp) bool {
	path := s.meta_path(name)
	defer {
		unsafe { path.free() }
	}
	src := load_scene_text(path) or {
		free_boxed_err(err)
		// The writing process may still hold the file: a few polls are retried, then it waits until the stamp changes.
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
		// Back to the loaded source: old errors do not remain.
		s.clear_compile_errors(name)
		return false
	}
	// The response Vals are built in the request arena; the previous request has already been written.
	arena_reset()
	_ = s.reload_script(name, src, path, true, st) or {
		busy := err.code() == code_record_state || err.code() == code_busy
		s.watch_mark(name, st, busy)
		// Only a recording/busy/budget rejection is shown; a compile error is already visible in compile_errors.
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

// After a successful reload, scripts whose errors point to another file (rejected because of that file) are retried once:
// the cause may already be gone. One attempt only: if it fails, retry is turned off (no poll storm).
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
