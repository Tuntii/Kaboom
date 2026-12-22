module protocol

import sim
import ecs
import cmd
import memory

// The size of the request arena: each request is parsed and answered in this region. Base 4 MiB; at large capacity,
// 256 bytes per unit of capacity (a query response that lists all entities fits at 100k entities, see the test).
const request_arena_floor = u64(4 << 20)
const request_arena_per_entity = u64(256)

fn request_arena_bytes(cfg sim.Config) u64 {
	scaled := u64(cfg.capacity) * request_arena_per_entity
	return if scaled > request_arena_floor { scaled } else { request_arena_floor }
}

// A copy outside the arena of the request id, so the real id can be written in the error response even when the response cannot be built.
// The text id is truncated to 64 bytes (only on the path used when the arena is full); it is kept NUL-terminated.
struct SavedId {
mut:
	kind int // 0: null, 1: number, 2: text
	num  f64
	text [65]u8
	tlen int
}

fn save_id(id Val) SavedId {
	mut s := SavedId{}
	if id.is_number() {
		s.kind = 1
		s.num = id.f64()
	} else if id.is_string() {
		t := id.str()
		s.kind = 2
		s.tlen = if t.len > 64 { 64 } else { t.len }
		for i in 0 .. s.tlen {
			s.text[i] = t[i]
		}
	}
	return s
}

fn (s SavedId) val() Val {
	return match s.kind {
		1 { num(s.num) }
		2 { str_val(unsafe { tos(&u8(&s.text[0]), s.tlen) }) }
		else { null_val() }
	}
}

// JSON-RPC server: it owns a sim.Sim, its memory region and the request arena. Requests are processed one at a time;
// the queue is empty after each request. The cJSON hooks are process-wide: only one Server may be alive at a time
// (a new Server redirects the hooks to its own arena).
pub struct Server {
mut:
	cfg        sim.Config
	region    &u8
	req_region &u8
	engine     sim.Sim
	is_paused  bool
	// Source of the request (agent: stdin, editor: in-process); handle_from sets it for the duration of the request.
	source cmd.Source
	// Open editor group depth (with history_begin_group); when > 0, undo/redo is rejected.
	// It is reset when the engine history is rebuilt (sim.reset): the two sources stay a single counter.
	editor_depth u32
	// Screenshot hook: installed only while a window exists (vcore run).
	capture ?fn (path string) !(int, int)
	// World change counter: incremented on every successfully applied command, on undo/redo and on sim.reset.
	changes u64
	// Successful scene.load counter: the editor watches it and frames the view after loading (including agent loads).
	loads u64
	// World build counter: incremented on every sim_reset (including scene.load). A client with state keyed by entity
	// id watches this.
	world_gen u64
	// Path of the last successful scene.load (the editor adopts an agent load). Fixed buffer: the load path is at most last_path_cap bytes.
	last_path     [last_path_cap]u8
	last_path_len int
	// Source hash, handler names, path and source of the scripts loaded through script.load (by name).
	script_meta map[string]&ScriptMeta
	// Time of the last script file poll (poll_scripts, ns).
	watch_last i64
	// Component layout migration counter: incremented on every script.reload/script.load migration (world_gen does not change; entity ids are kept).
	// A layout-keyed client state (field indexes) watches this.
	layout_gen u64
	// Path root (set_root): if it is not empty, scene.load, scene.save, script.load {path}, record.stop, replay.run and capture.screenshot must stay inside this directory.
	root string
}

// Path buffer (above MAX_PATH): a longer scene.load path is rejected, so the last path is never truncated.
const last_path_cap = 1024

// Reserves the region for cfg.bytes_needed, allocates the request arena and builds the Sim.
pub fn Server.new(cfg sim.Config) !Server {
	mut reg := ecs.core_registry()!
	// Sim clones the registry; the local copy is released on every path, so engine.reg is the only owner.
	defer {
		reg.free()
	}
	need := cfg.bytes_needed(&reg)
	region := memory.reserve(need) or { return error('protocol: region could not be allocated (${need} bytes)') }
	req_region := memory.reserve(request_arena_bytes(cfg)) or {
		_ = memory.release(region)
		return error('protocol: request arena could not be allocated')
	}
	mut a := memory.LinearArena.new(region, need)
	engine := sim.Sim.new(mut a, &reg, cfg) or {
		_ = memory.release(region)
		_ = memory.release(req_region)
		return error('protocol: Sim could not be built')
	}
	arena_set(req_region, request_arena_bytes(cfg))
	return Server{
		cfg:        cfg
		region:     region
		req_region: req_region
		engine:     engine
		source:     .agent
	}
}

