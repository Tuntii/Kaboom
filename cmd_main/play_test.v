module main

import cmd
import ecs
import math
import os
import protocol
import render
import sim
import time
import vscript

fn held_only(key int) fn (int) bool {
	return fn [key] (vk int) bool {
		return vk == key
	}
}

fn test_input_mask_maps_both_layouts() {
	// bits: left, right, up, down, action, restart.
	for vk, bit in {
		0x41: 0
		0x25: 0
		0x44: 1
		0x27: 1
		0x57: 2
		0x26: 2
		0x53: 3
		0x28: 3
		0x20: 4
		0x52: 5
	} {
		assert input_mask(true, held_only(vk)) == u8(1) << bit, 'vk ${vk}'
	}
}

fn test_input_mask_zero_when_unfocused() {
	all := fn (vk int) bool {
		return true
	}
	assert input_mask(true, all) == 0b111111
	assert input_mask(false, all) == 0
}

fn test_input_commands_only_changed_bits() {
	mut out := []cmd.Command{len: 6}
	n := input_commands(0b0001, 0b0010, ecs.EntityID(7), 9, mut out)
	assert n == 2
	assert out[0].field == 0 && out[0].value == 0
	assert out[1].field == 1 && out[1].value == 1
	for c in out[..n] {
		assert c.kind == .set_field && c.source == .editor && c.entity == ecs.EntityID(7) && c.comp == 9
	}
	assert input_commands(0b0010, 0b0010, ecs.EntityID(7), 9, mut out) == 0
}

fn play_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

// Temporary game folder with a space and a non-ASCII letter in its name.
fn game_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'vcore play ${tag} é ${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

const test_scene = '{"format":"vscene","version":2,"capacity":64,"components":[{"name":"Input","fields":[{"name":"left","type":"bool"},{"name":"right","type":"bool"},{"name":"up","type":"bool"},{"name":"down","type":"bool"},{"name":"action","type":"bool"},{"name":"restart","type":"bool"}]}],"entities":[
{"components":{"Transform":{"x":0,"y":0},"Input":{}}}
]}'

fn test_play_preload_order_and_errors() {
	dir := game_dir('order')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut srv := play_server()
	defer {
		srv.close()
	}
	if _ := preload(mut srv, dir) {
		assert false, 'preload without scene.vscene must fail'
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), test_scene)!
	// b uses the component that a defines: it compiles only if a is loaded first.
	os.write_file(os.join_path(dir, 'b.vs'), '@event on_tick(e) with Hp {\n    e.Hp.v = 1\n}\n')!
	os.write_file(os.join_path(dir, 'a.vs'), '@component Hp { v f32 }\n')!
	preload(mut srv, dir)!
	assert srv.script_count() == 2
	assert srv.script_info_at(0).name == 'a' && srv.script_info_at(1).name == 'b'
	assert srv.script_info_at(1).ok
}

fn test_preload_survives_compile_error() {
	dir := game_dir('broken')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), test_scene)!
	os.write_file(os.join_path(dir, 'bad.vs'), '@event on_tick(e) {\n    x :=\n}\n')!
	os.write_file(os.join_path(dir, 'ok.vs'), '@component Hp { v f32 }\n')!
	mut srv := play_server()
	defer {
		srv.close()
	}
	preload(mut srv, dir)!
	assert srv.script_count() == 1
}

fn inside(c render.Camera, w int, h int, x f32, y f32) bool {
	sx, sy := c.scale(w, h) or { return false }
	return (x - c.cx) * sx >= -1 && (x - c.cx) * sx <= 1 && (y - c.cy) * sy >= -1
		&& (y - c.cy) * sy <= 1
}

fn test_frame_camera_keeps_box_visible() {
	for t in [
		// wide box in a tall window, tall box in a wide window.
		[10, -5, 110, 15, 300, 900],
		[-3, 20, 7, 220, 1600, 400],
	] {
		b := Box{f32(t[0]), f32(t[1]), f32(t[2]), f32(t[3])}
		c := frame_camera(b, t[4], t[5])
		for x in [b.min_x, b.max_x] {
			for y in [b.min_y, b.max_y] {
				assert inside(c, t[4], t[5], x, y), '${c} ${x} ${y}'
			}
		}
	}
	assert frame_camera(Box{}, 800, 600) == render.Camera{}
	// A box without size (one entity, no walls) keeps its center.
	assert frame_camera(Box{500, 300, 500, 300}, 800, 600) == render.Camera{
		cx: 500
		cy: 300
	}
}

fn test_keys_reach_input_and_leave_agent_requests_alone() {
	dir := game_dir('keys')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), test_scene)!
	mut srv := play_server()
	defer {
		srv.close()
	}
	preload(mut srv, dir)!
	mut keys := PlayKeys.new()
	keys.send(mut srv, 0b0010)
	srv.advance(1)
	id := srv.registry().find(ecs.input_name) or { panic('no Input') }
	store := srv.world().store(id)
	assert store.len() == 1
	assert store.get_raw(0, 1) == 1 && store.get_raw(0, 0) == 0
	resp := srv.handle('{"jsonrpc":"2.0","id":1,"method":"component.set","params":{"entity":999999,"component":"Input","field":"left","value":true}}') or {
		panic('no response')
	}
	assert !protocol.response_ok(resp), resp
}

fn test_log_cursor_skips_only_printed_records() {
	rows := [sim.ScriptError{
		tick: 3
	}, sim.ScriptError{
		tick: 3
	}, sim.ScriptError{
		tick: 4
	}]
	mut c := LogCursor{}
	assert c.start(rows[..1]) == 0
	assert c.last == 3 && c.seen == 1
	assert c.start(rows) == 1
	assert c.last == 4 && c.seen == 1
	assert c.start(rows[2..]) == 1
}

