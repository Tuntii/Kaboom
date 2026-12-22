module main

import cmd
import ecs
import editor
import math
import os
import protocol
import render
import sim
import strings
import vscript

// Usage: vcore play <folder> [--record PATH] [--width W] [--height H] [--hidden] [--frames N] [--screenshot PATH].
// The window loop is shared with `vcore run` (host_window); here are the parts only a game needs: preload, keys, camera, logs.

fn parse_play_opts(args []string) RunOpts {
	mut o := RunOpts{}
	mut i := 0
	for i < args.len {
		a := args[i]
		i++
		if a == '--hidden' {
			o.hidden = true
			continue
		}
		if !a.starts_with('-') && o.dir == '' {
			o.dir = a
			continue
		}
		if i >= args.len {
			usage()
		}
		v := args[i]
		i++
		match a {
			'--record' { o.record = v }
			'--screenshot' { o.screenshot = v }
			'--width', '--height', '--frames' {
				n := v.parse_int(10, 32) or { usage() }
				if n <= 0 {
					usage()
				}
				match a {
					'--width' { o.width = int(n) }
					'--height' { o.height = int(n) }
					else { o.frames = int(n) }
				}
			}
			else {
				usage()
			}
		}
	}
	if o.dir == '' {
		usage()
	}
	return o
}

fn run_play(args []string) {
	code := host_window(parse_play_opts(args))
	if code != 0 {
		exit(code)
	}
}

// `examples/arena` and `examples/arena/` give the same name.
fn folder_name(dir string) string {
	return os.file_name(os.real_path(dir.trim_right('/\\')))
}

// Sends one request of the host itself. The response lives in the request arena until the next request.
fn play_request(mut srv protocol.Server, line string) !string {
	if line == '' {
		return error('request too long (path over the limit)')
	}
	resp := srv.handle(line) or { return error('no response') }
	if !protocol.response_ok(resp) {
		return error(protocol.response_error_message(resp).clone())
	}
	return resp
}

// Loads <dir>/scene.vscene, then every <dir>/*.vs in name order (by path, so that the watcher reloads them).
// A compile error is printed and the game goes on; anything else is an error.
fn preload(mut srv protocol.Server, dir string) ! {
	if !os.is_dir(dir) {
		return error('not a folder: ${dir}')
	}
	srv.ensure_input()!
	mut req := editor.ReqBuf{}
	scene := os.join_path(dir, 'scene.vscene')
	req.begin('scene.load')
	req.param_str('path', scene)
	_ = play_request(mut srv, req.end()) or { return error('${scene}: ${err.msg()}') }
	mut files := os.ls(dir)!.filter(it.ends_with('.vs'))
	files.sort()
	mut broken := false
	for file in files {
		path := os.join_path(dir, file)
		req.begin('script.load')
		req.param_str('name', file.all_before_last('.'))
		req.param_str('path', path)
		resp := play_request(mut srv, req.end()) or { return error('${path}: ${err.msg()}') }
		res := (protocol.parse(resp) or { return error('${path}: bad response') }).get('result') or {
			return error('${path}: bad response')
		}
		if ok := res.get('ok') {
			if ok.as_bool() {
				continue
			}
		}
		broken = true
		list := res.get('errors') or { continue }
		for i in 0 .. list.len() {
			e := list.at(i) or { continue }
			f := e.get('file') or { continue }
			line := e.get('line') or { continue }
			col := e.get('col') or { continue }
			msg := e.get('message') or { continue }
			eprintln('${f.str()}:${int(line.f64())}:${int(col.f64())} ${msg.str()}')
		}
	}
	if broken {
		// A script that never loaded is not in the watch list.
		eprintln('vcore: fix the script and restart vcore play')
	}
}