// Frees the regions. Subsequent requests return a structured error.
pub fn (mut s Server) close() {
	if s.region != unsafe { nil } {
		s.engine.free()
		_ = memory.release(s.region)
		s.region = unsafe { nil }
	}
	if s.req_region != unsafe { nil } {
		_ = memory.release(s.req_region)
		s.req_region = unsafe { nil }
		arena_set(unsafe { nil }, 0)
	}
}

// Advances the simulation by the given number of steps; a no-op while paused. sim.step does not go through this path and runs even while paused.
pub fn (mut s Server) advance(steps u32) {
	if s.is_paused {
		return
	}
	// Host keys are flushed here and are not undo steps (requests flush their own commands; script commands are never captured).
	s.engine.history.set_mode(.off)
	for _ in 0 .. steps {
		s.engine.step()
	}
	s.engine.history.set_mode(.normal)
	// R6: every step that advances is a world change (it does not increment while paused).
	s.changes += u64(steps)
}

// Queues a command of the host itself (keys), outside a request. The caller has to advance before the next request:
// a request assumes an empty queue and would flush the waiting command as part of itself.
pub fn (mut s Server) push(c cmd.Command) cmd.PushResult {
	return s.engine.push(c)
}

// Runtime errors and log records with tick >= since_tick, oldest first; the caller frees the array.
pub fn (s &Server) runtime_errors(since_tick u64) []sim.ScriptError {
	return s.engine.runtime_errors(since_tick)
}

pub fn (s &Server) world() &ecs.World {
	return &s.engine.world
}

// The registry has a single owner: the engine's own copy (script components included). The pointer changes after
// Sim.reset.
fn (s &Server) reg() &ecs.Registry {
	return s.engine.registry()
}

pub fn (s &Server) registry() &ecs.Registry {
	return s.reg()
}

pub fn (s &Server) paused() bool {
	return s.is_paused
}

// Simulation tick (incremented by sim.step and by advance).
pub fn (s &Server) tick() u64 {
	return s.engine.tick()
}

// For detecting unsaved changes: if unchanged, the world is the same.
pub fn (s &Server) change_count() u64 {
	return s.changes
}

// Number of successful scene.load calls (the editor detects a load at the start of a frame).
pub fn (s &Server) load_count() u64 {
	return s.loads
}

// Number of world builds: if it changed, the IDs from the previous world (and history groups) are invalid.
pub fn (s &Server) world_generation() u64 {
	return s.world_gen
}

// Number of component layout migrations: if it changed, the (comp, field)-indexed client state is invalid; entity ids stay valid.
pub fn (s &Server) layout_generation() int {
	return int(s.layout_gen)
}

// Path of the last successful scene.load; empty if nothing has been loaded. The returned text points into server memory: copy it immediately.
pub fn (s &Server) last_load_path() string {
	return unsafe { tos(&s.last_path[0], s.last_path_len) }
}

// Group counts of the undo and redo stacks (for button enablement).
pub fn (s &Server) history_lens() (int, int) {
	return s.engine.history.undo_len(), s.engine.history.redo_len()
}

// Installs the screenshot hook; the run command calls it after the window is built.
pub fn (mut s Server) set_capture(f fn (path string) !(int, int)) {
	s.capture = f
}

// Takes one request line; returns the response line or none (for a notification and an empty line).
// No input causes a panic: parse and execution errors become a structured response.
// Contract: the returned response lives in the request arena. Each call resets the arena from the start, so the response is valid
// until the next handle call; the caller must copy it if it is to be kept.
// If the arena fills up, the response is a fixed -32600 line that needs no arena.
pub fn (mut s Server) handle(line string) ?string {
	return s.handle_from(line, .agent)
}