fn test_record_line_formats() {
	assert record_line(sim.ScriptError{
		tick:    12
		script:  'a'
		kind:    .info
		line:    3
		message: 'log'
		value:   vscript.val_f64(7)
	}) == '[12] 7.0'
	assert record_line(sim.ScriptError{
		tick:    4
		script:  'a'
		line:    1
		col:     2
		code:    .e_dead_entity
		message: 'entity is not alive'
	}) == '[4] a:1:2 E_DEAD_ENTITY entity is not alive'
	assert record_line(sim.ScriptError{
		tick:    880
		code:    .e_dead_entity
		message: 'entity is not alive'
	}) == '[880] E_DEAD_ENTITY entity is not alive'
}

// The watcher needs two polls that see the same file stamp, 250 ms apart.
fn poll_twice(mut srv protocol.Server, mut now &i64) int {
	mut n := 0
	for _ in 0 .. 2 {
		unsafe {
			*now += 250_000_000
		}
		n += srv.poll_scripts(*now)
	}
	return n
}

fn save(path string, src string) {
	// The write time has to change.
	time.sleep(30 * time.millisecond)
	os.write_file(path, src) or { panic(err) }
}

fn test_reload_report_prints_each_failure_once() {
	dir := game_dir('report')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), test_scene)!
	a := os.join_path(dir, 'a.vs')
	b := os.join_path(dir, 'b.vs')
	os.write_file(a, '@component A { v f32 }\n')!
	os.write_file(b, '@component B { v f32 }\n')!
	mut srv := play_server()
	defer {
		srv.close()
	}
	preload(mut srv, dir)!
	mut log := PlayLog{}
	mut now := i64(0)
	line := 'vcore: script(s) reloaded (or attempted)\n'

	save(a, '@event on_tick(e) {\n    x :=\n}\n')
	mut n := poll_twice(mut srv, mut &now)
	mut out := log.reload_report(srv, n)
	assert out.contains('a.vs:3:1') && !out.contains('reloaded'), out

	save(b, '@component B { v f32 }\n// changed\n')
	n = poll_twice(mut srv, mut &now)
	assert n == 1
	assert log.reload_report(srv, n) == line

	// A layout change is refused while recording, and retried on every poll.
	play_request(mut srv, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')!
	save(b, '@component B { v f32 w f32 }\n')
	n = poll_twice(mut srv, mut &now)
	out = log.reload_report(srv, n)
	assert out.contains('b: reload') && !out.contains('a.vs') && !out.contains('reloaded'), out
	// One poll: the retry is counted, nothing new is printed.
	now += 250_000_000
	n = srv.poll_scripts(now)
	assert n == 1
	assert log.reload_report(srv, n) == ''
}

fn input_field(srv &protocol.Server, field u16) u64 {
	id := srv.registry().find(ecs.input_name) or { panic('no Input') }
	return srv.world().store(id).get_raw(0, field)
}

fn request(mut srv protocol.Server, method string, params string) {
	play_request(mut srv, '{"jsonrpc":"2.0","id":1,"method":"${method}","params":${params}}') or {
		panic('${method}: ${err}')
	}
}

const input_scene = '{"format":"vscene","version":2,"capacity":64,"components":[{"name":"Input","fields":[{"name":"left","type":"bool"},{"name":"right","type":"bool"},{"name":"up","type":"bool"},{"name":"down","type":"bool"},{"name":"action","type":"bool"},{"name":"restart","type":"bool"}]}],"entities":[
{"components":{"Input":{}}}
]}'

fn test_host_keys_are_not_undo_steps() {
	dir := game_dir('undo')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), test_scene)!
	mut srv := play_server()
	defer {
		srv.close()
	}
	preload(mut srv, dir)!
	request(mut srv, 'component.set', '{"entity":0,"component":"Transform","field":"x","value":5}')
	mut keys := PlayKeys.new()
	for mask in [u8(0b0010), 0] {
		keys.send(mut srv, mask)
		srv.advance(1)
	}
	request(mut srv, 'history.undo', '{}')
	assert math.f32_from_bits(u32(srv.world().store(ecs.transform_id).get_raw(0, 0))) == 0
	assert input_field(srv, 1) == 0
}

fn test_keys_release_retry_and_new_world() {
	dir := game_dir('send')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'scene.vscene'), input_scene)!
	mut srv := protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 4, record_capacity: 1024 })!
	defer {
		srv.close()
	}
	preload(mut srv, dir)!
	mut keys := PlayKeys.new()
	// Six changes, four queue slots: the rejected two are sent on the next tick.
	keys.send(mut srv, 0b111111)
	srv.advance(1)
	assert input_field(srv, 3) == 1 && input_field(srv, 4) == 0
	keys.send(mut srv, 0b111111)
	srv.advance(1)
	assert input_field(srv, 4) == 1 && input_field(srv, 5) == 1
	// Release.
	keys.send(mut srv, 0b110010)
	srv.advance(1)
	assert input_field(srv, 0) == 0 && input_field(srv, 1) == 1 && input_field(srv, 3) == 0
	// A new world (same entity id): held keys are sent again.
	preload(mut srv, dir)!
	assert input_field(srv, 1) == 0
	keys.send(mut srv, 0b0010)
	srv.advance(1)
	assert input_field(srv, 1) == 1
	// Input removed and added back on the same entity.
	request(mut srv, 'component.remove', '{"entity":0,"component":"Input"}')
	keys.send(mut srv, 0b0010)
	srv.advance(1)
	request(mut srv, 'component.add', '{"entity":0,"component":"Input"}')
	keys.send(mut srv, 0b0010)
	srv.advance(1)
	assert input_field(srv, 1) == 1
}