fn input_mask(focused bool, held fn (int) bool) u8 {
	if !focused {
		return 0
	}
	// Bit order is vscript.input_keys: left, right, up, down, action, restart (WASD and arrows).
	mut m := u8(0)
	if held(0x41) || held(0x25) {
		m |= 1
	}
	if held(0x44) || held(0x27) {
		m |= 2
	}
	if held(0x57) || held(0x26) {
		m |= 4
	}
	if held(0x53) || held(0x28) {
		m |= 8
	}
	if held(0x20) {
		m |= 16
	}
	if held(0x52) {
		m |= 32
	}
	return m
}

// One set_field per changed bit; out has room for all of them. Returns the count.
fn input_commands(prev u8, cur u8, input_entity ecs.EntityID, input_comp u16, mut out []cmd.Command) int {
	mut n := 0
	for i in 0 .. vscript.input_keys.len {
		bit := u8(1) << i
		if (prev ^ cur) & bit == 0 {
			continue
		}
		out[n] = cmd.Command{
			kind:   .set_field
			source: .editor
			entity: input_entity
			comp:   input_comp
			field:  u16(i)
			value:  if cur & bit != 0 { u64(1) } else { u64(0) }
		}
		n++
	}
	return n
}

// The entity key() reads (the lowest-indexed one with Input, as in sim.build_input_mask) and the component id.
fn input_target(srv &protocol.Server) ?(ecs.EntityID, u16) {
	id := srv.registry().find(ecs.input_name)?
	w := srv.world()
	if id >= w.store_count() {
		return none
	}
	st := w.store(id)
	if st.field_count() < u16(vscript.input_keys.len) {
		return none
	}
	// null_index is the largest u32, so it also means "no row".
	mut best := u32(0xFFFFFFFF)
	for row in 0 .. st.len() {
		if st.index_at(row) < best {
			best = st.index_at(row)
		}
	}
	return w.entities().handle_at(best)?, id
}

struct PlayKeys {
mut:
	cmds   []cmd.Command
	sent   u8 // key mask the queue has accepted
	entity ecs.EntityID
	gen    u64
	warned bool
}

fn PlayKeys.new() PlayKeys {
	return PlayKeys{
		cmds: []cmd.Command{len: vscript.input_keys.len}
	}
}

// Queues the keys that changed since they were last accepted; the caller advances before the next request.
fn (mut k PlayKeys) send(mut srv protocol.Server, cur u8) {
	entity, comp := input_target(srv) or {
		// Input may come back on the same entity: held keys are sent again then.
		k.sent = 0
		if !k.warned {
			k.warned = true
			eprintln('vcore: no entity with Input; keys are ignored')
		}
		return
	}
	if entity != k.entity || srv.world_generation() != k.gen {
		k.entity = entity
		k.gen = srv.world_generation()
		k.sent = 0
	}
	n := input_commands(k.sent, cur, entity, comp, mut k.cmds)
	for i in 0 .. n {
		// A rejected push keeps its old bit, so the next tick retries it.
		if srv.push(k.cmds[i]) == .ok {
			bit := u8(1) << k.cmds[i].field
			k.sent = (k.sent & ~bit) | (cur & bit)
		}
	}
}

struct Box {
	min_x f32
	min_y f32
	max_x f32
	max_y f32
}