// Same as handle, but labels the commands the request produces with the given source (the editor sends .editor from in-process).
pub fn (mut s Server) handle_from(line string, source cmd.Source) ?string {
	prev := s.source
	s.source = source
	defer {
		s.source = prev
	}
	text := trim_view(line)
	if text == '' {
		return none
	}
	// A closed server has no arena (the hooks are bound to the empty region): it cannot parse, so a fixed error is returned.
	// Notifications receive this line too; since the id cannot be read on a closed server, this is a deliberate deviation.
	if s.region == unsafe { nil } {
		return closed_line
	}
	// Every request is a history group. When an open editor group exists, an agent request (a non-editor source) builds its own group (D1):
	// it is not part of the editor group's undo; editor requests stay inside the editor group.
	s.engine.history.begin_request(source != .editor && s.editor_depth > 0)
	defer {
		s.engine.history.end_request()
	}
	arena_reset()
	// The parser is recursive and does not accept texts cut by NUL (the strlen view):
	// depth and NUL checks are done before decode is entered.
	too_deep, has_nul := scan_json(text)
	if too_deep {
		return error_line(null_val(), SavedId{}, rpc_error(code_parse, 'parse error', hint_data('JSON nesting deeper than 64')))
	}
	if has_nul {
		return error_line(null_val(), SavedId{}, rpc_error(code_parse, 'parse error', hint_data('NUL characters are not allowed')))
	}
	req := parse(text) or {
		if exhausted() {
			return too_large_line
		}
		return error_line(null_val(), SavedId{}, rpc_error(code_parse, 'parse error', hint_data('request line is not valid JSON')))
	}
	if !req.is_object() {
		return error_line(null_val(), SavedId{},
			invalid_request('request must be a single JSON object; batches are not supported'))
	}
	// If there is no id field, the request is a notification: it is executed but no response is written.
	id_v := req.get('id')
	has_id := id_v != none
	id := id_v or { null_val() }
	if has_id && !is_valid_id(id) {
		return error_line(null_val(), SavedId{}, invalid_request('id must be a number, a string or null'))
	}
	// The id is copied before the arena fills: if the response cannot be built, the real id is used in the error response.
	saved := save_id(id)
	// If the version member is absent or is not "2.0", the request is not executed; if it is a notification, no response is written either.
	if !is_jsonrpc_20(req) {
		if !has_id {
			return none
		}
		return error_line(id, saved, invalid_request('jsonrpc member must be "2.0"'))
	}
	result := s.invoke(req) or {
		if !has_id {
			return none
		}
		return error_line(id, saved, err)
	}
	if !has_id {
		return none
	}
	return success_line(id, saved, result)
}

// Validates the method and params and routes them to the matching handler.
fn (mut s Server) invoke(m Val) !Val {
	if s.region == unsafe { nil } {
		return internal_error('server is closed; create a new server')
	}
	method_v := m.get('method') or { null_val() }
	if !method_v.is_string() {
		return invalid_request('method must be a string')
	}
	// If there are no params, p is nil: handlers read nil as an empty object.
	mut p := Val{}
	if pv := m.get('params') {
		if !pv.is_object() {
			return invalid_params('params must be an object')
		}
		p = pv
	}
	return s.dispatch(method_v.str(), p)
}

fn (mut s Server) dispatch(method string, p Val) !Val {
	match method {
		'entity.spawn' { return s.entity_spawn(p) }
		'entity.clone' { return s.entity_clone(p) }
		'entity.despawn' { return s.entity_despawn(p) }
		'component.add' { return s.component_add(p) }
		'component.remove' { return s.component_remove(p) }
		'component.set' { return s.component_set(p) }
		'entity.get' { return s.entity_get(p) }
		'query.entities' { return s.query_entities(p) }
		'schema.components' { return s.schema_components() }
		'schema.commands' { return schema_commands() }
		'sim.step' { return s.sim_step(p) }
		'sim.reset' { return s.sim_reset() }
		'component.define' { return s.component_define(p) }
		'sim.state_hash' { return s.sim_state_hash() }
		'sim.physics_stats' { return s.sim_physics_stats() }
		'sim.pause' { return s.sim_pause() }
		'sim.resume' { return s.sim_resume() }
		'capture.screenshot' { return s.capture_screenshot(p) }
		'history.undo' { return s.history_undo() }
		'history.redo' { return s.history_redo() }
		'record.start' { return s.record_start() }
		'record.stop' { return s.record_stop(p) }
		'replay.run' { return s.replay_run(p) }
		'scene.save' { return s.scene_save(p) }
		'scene.load' { return s.scene_load(p) }
		'script.load' { return s.script_load(p) }
		'script.reload' { return s.script_reload(p) }
		'script.unload' { return s.script_unload(p) }
		'script.list' { return s.script_list() }
		'script.errors' { return s.script_errors(p) }
		'schema.script' { return schema_script() }
		else {}
	}

	return rpc_error(code_method_not_found, 'method not found', hint_data('unknown method "${method}"; see schema.commands'))
}

