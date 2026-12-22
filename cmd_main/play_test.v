module main

import cmd
import ecs
import os
import protocol
import render
import sim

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