// Bounds of the walls (Transform ± half sizes); without walls, of all Transform positions. Zero if there are none.
fn scene_box(w &ecs.World, reg &ecs.Registry) Box {
	t := reg.component(ecs.transform_id) or { return Box{} }
	wl := reg.component(ecs.wall_id) or { return Box{} }
	x := t.field_index('x') or { return Box{} }
	y := t.field_index('y') or { return Box{} }
	hx := wl.field_index('hx') or { return Box{} }
	hy := wl.field_index('hy') or { return Box{} }
	tf := w.store(ecs.transform_id)
	walls := w.store(ecs.wall_id)
	st := if walls.len() > 0 { walls } else { tf }
	mut x0, mut y0 := f32(math.max_f32), f32(math.max_f32)
	mut x1, mut y1 := -f32(math.max_f32), -f32(math.max_f32)
	for row in 0 .. st.len() {
		trow := tf.row_of(st.index_at(row)) or { continue }
		cx := math.f32_from_bits(u32(tf.get_raw(trow, x)))
		cy := math.f32_from_bits(u32(tf.get_raw(trow, y)))
		mut rx, mut ry := f32(0), f32(0)
		if walls.len() > 0 {
			rx = math.f32_from_bits(u32(walls.get_raw(row, hx)))
			ry = math.f32_from_bits(u32(walls.get_raw(row, hy)))
		}
		x0, y0 = math.min(x0, cx - rx), math.min(y0, cy - ry)
		x1, y1 = math.max(x1, cx + rx), math.max(y1, cy + ry)
	}
	return if x0 <= x1 { Box{x0, y0, x1, y1} } else { Box{} }
}

// The camera that shows the whole box in a w×h window, with a 5% margin on each side.
fn frame_camera(b Box, w int, h int) render.Camera {
	bw := b.max_x - b.min_x
	bh := b.max_y - b.min_y
	if w <= 0 || h <= 0 {
		return render.Camera{}
	}
	cx := (b.min_x + b.max_x) / 2
	cy := (b.min_y + b.max_y) / 2
	// A box without size (one point): default zoom there. Box{} gives the default camera.
	if bw <= 0 && bh <= 0 {
		return render.Camera{
			cx: cx
			cy: cy
		}
	}
	return render.Camera{
		cx:     cx
		cy:     cy
		view_h: math.max(bh, bw * f32(h) / f32(w)) * 1.1
	}
}

const play_log_ns = u64(250_000_000)
const play_log_max = 20

// Position in the runtime record ring. since_tick is inclusive, so the records of `last` already printed are counted.
struct LogCursor {
mut:
	last u64
	seen int
}

// Index of the first unprinted row (rows: every record with tick >= last, oldest first); moves the cursor past them.
fn (mut c LogCursor) start(rows []sim.ScriptError) int {
	mut n := 0
	for n < rows.len && n < c.seen && rows[n].tick == c.last {
		n++
	}
	if rows.len > 0 {
		c.last = rows[rows.len - 1].tick
		c.seen = 0
		for c.seen < rows.len && rows[rows.len - 1 - c.seen].tick == c.last {
			c.seen++
		}
	}
	return n
}

// What goes to stderr while playing: script log() records, runtime errors and failed reloads.
struct PlayLog {
mut:
	cur   LogCursor
	gen   u64
	tick  u64
	fails map[string]string // script name -> its last printed failure
}

fn (mut l PlayLog) poll(srv &protocol.Server) {
	if srv.world_generation() != l.gen {
		l.gen = srv.world_generation()
		l.cur = LogCursor{}
		l.tick = 0
	}
	if srv.tick() == l.tick {
		return
	}
	l.tick = srv.tick()
	rows := srv.runtime_errors(l.cur.last)
	defer {
		unsafe { rows.free() }
	}
	start := l.cur.start(rows)
	end := if rows.len - start > play_log_max { start + play_log_max } else { rows.len }
	for i in start .. end {
		print_record(rows[i])
	}
	if end < rows.len {
		n := (rows.len - end).str()
		more := '… ${n} more'
		eprintln(more)
		unsafe {
			n.free()
			more.free()
		}
	}
}

fn print_record(r sim.ScriptError) {
	line := record_line(r)
	eprintln(line)
	unsafe { line.free() }
}