// The same set as string.trim_space (space, \t, \n, \v, \f, \r), but without copying: the view is the input itself.
fn trim_view(s string) string {
	mut a := 0
	mut b := s.len
	for a < b && is_trim_space(s[a]) {
		a++
	}
	for b > a && is_trim_space(s[b - 1]) {
		b--
	}
	return unsafe { tos(&u8(u64(s.str) + u64(a)), b - a) }
}

fn is_trim_space(c u8) bool {
	return c == ` ` || c == `\n` || c == `\t` || c == `\v` || c == `\f` || c == `\r`
}

// Single-pass, escape-aware scan: if the depth of [ and { (outside quotes) exceeds 64, too_deep; if there is a raw NUL byte or a
// \u0000 escape inside quotes, has_nul. "\\u0000" (an escaped backslash) is not a NUL.
fn scan_json(text string) (bool, bool) {
	mut depth := 0
	mut in_str := false
	mut has_nul := false
	mut i := 0
	for i < text.len {
		c := text[i]
		if c == 0 {
			has_nul = true
		}
		if in_str {
			if c == `\\` {
				if i + 5 < text.len && text[i + 1] == `u` && text[i + 2] == `0` && text[i + 3] == `0`
					&& text[i + 4] == `0` && text[i + 5] == `0` {
					has_nul = true
				}
				i += 2
				continue
			}
			if c == `"` {
				in_str = false
			}
		} else if c == `"` {
			in_str = true
		} else if c == `[` || c == `{` {
			depth++
			if depth > 64 {
				return true, has_nul
			}
		} else if c == `]` || c == `}` {
			depth--
		}
		i++
	}
	return false, has_nul
}

fn is_jsonrpc_20(m Val) bool {
	v := m.get('jsonrpc') or { return false }
	return v.is_string() && v.str() == '2.0'
}

fn is_valid_id(id Val) bool {
	return id.is_number() || id.is_string() || id.is_null()
}

// Fixed line for a response that cannot be built when the arena is full (does not touch the arena).
// Closed-server response (id null): does not touch the arena.
const closed_line = '{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"internal error","data":{"hint":"server is closed; create a new server"}}}'

const too_large_line ='{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"invalid request","data":{"hint":"request or response too large"}}}'

// The response is encoded; if the arena filled up, the response is rebuilt: the arena is reset and a -32600 error with the real id is written.
fn finish_line(m Val, saved SavedId) string {
	line := print(m)
	if !exhausted() {
		return line
	}
	return too_large_response(saved)
}

// Builds only a short error object, which fits in the new arena. If that does not fit either, a fixed line without an id is returned.
fn too_large_response(saved SavedId) string {
	arena_reset()
	e := obj()
	e.set('code', num(f64(code_invalid_request)))
	e.set('message', str_val('invalid request'))
	e.set('data', hint_data('response too large; use the limit parameter'))
	m := obj()
	m.set('jsonrpc', str_val('2.0'))
	m.set('id', saved.val())
	m.set('error', e)
	line := print(m)
	if exhausted() {
		return too_large_line
	}
	return line
}

fn success_line(id Val, saved SavedId, result Val) string {
	mut m := obj()
	m.set('jsonrpc', str_val('2.0'))
	// The id belongs to the request tree; a copy is placed in the response so that its sibling links are not broken.
	m.set('id', dup(id))
	m.set('result', result)
	return finish_line(m, saved)
}

// Error response; if IError is not RpcError, it is reported as an internal server error.
// The fields are read with smartcast.
fn error_line(id Val, saved SavedId, err IError) string {
	mut code := code_internal
	mut message := 'internal error'
	mut data := hint_data('unexpected error')
	if err is RpcError {
		code = err.err_code
		message = err.message
		data = err.data
	}
	mut e := obj()
	e.set('code', num(f64(code)))
	e.set('message', str_val(message))
	e.set('data', data)
	mut m := obj()
	m.set('jsonrpc', str_val('2.0'))
	m.set('id', dup(id))
	m.set('error', e)
	return finish_line(m, saved)
}