// `[tick] value` for log(); `[tick] script:line:col code message` for an error, without the position if no script is named.
// Integers go through .str() and are freed: integer interpolation leaves a block behind under -gc none.
fn record_line(r sim.ScriptError) string {
	tick := r.tick.str()
	// The value text (info) or the code name (error).
	s := if r.kind == .info { value_text(r.value) } else { r.code.name() }
	defer {
		unsafe {
			tick.free()
			s.free()
		}
	}
	if r.kind == .info {
		return '[${tick}] ${s}'
	}
	if r.script == '' {
		return '[${tick}] ${s} ${r.message}'
	}
	line := r.line.str()
	col := r.col.str()
	defer {
		unsafe {
			line.free()
			col.free()
		}
	}
	return '[${tick}] ${r.script}:${line}:${col} ${s} ${r.message}'
}

fn value_text(v vscript.Value) string {
	return match vscript.tag(v) {
		.f64_ { vscript.as_f64(v).str() }
		.bool_ { vscript.as_bool(v).str() }
		.i32_ { vscript.as_i32(v).str() }
		.entity { u64(vscript.as_entity(v)).str() }
		.symbol { vscript.as_symbol(v).str() }
		.nil { 'nil' }
	}
}

fn refusal_text(r u8) string {
	return match r {
		protocol.refusal_recording { 'waiting: a layout change is refused while recording (1008)' }
		protocol.refusal_busy { 'waiting: edit in progress (1017)' }
		protocol.refusal_budget { 'refused: component budget exceeded (1015)' }
		else { 'waiting: the file cannot be read' }
	}
}

// What to print after poll_scripts made `tried` reload attempts: the failures that changed, and one line if another
// script was reloaded (or attempted). The caller frees the result.
fn (mut l PlayLog) reload_report(srv &protocol.Server, tried int) string {
	mut sb := strings.new_builder(256)
	mut fresh := 0
	mut pending := 0 // scripts whose reload is retried (and counted) on every poll
	for i in 0 .. srv.script_count() {
		info := srv.script_info_at(i)
		if info.refusal == protocol.refusal_recording || info.refusal == protocol.refusal_busy {
			pending++
		}
		failure := script_failure(srv, info)
		last := l.fails[info.name] or { '' }
		if failure == last {
			unsafe { failure.free() }
			continue
		}
		if failure != '' {
			fresh++
			sb.write_string(failure)
		}
		l.fails[info.name] = failure
		unsafe { last.free() }
	}
	if tried - pending > fresh {
		sb.writeln('vcore: script(s) reloaded (or attempted)')
	}
	out := sb.str()
	unsafe { sb.free() }
	return out
}

// The refusal and compile errors of one script as lines; empty if it has none.
fn script_failure(srv &protocol.Server, info protocol.ScriptInfo) string {
	if info.ok && info.refusal == protocol.refusal_none {
		return ''
	}
	mut sb := strings.new_builder(128)
	if info.refusal != protocol.refusal_none {
		line := 'vcore: ${info.name}: reload ${refusal_text(info.refusal)}'
		sb.writeln(line)
		unsafe { line.free() }
	}
	if !info.ok {
		for j, e in srv.script_compile_errors(info.name) {
			row := e.line.str()
			col := e.col.str()
			line := '${srv.script_compile_error_file(info.name, j)}:${row}:${col} ${e.message}'
			sb.writeln(line)
			unsafe {
				row.free()
				col.free()
				line.free()
			}
		}
	}
	out := sb.str()
	unsafe { sb.free() }
	return out
}

// Writes the recording; false if it was not saved.
fn stop_recording(mut srv protocol.Server, path string) bool {
	mut req := editor.ReqBuf{}
	req.begin('record.stop')
	req.param_str('path', path)
	req.param_bool('allow_truncated', true)
	resp := play_request(mut srv, req.end()) or {
		eprintln('vcore: recording not saved: ${err.msg()}')
		return false
	}
	v := protocol.parse(resp) or { return true }
	res := v.get('result') or { return true }
	if t := res.get('truncated') {
		if t.as_bool() {
			end := if e := res.get('end_tick') { u64(e.f64()) } else { u64(0) }
			eprintln('vcore: warning: the record buffer overflowed; the recording ends at tick ${end}')
		}
	}
	return true
}
