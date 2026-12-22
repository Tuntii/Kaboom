module protocol

import os
import time
import winfile
import sim
import cmd
import ecs
import memory
import vscript

fn new_server() Server {
	return Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

// Parses the response line into a Val; if there is no response, the test fails. The value stays valid until the next
// handle call.
fn call(mut s Server, line string) Val {
	out := s.handle(line) or { panic('no response: ${line}') }
	return parse(out) or { panic('response is not JSON: ${out}') }
}

// Returns null if the key is missing.
fn pick(v Val, key string) Val {
	return v.get(key) or { null_val() }
}

fn at(v Val, key string) Val {
	return pick(v, key)
}

fn has(v Val, key string) bool {
	return v.get(key) != none
}

// Text value; it is copied so that it survives an arena reset.
fn str_of(v Val) string {
	return v.str().clone()
}

// Child nodes of an array or object (for array elements).
fn items(v Val) []Val {
	mut out := []Val{}
	mut c := v.first()
	for !c.is_nil() {
		out << c
		c = c.next()
	}
	return out
}

// Error code; -1 if the response has no error.
fn error_code(v Val) int {
	e := v.get('error') or { return -1 }
	return int(pick(e, 'code').f64())
}

fn result_of(v Val) Val {
	return pick(v, 'result')
}

fn test_spawn_with_components_then_get() {
	mut s := new_server()
	defer {
		s.close()
	}
	r := call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}')
	assert pick(result_of(r), 'entity').f64() == 0
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"entity.get","params":{"entity":0}}'))
	comps := pick(g, 'components')
	tr := pick(comps, 'Transform')
	assert pick(tr, 'x').f64() == 1.5
	assert pick(tr, 'y').f64() == 0
	assert pick(pick(comps, 'Body'), 'vx').f64() == 2
}

fn test_errors_are_structured() {
	mut s := new_server()
	defer {
		s.close()
	}
	bad := call(mut s, '{broken')
	assert error_code(bad) == -32700
	assert at(bad, 'id').is_null()
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"nope"}')) == -32601
	// World empty: entity 0 does not exist yet.
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":1}}')) == 1001
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":5,"method":"entity.spawn","params":{"components":{"Nope":{}}}}')) == 1002
	assert s.engine.world.alive_count() == 0
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":6,"method":"entity.spawn","params":{"components":{"Transform":{"zz":1}}}}')) == 1003
	assert s.engine.world.alive_count() == 0
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":7,"method":"entity.spawn","params":{"components":{"Transform":{"x":"a"}}}}')) == -32602
	assert s.engine.world.alive_count() == 0
	assert error_code(call(mut s, '[1,2]')) == -32600
	// Create a real entity; the readonly check runs on this entity.
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":8,"method":"entity.spawn","params":{}}')) == -1
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":9,"method":"component.set","params":{"entity":0,"component":"Transform","field":"prev_x","value":1}}')) == 1009
	// The error response carries the component, field and hint in its data field.
	data := at(at(call(mut s,
		'{"jsonrpc":"2.0","id":10,"method":"component.set","params":{"entity":0,"component":"Transform","field":"prev_x","value":1}}'),
		'error'), 'data')
	assert str_of(pick(data, 'component')) == 'Transform'
	assert str_of(pick(data, 'field')) == 'prev_x'
	assert str_of(pick(data, 'hint')) != ''
}

fn test_blank_and_crlf_lines() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert s.handle('') == none
	assert s.handle('\r') == none
	r := call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.state_hash"}\r')
	assert at(r, 'id').f64() == 5
	assert has(r, 'result')
	// A request without an id is a notification: it gets no response, but it is executed.
	assert s.handle('{"jsonrpc":"2.0","method":"sim.step","params":{"n":1}}') == none
	assert s.engine.tick() == 1
}

fn test_malformed_input_never_panics() {
	mut s := new_server()
	defer {
		s.close()
	}
	lines := [
		'{"jsonrpc":"2.0","id":1}',
		'{"jsonrpc":"2.0","id":1,"method":5}',
		'{"jsonrpc":"2.0","id":{},"method":"sim.step"}',
		'{"jsonrpc":"2.0","id":1,"method":"entity.get","params":[1]}',
		'{"jsonrpc":"2.0","id":1,"method":"entity.get","params":{"entity":1e300}}',
		'{"jsonrpc":"2.0","id":1,"method":"entity.get","params":{"entity":true}}',
		'{"jsonrpc":"2.0","id":1,"method":"sim.step","params":{"n":2.5}}',
		'{"jsonrpc":"2.0","id":1,"method":"query.entities","params":{"with":"Transform"}}',
		'{"jsonrpc":"2.0","id":1,"method":"query.entities","params":{"with":[1]}}',
		'{"jsonrpc":"2.0","id":1,"method":"query.entities","params":{"with":[],"limit":-1}}',
		'{"jsonrpc":"2.0","id":1,"method":"record.stop"}',
		'{"jsonrpc":"2.0","id":1,"method":"record.stop","params":{"path":""}}',
		'{"jsonrpc":"2.0","id":1,"method":"replay.run","params":{"path":"no/such/file.vrec"}}',
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":5}}}',
		'{"jsonrpc":"2.0","id":1,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x"}}',
		'5',
		'"x"',
		'null',
		'{"id":1,"method":"entity.get","params":{"entity":18446744073709551615}}',
	]
	for line in lines {
		out := s.handle(line) or { continue }
		parse(out) or { panic('response is not JSON: ${out}') }
	}
}

fn test_string_id_is_echoed() {
	mut s := new_server()
	defer {
		s.close()
	}
	r := call(mut s, '{"jsonrpc":"2.0","id":"abc","method":"sim.state_hash"}')
	assert str_of(at(r, 'id')) == 'abc'
}

fn test_capacity_full_spawn() {
	mut s := new_server()
	defer {
		s.close()
	}
	for i in 0 .. 64 {
		r := call(mut s, '{"jsonrpc":"2.0","id":${i},"method":"entity.spawn"}')
		assert has(r, 'result')
	}
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":99,"method":"entity.spawn"}')) == 1006
	assert s.engine.world.alive_count() == 64
}

fn test_queue_full_spawn_with_components() {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 2, record_capacity: 64 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	// 1 spawn + 2 commands (Transform + x) + 2 commands (Body + vx) = 5 > 2.
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Body":{"vx":1}}}}')) == 1007
	assert s.engine.world.alive_count() == 0
	// 1 spawn + 1 command (Body) = 2 <= 2.
	assert has(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Body":{}}}}'), 'result')
}

fn test_query_and_step() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	q := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"query.entities","params":{"with":["Body"]}}'))
	ids := items(pick(q, 'entities'))
	assert ids.len == 2
	assert ids[0].f64() == 0
	assert ids[1].f64() == 2
	assert pick(q, 'count').f64() == 2
	lim := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":5,"method":"query.entities","params":{"with":["Body"],"limit":1}}'))
	assert items(pick(lim, 'entities')).len == 1
	assert items(pick(lim, 'entities'))[0].f64() == 0
	assert pick(lim, 'count').f64() == 2
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":6,"method":"query.entities","params":{"with":["Nope"]}}')) == 1002
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":7,"method":"sim.step","params":{"n":0}}')) == -32602
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":8,"method":"sim.step","params":{"n":1000001}}')) == -32602
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":9,"method":"sim.step"}')) == -32602
	t := result_of(call(mut s, '{"jsonrpc":"2.0","id":10,"method":"sim.step","params":{"n":10}}'))
	assert pick(t, 'tick').f64() == 10
}

fn test_record_start_works_on_any_world() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"record.stop","params":{"path":"x.vrec"}}')) == 1008
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":5}}')
	assert has(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"record.start"}'), 'result')
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"record.start"}')) == 1008
}

fn test_sim_reset_and_scene_load_refused_while_recording() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_refuse_${os.getpid()}.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.start"}')
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.reset"}')) == 1008
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"scene.load","params":{"path":"${path}"}}')) == 1008
	assert has(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"entity.get","params":{"entity":0}}'), 'result')
}

// The loaded scene is saved after a few ticks and edits; the replay hash is the same as the live hash.
fn test_record_from_loaded_scene_replays() {
	mut s := new_server()
	defer {
		s.close()
	}
	scene := os.join_path(os.temp_dir(), 'vcore_protocol_loaded_${os.getpid()}.vscene').replace('\\', '/')
	path := os.join_path(os.temp_dir(), 'vcore_protocol_loaded_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(scene) or {}
		os.rm(path) or {}
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Body":{"vx":3}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":-4}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"scene.save","params":{"path":"${scene}"}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"scene.load","params":{"path":"${scene}"}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":20}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":6,"method":"record.start"}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":7,"method":"entity.spawn","params":{"components":{"Transform":{"x":9},"Body":{"vy":1}}}}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":8,"method":"component.set","params":{"entity":1,"component":"Body","field":"vx","value":5}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":9,"method":"sim.step","params":{"n":30}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":10,"method":"entity.despawn","params":{"entity":0}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":11,"method":"sim.step","params":{"n":10}}')
	stop := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":12,"method":"record.stop","params":{"path":"${path}"}}'))
	assert pick(stop, 'end_tick').f64() == 60
	live := result_of(call(mut s, '{"jsonrpc":"2.0","id":13,"method":"sim.state_hash"}'))
	live_hash := str_of(pick(live, 'hash'))
	assert str_of(pick(stop, 'hash')) == live_hash
	replay := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":14,"method":"replay.run","params":{"path":"${path}"}}'))
	assert pick(replay, 'end_tick').f64() == 60
	assert str_of(pick(replay, 'hash')) == live_hash
}

// If one byte of the version 2 body is corrupted, the checksum rejects it; the error is returned from replay.run as io_error (1010).
fn test_replay_corrupted_v2_checksum_is_io_error() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_corrupt_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":3}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"record.stop","params":{"path":"${path}"}}')
	mut data := os.read_bytes(path) or { panic(err) }
	data[data.len - 1] ^= 0x01
	os.write_file_array(path, data) or { panic(err) }
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":5,"method":"replay.run","params":{"path":"${path}"}}')) == 1010
}

fn test_record_roundtrip_and_replay_run() {
	mut s := new_server()
	defer {
		s.close()
	}
	// The JSON text requires backslash escapes; the path is given with forward slashes.
	path := os.join_path(os.temp_dir(), 'vcore_protocol_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Body":{"vx":3}}}}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Body","field":"vx","value":5}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":100}}')
	stop := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":5,"method":"record.stop","params":{"path":"${path}"}}'))
	// spawn Transform {x} adds two inner prev_* writes (spawn, add T, set x, set prev_x, set prev_y, add B, set vx, set vx).
	assert pick(stop, 'commands').f64() == 8
	assert pick(stop, 'end_tick').f64() == 100
	stop_hash := str_of(pick(stop, 'hash'))
	live := result_of(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"sim.state_hash"}'))
	live_hash := str_of(pick(live, 'hash'))
	assert stop_hash == live_hash
	replay := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":7,"method":"replay.run","params":{"path":"${path}"}}'))
	assert pick(replay, 'end_tick').f64() == 100
	assert str_of(pick(replay, 'hash')) == live_hash
}

fn test_io_errors_map_to_1010() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"replay.run","params":{"path":"no/such/file.vrec"}}')) == 1010
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"record.start"}')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"no_such_dir_vcore/x.vrec"}}')) == 1010
}

fn test_component_add_remove_set() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"component.add","params":{"entity":0,"component":"Body"}}')) == 1004
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"component.add","params":{"entity":0,"component":"Nope"}}')) == 1002
	assert has(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"component.add","params":{"entity":0,"component":"Transform","values":{"x":2}}}'), 'result')
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":5,"method":"entity.get","params":{"entity":0}}'))
	assert pick(pick(pick(g, 'components'), 'Transform'), 'x').f64() == 2
	assert has(call(mut s,
		'{"jsonrpc":"2.0","id":6,"method":"component.remove","params":{"entity":0,"component":"Body"}}'), 'result')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":7,"method":"component.remove","params":{"entity":0,"component":"Body"}}')) == 1005
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":8,"method":"component.set","params":{"entity":0,"component":"Body","field":"vx","value":1}}')) == 1005
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":9,"method":"component.set","params":{"entity":0,"component":"Transform","field":"zz","value":1}}')) == 1003
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":10,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":"a"}}')) == -32602
	assert has(call(mut s,
		'{"jsonrpc":"2.0","id":11,"method":"entity.despawn","params":{"entity":0}}'), 'result')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":12,"method":"entity.despawn","params":{"entity":0}}')) == 1001
}

fn test_entity_ids_must_be_non_negative_integers() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.get","params":{"entity":-1}}')) == -32602
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"entity.get","params":{"entity":1.5}}')) == -32602
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"entity.get","params":{"entity":"0"}}')) == -32602
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"entity.get","params":{"entity":0}}')) == 1001
}

fn test_schema_components_and_commands() {
	mut s := new_server()
	defer {
		s.close()
	}
	comps := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"schema.components"}')),
		'components'))
	assert comps.len == 6
	assert str_of(at(comps[0], 'name')) == 'Transform'
	fields := items(at(comps[0], 'fields'))
	assert str_of(at(fields[2], 'name')) == 'prev_x'
	assert at(fields[2], 'readonly').as_bool() == true
	assert str_of(at(fields[0], 'unit')) == 'm'
	cmds := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"schema.commands"}')),
		'commands'))
	assert cmds.len >= 13
}

fn test_schema_components_lists_m5() {
	mut s := new_server()
	defer {
		s.close()
	}
	comps := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"schema.components"}')),
		'components'))
	assert str_of(at(comps[3], 'name')) == 'Dynamics'
	assert str_of(at(comps[4], 'name')) == 'Collider'
	assert str_of(at(comps[5], 'name')) == 'Wall'
	sprite := items(at(comps[2], 'fields'))
	assert str_of(at(sprite[4], 'name')) == 'h'
	assert str_of(at(sprite[5], 'name')) == 'shape'
}

fn test_sim_reset_clears_world() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":5}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.reset"}')
	assert s.engine.world.alive_count() == 0
	h := result_of(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.state_hash"}'))
	assert pick(h, 'tick').f64() == 0
	assert str_of(pick(h, 'hash')).len == 18
	assert str_of(pick(h, 'hash')).starts_with('0x')
}

fn test_f32_overflow_is_emitted_as_string_not_inf() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":3.4028234663852886e38},"Body":{"vx":3.4028234663852886e38}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":1}}')
	// The movement overflows x; the output must remain valid JSON, with inf written as a string.
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"entity.get","params":{"entity":0}}'))
	tr := pick(pick(g, 'components'), 'Transform')
	assert str_of(pick(tr, 'x')) == 'inf'
	assert pick(tr, 'y').f64() == 0
}

fn test_f32_input_out_of_range_is_rejected_unchanged() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":2}}}}')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":1e39}}')) == -32602
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":-1e39}}')) == -32602
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"entity.get","params":{"entity":0}}'))
	assert pick(pick(pick(g, 'components'), 'Transform'), 'x').f64() == 2
}

// A set that would put Sprite.r outside [0, 1] is rejected and the value does not change; a value inside the range is
// accepted.
fn test_range_violation_on_set_is_rejected_unchanged() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Sprite":{"r":0.25}}}}')
	bad := call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"component.set","params":{"entity":0,"component":"Sprite","field":"r","value":1.5}}')
	assert error_code(bad) == -32602
	data := at(at(bad, 'error'), 'data')
	assert str_of(pick(data, 'hint')) == 'Sprite.r must be in [0, 1]'
	assert str_of(pick(data, 'component')) == 'Sprite'
	assert str_of(pick(data, 'field')) == 'r'
	assert has(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Sprite","field":"r","value":0.5}}'), 'result')
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"entity.get","params":{"entity":0}}'))
	assert pick(pick(pick(g, 'components'), 'Sprite'), 'r').f64() == 0.5
}

// An out-of-range value on spawn returns an error, and no entity is created.
fn test_range_violation_on_spawn_creates_nothing() {
	mut s := new_server()
	defer {
		s.close()
	}
	bad := call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Sprite":{"size":-1}}}}')
	assert error_code(bad) == -32602
	data := at(at(bad, 'error'), 'data')
	assert str_of(pick(data, 'hint')) == 'Sprite.size must be in [0, 1000]'
	assert str_of(pick(data, 'component')) == 'Sprite'
	assert str_of(pick(data, 'field')) == 'size'
	assert s.engine.world.alive_count() == 0
}

fn test_jsonrpc_member_must_be_2_0() {
	mut s := new_server()
	defer {
		s.close()
	}
	// No version member: the request does not run, and the id is echoed back.
	r := call(mut s, '{"id":1,"method":"sim.step","params":{"n":1}}')
	assert error_code(r) == -32600
	assert at(r, 'id').f64() == 1
	// Version "1.0": still does not run.
	r2 := call(mut s, '{"jsonrpc":"1.0","id":2,"method":"sim.step","params":{"n":1}}')
	assert error_code(r2) == -32600
	assert at(r2, 'id').f64() == 2
	// Notification (no id) with a wrong version: no response, not executed.
	assert s.handle('{"method":"sim.step","params":{"n":1}}') == none
	assert s.handle('{"jsonrpc":"1.0","method":"sim.step","params":{"n":1}}') == none
	h := result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.state_hash"}'))
	assert pick(h, 'tick').f64() == 0
}

// Writes the record file directly; the inputs are used for broken records that cannot be produced through the server.
fn write_recording(path string, entity ecs.EntityID, world_capacity u32) {
	region := memory.reserve(1 << 16) or { panic('reserve failed') }
	defer {
		memory.release(region)
	}
	mut a := memory.LinearArena.new(region, 1 << 16)
	mut rec := cmd.Recorder.new(mut a, 4) or { panic('Recorder.new none') }
	rec.start([]u8{}, 0)
	rec.append(0, cmd.Command{ kind: .set_field, source: .agent, entity: entity, comp: 0, field: 0, value: 0 })
	rec.save(path, world_capacity, 1) or { panic(err) }
}

fn test_record_stop_io_failure_keeps_recording() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	bad := os.join_path(os.temp_dir(), 'vcore_no_such_dir', 'x.vcrec').replace('\\', '/')
	failed := call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${bad}"}}')
	assert error_code(failed) == 1010
	assert str_of(at(at(at(failed, 'error'), 'data'), 'hint')).contains('retry record.stop')
	path := os.join_path(os.temp_dir(), 'vcore_protocol_keep_${os.getpid()}.vcrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	stop := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"record.stop","params":{"path":"${path}"}}'))
	assert pick(stop, 'commands').f64() >= 1
}

fn test_replay_divergence_maps_to_1011() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_diverge_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	// set_field on an entity that was never spawned: loading passes, but replay diverges.
	write_recording(path, ecs.make_entity(9999, 0), 64)
	bad := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"replay.run","params":{"path":"${path}"}}')
	assert error_code(bad) == 1011
	assert str_of(at(at(at(bad, 'error'), 'data'), 'hint')).starts_with('replay diverged: tick 0 entry 0 ')
}

fn test_replay_capacity_too_large_is_1010() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_capacity_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	write_recording(path, ecs.make_entity(0, 0), 128) // server capacity 64
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"replay.run","params":{"path":"${path}"}}')) == 1010
}

fn test_deep_nesting_is_rejected_without_crash() {
	mut s := new_server()
	defer {
		s.close()
	}
	deep := '['.repeat(10000) + ']'.repeat(10000)
	assert error_code(call(mut s, deep)) == -32700
	// Depth 10 is below the limit and keeps running.
	ok := '{"jsonrpc":"2.0","id":1,"method":"sim.state_hash","params":{"x":' + '['.repeat(10) + ']'.repeat(10) + '}}'
	assert has(call(mut s, ok), 'result')
}

// Large integers (e.g. 2^32) must be written as integers; the "4.294967296e+09" form is not accepted.
fn test_large_integer_ids_print_as_integers() {
	mut s := new_server()
	defer {
		s.close()
	}
	out := s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.get","params":{"entity":4294967296}}') or {
		panic('no response')
	}
	assert out.contains('"entity":4294967296'), out
	assert !out.contains('e+'), out
}

// When the arena is full, the response is the fixed -32600 line, which needs no arena.
fn test_arena_exhaustion_returns_static_error() {
	mut s := new_server()
	defer {
		s.close()
	}
	mut small := []u8{len: 64}
	arena_set(&u8(small.data), 64)
	out := s.handle('{"jsonrpc":"2.0","id":1,"method":"sim.state_hash"}') or { panic('no response') }
	assert out.contains('request or response too large'), out
	assert out.contains('"code":-32600'), out
	arena_set(s.req_region, request_arena_bytes(s.cfg))
	assert has(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.state_hash"}'), 'result')
}

// A \u0000 escape inside quotes is not accepted as NUL: the text would be cut at strlen.
fn test_escaped_nul_is_parse_error() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert error_code(call(mut s, r'{"jsonrpc":"2.0","id":1,"method":"sim.step\u0000x"}')) == -32700
	assert error_code(call(mut s, r'{"jsonrpc":"2.0","id":1,"me\u0000thod":"sim.step"}')) == -32700
}

// A raw NUL byte is rejected anywhere in the line.
fn test_raw_nul_byte_is_parse_error() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"me\x00thod":"sim.step"}')) == -32700
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"sim.step"}\x00')) == -32700
}

// The u0000 text after an escaped backslash is not NUL: the request runs.
fn test_escaped_backslash_u0000_is_not_nul() {
	mut s := new_server()
	defer {
		s.close()
	}
	r := call(mut s, r'{"jsonrpc":"2.0","id":2,"method":"sim.state_hash","params":{"x":"\\u0000"}}')
	assert has(r, 'result')
	assert !has(r, 'error')
}

// A closed server gives a fixed error response; it does not touch the arena.
fn test_request_after_close_reports_closed() {
	mut s := new_server()
	s.close()
	out := s.handle('{"jsonrpc":"2.0","id":1,"method":"sim.state_hash"}') or { panic('no response') }
	assert out.contains('server is closed; create a new server'), out
	assert out.contains('"code":-32603'), out
	assert !out.contains('too large'), out
}

fn test_sim_pause_and_resume() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert !s.paused()
	r := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"sim.pause"}')
	assert pick(result_of(r), 'paused').as_bool() == true
	assert s.paused()
	r2 := call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.resume"}')
	assert pick(result_of(r2), 'paused').as_bool() == false
	assert !s.paused()
}

fn test_advance_is_noop_while_paused() {
	mut s := new_server()
	defer {
		s.close()
	}
	s.advance(2)
	assert s.engine.tick() == 2
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"sim.pause"}')
	s.advance(5)
	assert s.engine.tick() == 2
	// sim.step also works while paused by the protocol.
	r := call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":3}}')
	assert pick(result_of(r), 'tick').f64() == 5
}

fn test_screenshot_without_hook_is_no_renderer() {
	mut s := new_server()
	defer {
		s.close()
	}
	r := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"capture.screenshot","params":{"path":"a.png"}}')
	assert error_code(r) == 1013
	assert str_of(pick(pick(pick(r, 'error'), 'data'), 'hint')) == 'screenshots need a window: start vcore run'
}

// Named hook: a function value does not produce a closure (V closure code clashes with the cJSON macros).
fn hook_disk_full(path string) !(int, int) {
	return error('disk full')
}

fn hook_64x32(path string) !(int, int) {
	return 64, 32
}

fn test_screenshot_hook_error_is_io_error() {
	mut s := new_server()
	defer {
		s.close()
	}
	s.set_capture(hook_disk_full)
	r := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"capture.screenshot","params":{"path":"a.png"}}')
	assert error_code(r) == 1010
	assert str_of(pick(pick(pick(r, 'error'), 'data'), 'hint')).contains('disk full')
}

fn test_screenshot_hook_result() {
	mut s := new_server()
	defer {
		s.close()
	}
	s.set_capture(hook_64x32)
	r := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"capture.screenshot","params":{"path":"shots/a.png"}}')
	res := result_of(r)
	assert pick(res, 'width').f64() == 64
	assert pick(res, 'height').f64() == 32
	assert str_of(pick(res, 'path')) == 'shots/a.png'
}

// 100k entities: the query response must fit in the request arena; the bytes used stay below the 256 B/entity budget.
fn test_query_entities_at_100k_scale() {
	mut s := Server.new(sim.Config{ capacity: 100_000 }) or { panic(err) }
	defer {
		s.close()
	}
	for i in 0 .. 100_000 {
		r := call(mut s, '{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Transform":{"x":1}}}}')
		assert has(r, 'result'), 'spawn ${i} failed'
	}
	out := s.handle('{"jsonrpc":"2.0","id":7,"method":"query.entities","params":{"with":["Transform"]}}') or { panic('no response') }
	// Measured before parsing: only the bytes used by the response tree are counted.
	used := arena_used()
	assert used <= u64(100_000) * 256, 'query response used ${used} bytes; budget 256 B/entity'
	r := parse(out) or { panic('response is not JSON') }
	assert !has(r, 'error'), 'query returned an error'
	res := result_of(r)
	assert pick(res, 'count').f64() == 100_000
	assert items(pick(res, 'entities')).len == 100_000
}

// If the response does not fit in the arena, the error response carries the real request id and gives the limit hint.
fn test_too_large_response_keeps_request_id() {
	mut s := Server.new(sim.Config{ capacity: 256 }) or { panic(err) }
	defer {
		s.close()
	}
	for i in 0 .. 200 {
		_ = call(mut s, '{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Transform":{"x":1}}}}')
	}
	arena_set(s.req_region, 8192)
	out := s.handle('{"jsonrpc":"2.0","id":42,"method":"query.entities","params":{"with":["Transform"]}}') or {
		panic('no response')
	}
	r := parse(out) or { panic('response is not JSON: ${out}') }
	assert error_code(r) == -32600, out
	assert pick(r, 'id').f64() == 42, out
	assert str_of(at(at(at(r, 'error'), 'data'), 'hint')) == 'response too large; use the limit parameter', out
	arena_set(s.req_region, request_arena_bytes(s.cfg))
}

// If a text id is longer than 64 bytes, it is truncated in the response; enough for memory safety, and the id is not
// lost.
fn test_too_large_response_truncates_long_string_id() {
	mut s := Server.new(sim.Config{ capacity: 256 }) or { panic(err) }
	defer {
		s.close()
	}
	for i in 0 .. 200 {
		_ = call(mut s, '{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Transform":{"x":1}}}}')
	}
	arena_set(s.req_region, 8192)
	long_id := 'x'.repeat(80)
	out := s.handle('{"jsonrpc":"2.0","id":"${long_id}","method":"query.entities","params":{"with":["Transform"]}}') or {
		panic('no response')
	}
	r := parse(out) or { panic('response is not JSON: ${out}') }
	assert error_code(r) == -32600, out
	assert str_of(pick(r, 'id')) == 'x'.repeat(64), out
	arena_set(s.req_region, request_arena_bytes(s.cfg))
}

// The response holds no reference to the request line: even after the line is freed and overwritten, the response is correct.
fn test_response_does_not_reference_request_line() {
	mut s := new_server()
	defer {
		s.close()
	}
	line := '{"jsonrpc":"2.0","id":"req-1","method":"sim.state_hash"}'.clone()
	out := s.handle(line) or { panic('no response') }
	unsafe { line.free() }
	mut junk := []u8{len: 64, init: u8(0x41)}
	assert junk.len == 64
	r := parse(out) or { panic('response is not JSON: ${out}') }
	assert str_of(pick(r, 'id')) == 'req-1', out
	assert has(r, 'result')
}

// The source parameter is written to the record: handle_from(.editor) records its inputs as editor.
fn test_handle_from_editor_source_recorded() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_src_editor_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = s.handle_from('{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}', .editor) or { panic('no response') }
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${path}"}}')
	rec := cmd.load_recording(path) or { panic('recording unreadable') }
	assert rec.entries.len > 0
	for e in rec.entries {
		assert e.cmd.source == .editor
	}
}

fn test_handle_defaults_to_agent() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_src_agent_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${path}"}}')
	rec := cmd.load_recording(path) or { panic('recording unreadable') }
	assert rec.entries.len > 0
	for e in rec.entries {
		assert e.cmd.source == .agent
	}
}

// entity.spawn with Transform {x, y} seeds prev_x/prev_y with the same values.
fn test_spawn_seeds_prev() {
	mut s := new_server()
	defer {
		s.close()
	}
	sp := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":3,"y":4}}}}'))
	id := u64(pick(sp, 'entity').f64())
	got := result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.get","params":{"entity":${id}}}'))
	tr := pick(pick(got, 'components'), 'Transform')
	assert pick(tr, 'prev_x').f64() == 3
	assert pick(tr, 'prev_y').f64() == 4
}

fn t_get_u32(data []u8, off int) u32 {
	mut v := u32(0)
	for b in 0 .. 4 {
		v |= u32(data[off + b]) << u32(8 * b)
	}
	return v
}

fn t_get_u64(data []u8, off int) u64 {
	mut v := u64(0)
	for b in 0 .. 8 {
		v |= u64(data[off + b]) << u64(8 * b)
	}
	return v
}

fn t_put_u32(mut data []u8, off int, v u32) {
	for b in 0 .. 4 {
		data[off + b] = u8(v >> u32(8 * b))
	}
}

fn t_fnv32(body []u8) u32 {
	mut h := u64(0xcbf29ce484222325)
	for b in body {
		h = (h ^ u64(b)) * u64(0x100000001b3)
	}
	return u32(h)
}

// The snapshot's schema (Transform x field size) is changed and both checksums are re-sealed: 1010 is expected.
fn test_replay_rejects_snapshot_with_different_schema_as_1010() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_schema_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"record.stop","params":{"path":"${path}"}}')
	mut data := os.read_bytes(path) or { panic(err) }
	// Recording: header 32 bytes, start_tick at 32, snapshot_len at 40, snapshot at 48. Snapshot of an empty world:
	// header 36 bytes, store 0 field count at 36, first field size at 40.
	snap := 48
	snap_len := int(t_get_u64(data, 40))
	assert t_get_u32(data, snap + 12) == 6
	assert t_get_u32(data, snap + 40) == 4
	data[snap + 40] = 9
	t_put_u32(mut data, snap + 32, t_fnv32(data[snap + 36..snap + snap_len]))
	t_put_u32(mut data, 12, t_fnv32(data[32..]))
	os.write_file_array(path, data) or { panic(err) }
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"replay.run","params":{"path":"${path}"}}')) == 1010
}

// Server counters for the editor and layout: change_count increases when the world changes and on a simulation step.
fn test_change_count_tick_and_history_lens() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert s.change_count() == 0
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	spawned := s.change_count()
	assert spawned > 0
	call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":3}}')
	assert s.tick() == 3
	assert s.change_count() == spawned + 3, 'sim.step is counted on every step (R6)'
	undo, redo := s.history_lens()
	assert undo == 1 && redo == 0
	call(mut s, '{"jsonrpc":"2.0","id":3,"method":"history.undo"}')
	assert s.change_count() > spawned
	undo2, redo2 := s.history_lens()
	assert undo2 == 0 && redo2 == 1
}

// A failed request does not change the counter.
fn test_failed_request_leaves_change_count() {
	mut s := new_server()
	defer {
		s.close()
	}
	before := s.change_count()
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.despawn","params":{"entity":999}}')
	assert s.change_count() == before
}

// Partial batch: the queue applies every command; the counter counts only the successful commands, and the error is the first failing command.
fn test_partial_batch_counts_ok_commands() {
	mut s := new_server()
	defer {
		s.close()
	}
	before := s.change_count()
	cmds := [
		cmd.Command{
			kind:   .despawn
			source: .agent
			entity: ecs.EntityID(u64(999))
		},
		cmd.Command{
			kind:   .spawn
			source: .agent
		},
	]
	s.commit(cmds) or {
		assert s.change_count() == before + 1, 'partial batch: ${s.change_count()} - ${before}'
		return
	}
	assert false, 'a failing command must return an error'
}

// scene.load and sim.reset change the world: the counter increases.
fn test_scene_load_and_reset_change_count() {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c5_cc_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}')
	before_reset := s.change_count()
	call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.reset"}')
	assert s.change_count() > before_reset, 'sim.reset counted'
	before_load := s.change_count()
	call(mut s, '{"jsonrpc":"2.0","id":4,"method":"scene.load","params":{"path":"${path}"}}')
	assert s.change_count() > before_load, 'scene.load is counted'
}

// sim.step and advance(1) (not paused) increase the counter; advance(0) and pausing do not.
fn test_sim_step_and_advance_change_count() {
	mut s := new_server()
	defer {
		s.close()
	}
	before := s.change_count()
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"sim.step","params":{"n":1}}')
	assert s.change_count() == before + 1
	s.advance(1)
	assert s.change_count() == before + 2
	s.advance(0)
	assert s.change_count() == before + 2
	call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.pause"}')
	s.advance(5)
	assert s.change_count() == before + 2, 'paused advance is not counted'
}

// Response helpers: success, error and error message (hint takes priority).
fn test_response_helpers() {
	mut s := new_server()
	defer {
		s.close()
	}
	ok_line := s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}') or { panic('no response') }
	assert response_ok(ok_line)
	assert (response_entity(ok_line) or { ecs.EntityID(u64(999)) }) == ecs.EntityID(u64(0))
	err_line := s.handle('{"jsonrpc":"2.0","id":2,"method":"scene.load","params":{"path":"missing_file.vscene"}}') or {
		panic('no response')
	}
	assert !response_ok(err_line)
	assert response_error_message(err_line).contains('could not read file')
	assert response_entity(err_line) == none
}

// The world generation increases on sim.reset and scene.load; the loaded path is kept as the last path. A long path is rejected.
fn test_world_generation_and_last_load_path() {
	dir := os.temp_dir().replace('\\', '/')
	path := '${dir}/vcore_m4c_fix_gen_${os.getpid()}.vscene'
	defer {
		os.rm(path) or {}
	}
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path}"}}')
	assert s.last_load_path().len == 0, 'no path at the start'
	g0 := s.world_generation()
	call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.reset"}')
	g1 := s.world_generation()
	assert g1 > g0, 'sim.reset must increase the world generation'
	call(mut s, '{"jsonrpc":"2.0","id":4,"method":"scene.load","params":{"path":"${path}"}}')
	assert s.world_generation() > g1, 'scene.load must increase the world generation'
	assert s.last_load_path() == path, 'last path: ${s.last_load_path()}'
	long := 'x'.repeat(last_path_cap + 1)
	resp := s.handle('{"jsonrpc":"2.0","id":5,"method":"scene.load","params":{"path":"${long}"}}') or { panic('no response') }
	assert resp.contains('"error"'), 'long path must be rejected: ${resp}'
	assert s.last_load_path() == path, 'a rejected path must not change the last path'
}

fn test_physics_stats_method() {
	mut s := new_server()
	defer {
		s.close()
	}
	for x in ['0', '0.15'] {
		r := call(mut s,
			'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":${x}},"Body":{},"Collider":{"radius":0.1},"Dynamics":{}}}}')
		assert error_code(r) == -1
	}
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":1}}')) == -1
	st := result_of(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.physics_stats"}'))
	assert pick(st, 'contacts').f64() == 1
	assert pick(st, 'dynamic').f64() == 2
	assert pick(st, 'dropped_contacts').f64() == 0
	assert pick(st, 'dropped_events').f64() == 0
	assert pick(st, 'dropped_spawn_events').f64() == 0
	assert pick(st, 'dropped_runtime_errors').f64() == 0
	assert pick(st, 'walls').f64() == 0
	assert pick(st, 'cell_size').f64() > 0
	cmds := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"schema.commands"}')),
		'commands'))
	mut found := false
	for c in cmds {
		if str_of(at(c, 'method')) == 'sim.physics_stats' {
			found = true
		}
	}
	assert found
}

// While a script is loaded, the step leaves a script command in the queue; entity.spawn must still return the new entity's id.
fn test_spawn_returns_new_id_with_script_pending() {
	mut s := new_server()
	defer {
		s.close()
	}
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Sprite":{}}}}')
	res := vscript.compile('r', '@event on_tick(e) with Sprite {\n\te.Sprite.r = e.Sprite.r + 1\n}\n',
		s.reg())
	ch := res.chunk or { panic('compile error') }
	s.engine.load_script('r', ch) or { panic(err) }
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":1}}')
	r := call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Body":{"vx":2}}}}')
	assert pick(result_of(r), 'entity').f64() == 1
	g := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":4,"method":"entity.get","params":{"entity":1}}'))
	assert pick(pick(pick(g, 'components'), 'Body'), 'vx').f64() == 2
}

fn script_load_call(mut s Server, name string, src string) Val {
	// src is escaped by hand as JSON text (the test uses only \n and ").
	esc := src.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n')
	return result_of(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"${name}","source":"${esc}"}}'))
}

fn test_failed_reload_keeps_old() {
	mut s := new_server()
	defer {
		s.close()
	}
	good := '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.5\n}\n'
	r := script_load_call(mut s, 'rule', good)
	assert at(r, 'ok').as_bool()
	id := int(at(r, 'script_id').f64())
	h1 := str_of(at(items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"script.list"}')), 'scripts'))[0],
		'source_hash'))
	bad := script_load_call(mut s, 'rule', '@event on_tick(e) with Nope {\n}\n')
	assert !at(bad, 'ok').as_bool()
	assert items(at(bad, 'errors')).len == 1
	assert str_of(at(items(at(bad, 'errors'))[0], 'file')) == 'rule'
	lst := items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"script.list"}')), 'scripts'))
	assert lst.len == 1
	assert str_of(at(lst[0], 'source_hash')) == h1
	assert int(at(lst[0], 'script_id').f64()) == id
	assert items(at(lst[0], 'handlers')).map(str_of(it)) == ['on_tick']
	// The old version keeps running.
	call(mut s, '{"jsonrpc":"2.0","id":4,"method":"entity.spawn","params":{"components":{"Transform":{},"Body":{},"Sprite":{"size":1}}}}')
	call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":2}}')
	g := at(at(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"entity.get","params":{"entity":0}}')),
		'components'), 'Sprite'), 'g').f64()
	assert g == 0.5
}

// A valid reload replaces the script in place: the same script_id, and the list length does not change.
fn test_same_name_reload_keeps_id() {
	mut s := new_server()
	defer {
		s.close()
	}
	r0 := script_load_call(mut s, 'other', '@event on_tick(e) with Body {\n}\n')
	assert at(r0, 'ok').as_bool()
	r := script_load_call(mut s, 'rule', '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.5\n}\n')
	id := int(at(r, 'script_id').f64())
	r2 := script_load_call(mut s, 'rule', '@event on_tick(e) with Body {\n}\n')
	assert at(r2, 'ok').as_bool()
	assert int(at(r2, 'script_id').f64()) == id
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"script.list"}')), 'scripts')).len == 2
}

fn test_script_path_follows_scene_load_rule() {
	mut s := new_server()
	defer {
		s.close()
	}
	// Same path rule as scene.load: no root restriction; an unreadable path gives io_error (1010), a path that is too long gives -32602.
	missing := os.join_path(os.temp_dir(), 'vcore_no_such_dir', '..', '..', 'nope.vs').replace('\\', '/')
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"x","path":"${missing}"}}')) == 1010
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.load","params":{"path":"${missing}"}}')) == 1010
	long := 'a'.repeat(2000)
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"script.load","params":{"name":"x","path":"${long}"}}')) == -32602
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"script.load","params":{"name":"x"}}')) == -32602
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"script.list"}')), 'scripts')).len == 0
}

fn test_schema_script_and_unload_and_errors() {
	mut s := new_server()
	defer {
		s.close()
	}
	sc := result_of(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"schema.script"}'))
	assert items(at(sc, 'builtins')).len == vscript.builtins.len
	assert items(at(sc, 'error_codes')).len == vscript.error_docs.len
	assert items(at(sc, 'opcodes')).len == vscript.opcode_docs.len
	assert items(at(sc, 'events')).len == vscript.event_docs.len
	assert items(at(sc, 'statements')).len == vscript.stmt_docs.len
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"script.unload","params":{"name":"zzz"}}')) == -32602
	script_load_call(mut s, 'lg', '@event on_tick(e) with Body {\n log(7)\n}\n')
	call(mut s, '{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":2}}')
	er := result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"script.errors","params":{"since_tick":0}}'))
	l := items(at(er, 'errors'))
	assert l.len >= 1
	assert str_of(at(l[0], 'kind')) == 'info'
	assert at(l[0], 'value').f64() == 7
	assert at(er, 'dropped').f64() == 0
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"script.unload","params":{"name":"lg"}}')) == -1
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":7,"method":"script.list"}')), 'scripts')).len == 0
}

// Even if scripts fill the queue, protocol writes (agent spawn) apply the pending script commands first.
fn test_script_full_queue_does_not_lock_writes() {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 4, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	script_load_call(mut s, 'fill', '@event on_tick(e) with Sprite {\n e.Sprite.g = 0.5\n}\n')
	for i in 0 .. 4 {
		r := call(mut s, '{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Sprite":{}}}}')
		assert error_code(r) == -1
	}
	call(mut s, '{"jsonrpc":"2.0","id":10,"method":"sim.step","params":{"n":1}}')
	assert s.engine.queue.len() == 4
	r := call(mut s, '{"jsonrpc":"2.0","id":11,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	assert error_code(r) == -1
}

// --- Task 3: path root, pre-flush, change counter, B6 ---

fn root_dir() string {
	return os.join_path(os.temp_dir(), 'vcore_root_test').replace('\\', '/')
}

fn test_resolve_in_root_rules() {
	r := os.join_path(os.temp_dir(), 'vcore_rt_a')
	assert resolve_in_root(r, os.join_path(r, 'x.vscene')) != none
	assert resolve_in_root(r, r) != none
	assert resolve_in_root(r, r + 'b/x.vscene') == none, 'prefix trick'
	assert resolve_in_root(r, os.join_path(r, '..', 'x.vscene')) == none
	assert resolve_in_root(r, os.join_path(r, 'sub', '..', 'x.vscene')) != none
	// The returned path is normalized and absolute (.. resolved): the path that is opened is the path that was checked.
	got := resolve_in_root(r, os.join_path(r, 'sub', '..', 'x.vscene')) or { '' }
	assert !got.contains('..')
	$if windows {
		assert resolve_in_root(r.to_upper(), os.join_path(r.to_lower(), 'X.vscene')) != none
		drive := os.getwd()[..2]
		assert resolve_in_root(r, drive + '..\\x') == none, 'drive-relative'
		assert resolve_in_root(r, drive + 'x') == none
		assert resolve_in_root(r, drive) == none
		assert resolve_in_root(r, '\\x') == none, 'driveless root-relative path falls outside the root'
		for bad in ['CON', 'nul.txt', 'sub\\COM1', 'x/Lpt9.log', 'aux. ', 'PRN..'] {
			assert resolve_in_root(r, os.join_path(r, bad)) == none, bad
		}
		assert resolve_in_root(r, os.join_path(r, 'com10.txt')) != none
		assert resolve_in_root(r, os.join_path(r, 'console.vscene')) != none
		assert resolve_in_root(r, os.join_path(r, 'a.txt:stream')) == none, 'alternate data stream'
	}
}

fn test_set_root_rejects_bad_roots() {
	mut s := new_server()
	defer {
		s.close()
	}
	s.set_root('') or { panic(err) }
	if _ := s.set_root(os.join_path(os.temp_dir(), 'vcore_no_such_root_dir')) {
		assert false, 'a non-existent directory cannot be the root'
	}
	assert s.root == ''
	$if windows {
		drive := os.getwd()[..2]
		for bad in [drive, drive + 'x', drive + '..\\x'] {
			if _ := s.set_root(bad) {
				assert false, 'drive-relative root: ${bad}'
			}
		}
	}
	s.set_root(os.temp_dir()) or { panic(err) }
	assert s.root != ''
}

fn test_root_unset_allows_any_path() {
	mut s := new_server()
	defer {
		s.close()
	}
	dir := root_dir()
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	p := '${dir}/free.vscene'
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"scene.save","params":{"path":"${p}"}}')) == -1
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.load","params":{"path":"${p}"}}')) == -1
}

fn test_root_confines_scene_and_script_paths() {
	mut s := new_server()
	defer {
		s.close()
	}
	dir := root_dir()
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir + '/in') or { panic(err) }
	os.mkdir_all(dir + 'b') or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
		os.rmdir_all(dir + 'b') or {}
	}
	os.write_file(dir + '/in/a.vs', '@event on_tick(e) with Body {\n}\n') or { panic(err) }
	os.write_file(dir + 'b/a.vs', '@event on_tick(e) with Body {\n}\n') or { panic(err) }
	s.set_root(dir + '/in') or { panic(err) }
	inside := '${dir}/in/s.vscene'
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"scene.save","params":{"path":"${inside}"}}')) == -1
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.load","params":{"path":"${inside}"}}')) == -1
	r := call(mut s, '{"jsonrpc":"2.0","id":3,"method":"script.load","params":{"name":"a","path":"${dir}/in/a.vs"}}')
	assert at(result_of(r), 'ok').as_bool()
	escapes := ['${dir}/out.vscene', '${dir}/in/../out.vscene', '${dir}b/out.vscene']
	for esc in escapes {
		assert error_code(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"scene.save","params":{"path":"${esc}"}}')) == 1014
		assert error_code(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"scene.load","params":{"path":"${esc}"}}')) == 1014
		assert error_code(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"script.load","params":{"name":"b","path":"${esc}"}}')) == 1014
	}
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":7,"method":"script.load","params":{"name":"b","path":"${dir}b/a.vs"}}')) == 1014
	// Every path-taking method applies the root (the capture.screenshot check runs before the window hook).
	for m in ['record.stop', 'replay.run', 'capture.screenshot'] {
		assert error_code(call(mut s, '{"jsonrpc":"2.0","id":9,"method":"${m}","params":{"path":"${dir}/out.bin"}}')) == 1014, m
	}
	$if windows {
		drive := os.getwd()[..2]
		for esc in ['${drive}..\\\\out.vscene', '${drive}out.vscene'] {
			assert error_code(call(mut s, '{"jsonrpc":"2.0","id":10,"method":"scene.save","params":{"path":"${esc}"}}')) == 1014
			assert error_code(call(mut s, '{"jsonrpc":"2.0","id":11,"method":"scene.load","params":{"path":"${esc}"}}')) == 1014
			assert error_code(call(mut s, '{"jsonrpc":"2.0","id":12,"method":"script.load","params":{"name":"b","path":"${esc}"}}')) == 1014
		}
	}
	assert !os.exists('${dir}/out.vscene')
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":8,"method":"script.list"}')), 'scripts')).len == 1
}

// A queue full of script commands: commit_one (component.set) and history.undo (apply_blocks) do not deadlock.
fn test_script_filled_queue_does_not_lock_commit_one_and_undo() {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 4, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	script_load_call(mut s, 'fill', '@event on_tick(e) with Sprite {\n e.Sprite.g = 0.5\n}\n')
	for i in 0 .. 4 {
		call(mut s, '{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Sprite":{}}}}')
	}
	call(mut s, '{"jsonrpc":"2.0","id":10,"method":"sim.step","params":{"n":1}}')
	assert s.engine.queue.len() == 4
	r := call(mut s, '{"jsonrpc":"2.0","id":11,"method":"component.set","params":{"entity":0,"component":"Sprite","field":"r","value":0.25}}')
	assert error_code(r) == -1
	call(mut s, '{"jsonrpc":"2.0","id":12,"method":"sim.step","params":{"n":1}}')
	assert s.engine.queue.len() == 4
	u := result_of(call(mut s, '{"jsonrpc":"2.0","id":13,"method":"history.undo"}'))
	assert at(u, 'applied').as_bool()
}

// If the pre-flush applied script commands, the change counter increases even if the request fails later.
fn test_commit_counts_flushed_script_changes() {
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Sprite":{}}}}')
	script_load_call(mut s, 'w', '@event on_tick(e) with Sprite {\n e.Sprite.g = 0.5\n}\n')
	call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.step","params":{"n":1}}')
	before := s.change_count()
	r := call(mut s, '{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Body","field":"vx","value":1}}')
	assert error_code(r) != -1
	assert s.change_count() > before
}

// B6: a non-finite f64 log value becomes the text "inf", "-inf", "nan"; nil stays null.
fn test_script_errors_nonfinite_values() {
	mut s := new_server()
	defer {
		s.close()
	}
	script_load_call(mut s, 'nf', '@event on_tick(e) with Body {\n log(1.0 / 0.0)\n log(-1.0 / 0.0)\n log(0.0 / 0.0)\n}\n')
	call(mut s, '{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Body":{}}}}')
	call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":1}}')
	er := result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"script.errors","params":{"since_tick":0}}'))
	vals := items(at(er, 'errors')).filter(str_of(at(it, 'kind')) == 'info').map(str_of(at(it, 'value')))
	assert vals == ['inf', '-inf', 'nan']
}

const health_def = '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"},{"name":"target","type":"entity"},{"name":"kind","type":"symbol"}]}}'

fn rpc(mut s Server, method string, params string) Val {
	return call(mut s, '{"jsonrpc":"2.0","id":1,"method":"${method}","params":${params}}')
}

fn test_component_define() {
	mut s := new_server()
	defer {
		s.close()
	}
	n := int(s.reg().count())
	r := call(mut s, health_def)
	assert pick(result_of(r), 'id').f64() == f64(n)
	assert n == 6
	sc := result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"schema.components"}'))
	comps := items(pick(sc, 'components'))
	assert comps.len == n + 1
	assert !pick(comps[0], 'script').as_bool()
	h := comps[n]
	assert str_of(pick(h, 'name')) == 'Health'
	assert pick(h, 'script').as_bool()
	fs := items(pick(h, 'fields'))
	assert fs.len == 5
	assert pick(fs[0], 'min').f64() == 0
	assert pick(fs[0], 'max').f64() == 100
	assert str_of(pick(fs[0], 'unit')) == 'hp'
	assert pick(fs[1], 'min').f64() == -2147483648
	assert pick(fs[1], 'max').f64() == 2147483647
	for i in 2 .. 5 {
		assert pick(fs[i], 'min').is_null()
		assert pick(fs[i], 'max').is_null()
	}
	// Redefining with the same layout is a no-op: same id.
	r2 := call(mut s, health_def)
	assert pick(result_of(r2), 'id').f64() == f64(n)
	assert s.reg().count() == u16(n + 1)
	// If hp is i32, a different layout: 1016.
	r3 := rpc(mut s, 'component.define', '{"name":"Health","fields":[{"name":"hp","type":"i32"}]}')
	assert error_code(r3) == code_component_conflict
	// A static name is also 1016.
	r4 := rpc(mut s, 'component.define', '{"name":"Transform","fields":[{"name":"x","type":"f32"}]}')
	assert error_code(r4) == code_component_conflict
}

fn test_component_define_errors() {
	mut s := new_server()
	defer {
		s.close()
	}
	mut many := []string{}
	for i in 0 .. 17 {
		many << '{"name":"f${i}","type":"f32"}'
	}
	bad := [
		'{"name":"A","fields":[{"name":"x","type":"vec3"}]}',
		'{"fields":[{"name":"x","type":"f32"}]}',
		'{"name":"A","fields":[{"name":"x","type":"bool","min":0}]}',
		'{"name":"A","fields":[{"name":"x","type":"f32","bogus":1}]}',
		'{"name":"A","fields":[{"name":"x","type":"f32"}],"extra":1}',
		'{"name":"A","fields":[]}',
		'{"name":"A","fields":[{"name":"x"}]}',
		'{"name":"A","fields":[{"name":"x","type":"f32","min":"0"}]}',
		'{"name":"A","fields":{"name":"x","type":"f32"}}',
		'{"name":"A","fields":[{"name":"x","type":"f32"},{"name":"x","type":"f32"}]}',
		'{"name":"1A","fields":[{"name":"x","type":"f32"}]}',
		'{"name":"A","fields":[${many.join(',')}]}',
	]
	for params in bad {
		assert error_code(rpc(mut s, 'component.define', params)) == code_invalid_params, params
	}
	assert int(s.reg().count()) == 6
	// With recording active: 1008.
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.start"}')
	assert error_code(call(mut s, health_def)) == code_record_state
	s.engine.recorder.stop()
	assert error_code(call(mut s, health_def)) == -1
}

fn test_component_define_budget() {
	mut s := Server.new(sim.Config{
		capacity:               1000
		queue_capacity:         64
		record_capacity:        64
		script_component_bytes: 1024
	}) or { panic(err) }
	defer {
		s.close()
	}
	assert error_code(call(mut s, health_def)) == code_component_budget
	assert int(s.reg().count()) == 6
}

fn setup_health(mut s Server) {
	assert error_code(call(mut s, health_def)) == -1
}

fn test_field_json_all_types() {
	mut s := new_server()
	defer {
		s.close()
	}
	setup_health(mut s)
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{}}}}')
	r := rpc(mut s, 'entity.spawn', '{"components":{"Health":{"hp":50,"armor":-3,"alive":true,"target":null,"kind":7}}}')
	e := pick(result_of(r), 'entity').f64()
	assert e == 1
	g := pick(pick(result_of(rpc(mut s, 'entity.get', '{"entity":1}')), 'components'), 'Health')
	assert pick(g, 'hp').f64() == 50
	assert pick(g, 'armor').f64() == -3
	assert pick(g, 'alive').is_bool() && pick(g, 'alive').as_bool()
	assert pick(g, 'target').is_null()
	assert pick(g, 'kind').f64() == 7
	// The entity field carries the id through a round trip.
	assert error_code(rpc(mut s, 'component.set', '{"entity":1,"component":"Health","field":"target","value":0}')) == -1
	g2 := pick(pick(result_of(rpc(mut s, 'entity.get', '{"entity":1}')), 'components'), 'Health')
	assert pick(g2, 'target').f64() == 0
	assert error_code(rpc(mut s, 'component.set', '{"entity":1,"component":"Health","field":"target","value":null}')) == -1
	g3 := pick(pick(result_of(rpc(mut s, 'entity.get', '{"entity":1}')), 'components'), 'Health')
	assert pick(g3, 'target').is_null()
	// Defaults: component.add without a value; the entity field is null.
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	assert error_code(rpc(mut s, 'component.add', '{"entity":2,"component":"Health"}')) == -1
	g4 := pick(pick(result_of(rpc(mut s, 'entity.get', '{"entity":2}')), 'components'), 'Health')
	assert pick(g4, 'target').is_null()
	assert !pick(g4, 'alive').as_bool()
	assert pick(g4, 'armor').f64() == 0
}

fn test_field_json_rejects_bad_values() {
	mut s := new_server()
	defer {
		s.close()
	}
	setup_health(mut s)
	_ = rpc(mut s, 'entity.spawn', '{"components":{"Health":{"hp":50,"armor":-3,"alive":true,"target":null,"kind":7}}}')
	before := print(pick(result_of(rpc(mut s, 'entity.get', '{"entity":0}')), 'components')).clone()
	cases := [
		['armor', '1.5'],
		['armor', '2147483648'],
		['armor', '"3"'],
		['alive', '1'],
		['target', '-1'],
		['target', '281474976710656'],
		['target', '1.5'],
		['kind', '4294967296'],
		['kind', '-1'],
		['kind', 'true'],
		['hp', '101'],
	]
	for c in cases {
		r := rpc(mut s, 'component.set', '{"entity":0,"component":"Health","field":"${c[0]}","value":${c[1]}}')
		assert error_code(r) == code_invalid_params, '${c[0]}=${c[1]}'
		sp := rpc(mut s, 'entity.spawn', '{"components":{"Health":{"${c[0]}":${c[1]}}}}')
		assert error_code(sp) == code_invalid_params, 'spawn ${c[0]}=${c[1]}'
	}
	after := print(pick(result_of(rpc(mut s, 'entity.get', '{"entity":0}')), 'components'))
	assert after == before
	assert pick(result_of(rpc(mut s, 'query.entities', '{"with":["Health"]}')), 'count').f64() == 1
}

fn test_reset_keeps_script_components() {
	mut s := new_server()
	defer {
		s.close()
	}
	setup_health(mut s)
	_ = rpc(mut s, 'entity.spawn', '{"components":{"Health":{"armor":5}}}')
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":9,"method":"sim.reset"}')) == -1
	assert int(s.reg().count()) == 7
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn"}')
	assert error_code(rpc(mut s, 'component.add', '{"entity":0,"component":"Health","values":{"armor":9}}')) == -1
	g := pick(pick(result_of(rpc(mut s, 'entity.get', '{"entity":0}')), 'components'), 'Health')
	assert pick(g, 'armor').f64() == 9
	assert pick(g, 'hp').f64() == 0
	// After a reset, a redefinition still gives the same id.
	assert pick(result_of(call(mut s, health_def)), 'id').f64() == 6
}

fn test_command_docs_mention_define() {
	mut s := new_server()
	defer {
		s.close()
	}
	cmds := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"schema.commands"}')),
		'commands'))
	mut found := false
	for c in cmds {
		m := str_of(pick(c, 'method'))
		if m == 'component.define' {
			found = true
			r := str_of(pick(c, 'result'))
			assert r.contains('1008') && r.contains('1015') && r.contains('1016')
		}
		// Commands that take a field value document the value format per type, not just "number".
		if m in ['entity.spawn', 'component.add', 'component.set', 'entity.get'] {
			d := str_of(pick(c, 'params')) + str_of(pick(c, 'result'))
			assert d.contains('"<field>": value') || d.contains('"value": value'), m
			assert !d.contains('": number'), m
			assert d.contains('"inf", "-inf", "nan"') && d.contains('bool true/false') && d.contains('entity integer id or null') && d.contains('0..4294967295'), m
		}
		if m == 'sim.reset' {
			assert str_of(pick(c, 'result')).contains('1015')
		}
		if m == 'replay.run' {
			assert str_of(pick(c, 'result')).contains('recording has N components')
		}
		if m == 'scene.save' {
			assert str_of(pick(c, 'result')).contains('not byte for byte identical')
		}
	}
	assert found
}

fn test_i32_bounds_never_truncate() {
	mut s := new_server()
	defer {
		s.close()
	}
	// Limits outside the type range are a definition error.
	for b in ['1e10', '-1e10', '1e400'] {
		r := rpc(mut s, 'component.define', '{"name":"W","fields":[{"name":"a","type":"i32","min":-1e10,"max":${b}}]}')
		assert error_code(r) == code_invalid_params, b
	}
	for b in ['1e39', '-1e39', '1e400'] {
		r2 := rpc(mut s, 'component.define', '{"name":"W","fields":[{"name":"a","type":"f32","max":${b}}]}')
		assert error_code(r2) == code_invalid_params, b
	}
	assert int(s.reg().count()) == 6
	assert error_code(rpc(mut s, 'component.define', '{"name":"W","fields":[{"name":"a","type":"i32"}]}')) == -1
	_ = rpc(mut s, 'entity.spawn', '{"components":{"W":{"a":7}}}')
	before := print(pick(result_of(rpc(mut s, 'entity.get', '{"entity":0}')), 'components')).clone()
	for v in ['-5000000000', '5000000000', '2147483648', '-2147483649'] {
		assert error_code(rpc(mut s, 'component.set', '{"entity":0,"component":"W","field":"a","value":${v}}')) == code_invalid_params, v
		assert error_code(rpc(mut s, 'entity.spawn', '{"components":{"W":{"a":${v}}}}')) == code_invalid_params, v
	}
	assert print(pick(result_of(rpc(mut s, 'entity.get', '{"entity":0}')), 'components')) == before
}

// ---- M6b Task 5: script.load with @component ----

const comp_script = "@component Mana { mp f32 @[min: 0, max: 50, unit: 'mp'] }\n@event on_tick(e) with Mana {\n e.Mana.mp = e.Mana.mp + 1\n}\n"

fn test_same_component_reload_is_noop() {
	mut s := new_server()
	defer {
		s.close()
	}
	n := int(s.reg().count())
	r := script_load_call(mut s, 'a', comp_script)
	assert at(r, 'ok').as_bool(), print(r)
	assert s.reg().count() == u16(n + 1)
	id := s.reg().find('Mana') or { panic('Mana not found') }
	assert int(id) == n
	// same name, same script: the registry does not change
	assert at(script_load_call(mut s, 'a', comp_script), 'ok').as_bool()
	// another script, same block: same id, no new component
	assert at(script_load_call(mut s, 'b', comp_script), 'ok').as_bool()
	assert s.reg().count() == u16(n + 1)
	assert (s.reg().find('Mana') or { panic('') }) == id
	// a script that contains only a component is valid
	assert at(script_load_call(mut s, 'c', '@component Armor { ar i32 }'), 'ok').as_bool()
	assert s.reg().count() == u16(n + 2)
}

// M6c: a layout change of a script component is now a migration, not a conflict; a core name and a conflicting declaration in the same file are still a compile error.
fn test_script_load_component_conflict_loads_nothing() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert at(script_load_call(mut s, 'a', '@component Mana { mp f32 }'), 'ok').as_bool()
	n := s.reg().count()
	// two conflicting declarations in the same file: neither is defined, and the script is not loaded
	bad := script_load_call(mut s, 'x', '@component Fresh { v f32 }\n@component Fresh { v i32 }\n')
	assert !at(bad, 'ok').as_bool()
	errs := items(at(bad, 'errors'))
	assert errs.len == 1
	assert str_of(at(errs[0], 'code')) == 'E_COMPONENT_CONFLICT'
	assert int(at(errs[0], 'line').f64()) == 2 && int(at(errs[0], 'col').f64()) == 12
	assert s.reg().count() == n
	assert s.reg().find('Fresh') == none
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"script.list"}')), 'scripts')).len == 1
	// core name
	core := script_load_call(mut s, 'y', '@component Transform { x f32 }')
	assert str_of(at(items(at(core, 'errors'))[0], 'code')) == 'E_COMPONENT_CONFLICT'
	// a NEW name cannot redefine another script's component (C1: only reloading a script loaded under the same name is a migration)
	other := script_load_call(mut s, 'x', '@component Mana { mp i32 }')
	assert !at(other, 'ok').as_bool()
	assert str_of(at(items(at(other, 'errors'))[0], 'code')) == 'E_COMPONENT_CONFLICT'
	assert s.layout_generation() == 0
	// reloading under the same name is a migration: the new component is also defined, and the script is loaded in place
	ok := script_load_call(mut s, 'a', '@component Fresh { v f32 }\n@component Mana { mp i32 }\n')
	assert at(ok, 'ok').as_bool(), print(ok)
	assert rl_names(at(ok, 'migrated')) == ['Mana']
	assert s.reg().find('Fresh') != none
	assert s.layout_generation() == 1
}

fn test_script_load_new_component_refused_while_recording() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert has(call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}'), 'result')
	n := s.reg().count()
	r := call(mut s, '{"jsonrpc":"2.0","id":2,"method":"script.load","params":{"name":"a","source":"@component Mana { mp f32 }"}}')
	assert error_code(r) == code_record_state
	assert s.reg().count() == n
	assert items(at(result_of(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"script.list"}')), 'scripts')).len == 0
}

// ---- M6b final review: replay and component count ----

fn define_health_for_replay(mut s Server) {
	assert error_code(rpc(mut s, 'component.define', '{"name":"Health","fields":[{"name":"hp","type":"f32"}]}')) == -1
}

fn test_replay_with_script_component_same_hash() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_replay_comp_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	define_health_for_replay(mut s)
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Health":{"hp":7}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":10}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"record.stop","params":{"path":"${path}"}}')
	live := str_of(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.state_hash"}')), 'hash'))
	replay := result_of(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"replay.run","params":{"path":"${path}"}}'))
	assert str_of(pick(replay, 'hash')) == live
}

fn test_replay_after_define_gives_component_count_hint() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_replay_cnt_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	n := int(s.reg().count())
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${path}"}}')
	define_health_for_replay(mut s)
	r := call(mut s, '{"jsonrpc":"2.0","id":4,"method":"replay.run","params":{"path":"${path}"}}')
	assert error_code(r) == 1010
	hint := str_of(pick(pick(pick(r, 'error'), 'data'), 'hint'))
	assert hint.contains('recording has ${n} components, this server has ${n + 1}'), hint
	assert hint.contains('same component definitions in the same order'), hint
}

// ---- M6c Task 3: script.reload and atomic reload ----

const rl_v1 = "@component Health { hp f32 @[min: 0, max: 100] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"
const rl_v1_rule2 = "@component Health { hp f32 @[min: 0, max: 100] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 2\n}\n"
const rl_v2 = "@component Health { hp f32 @[min: 0, max: 100]\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"

fn rl_path(tag string) string {
	return os.join_path(os.temp_dir(), 'vcore_reload_${tag}_${os.getpid()}.vs').replace('\\', '/')
}

fn rl_load(mut s Server, name string, path string) Val {
	return result_of(rpc(mut s, 'script.load', '{"name":"${name}","path":"${path}"}'))
}

fn rl_hash(mut s Server) string {
	return str_of(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":9,"method":"sim.state_hash"}')), 'hash'))
}

fn rl_comp(mut s Server, e int, comp string, field string) f64 {
	g := result_of(rpc(mut s, 'entity.get', '{"entity":${e}}'))
	return pick(pick(pick(g, 'components'), comp), field).f64()
}

fn rl_spawn3(mut s Server) {
	for i in 0 .. 3 {
		_ = rpc(mut s, 'entity.spawn', '{"components":{"Transform":{"x":${i}},"Health":{"hp":${i + 1}}}}')
	}
}

fn rl_step(mut s Server, n int) {
	_ = rpc(mut s, 'sim.step', '{"n":${n}}')
}

fn rl_names(v Val) []string {
	return items(v).map(str_of(it))
}

fn test_reload_code_only_keeps_hash() {
	mut s := new_server()
	path := rl_path('code')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	rl_spawn3(mut s)
	rl_step(mut s, 5)
	h1 := rl_hash(mut s)
	os.write_file(path, rl_v1_rule2) or { panic(err) }
	r := result_of(rpc(mut s, 'script.reload', '{"name":"hp"}'))
	assert at(r, 'ok').as_bool(), print(r)
	assert rl_names(at(r, 'migrated')).len == 0
	assert items(at(r, 'errors')).len == 0
	assert rl_hash(mut s) == h1
	hp0 := rl_comp(mut s, 0, 'Health', 'hp')
	rl_step(mut s, 2)
	// in the first step, the pending old rule command is applied (+1); the new rule (+2) is seen in the second step.
	assert rl_comp(mut s, 0, 'Health', 'hp') == hp0 + 1 + 2
}

fn test_reload_migrates_layout() {
	mut s := new_server()
	path := rl_path('mig')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	rl_spawn3(mut s)
	rl_step(mut s, 3)
	_ = rpc(mut s, 'component.set', '{"entity":1,"component":"Transform","field":"x","value":7}')
	u0, _ := s.history_lens()
	assert u0 > 0
	hp_before := [rl_comp(mut s, 0, 'Health', 'hp'), rl_comp(mut s, 1, 'Health', 'hp'),
		rl_comp(mut s, 2, 'Health', 'hp')]
	tick := s.tick()
	gen0 := s.layout_generation()
	wg0 := s.world_generation()
	os.write_file(path, rl_v2) or { panic(err) }
	r := result_of(rpc(mut s, 'script.reload', '{"name":"hp"}'))
	assert at(r, 'ok').as_bool(), print(r)
	assert rl_names(at(r, 'migrated')) == ['Health']
	for i in 0 .. 3 {
		assert rl_comp(mut s, i, 'Health', 'hp') == hp_before[i]
		assert rl_comp(mut s, i, 'Health', 'armor') == 0
	}
	assert s.tick() == tick
	u1, r1 := s.history_lens()
	assert u1 == 0 && r1 == 0
	assert s.layout_generation() == gen0 + 1
	assert s.world_generation() == wg0
	// The script loaded with the new layout runs.
	rl_step(mut s, 3)
	assert rl_comp(mut s, 0, 'Health', 'hp') > hp_before[0]
}

fn test_reload_refused_when_other_script_breaks() {
	mut s := new_server()
	pa := rl_path('a')
	pb := rl_path('b')
	defer {
		s.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	os.write_file(pa, "@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n") or {
		panic(err)
	}
	os.write_file(pb, '@event on_tick(e) with Health {\n e.Health.armor = 5\n}\n') or { panic(err) }
	assert at(rl_load(mut s, 'a', pa), 'ok').as_bool()
	assert at(rl_load(mut s, 'b', pb), 'ok').as_bool()
	rl_spawn3(mut s)
	rl_step(mut s, 2)
	h1 := rl_hash(mut s)
	hashes1 := script_hashes(mut s)
	n := s.reg().count()
	os.write_file(pa, "@component Fresh { v f32 }\n@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n") or {
		panic(err)
	}
	r := result_of(rpc(mut s, 'script.reload', '{"name":"a"}'))
	assert !at(r, 'ok').as_bool()
	errs := items(at(r, 'errors'))
	assert errs.len >= 1
	assert str_of(at(errs[0], 'file')) == pb
	assert rl_hash(mut s) == h1
	assert script_hashes(mut s) == hashes1
	// The new component was not defined either: nothing changed.
	assert s.reg().count() == n
	assert s.reg().find('Fresh') == none
	assert s.layout_generation() == 0
	// The reason appears in the list of the reloaded script (with another script's file name).
	la := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))[0]
	lce := items(at(la, 'compile_errors'))
	assert lce.len >= 1 && str_of(at(lce[0], 'file')) == pb
	h := s.reg().component(s.reg().find('Health') or { panic('') }) or { panic('') }
	assert h.fields.len == 2
}

fn script_hashes(mut s Server) []string {
	return items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts')).map(str_of(at(it, 'source_hash')))
}

// Another script that only declares a component (and never references its fields) is also recompiled: its declaration
// still has the old layout, so the reload is rejected.
fn test_reload_refused_when_declare_only_script_has_old_layout() {
	mut s := new_server()
	pa := rl_path('da')
	pb := rl_path('db')
	defer {
		s.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	os.write_file(pa, rl_v1) or { panic(err) }
	os.write_file(pb, '@component Health { hp f32 @[min: 0, max: 100] }') or { panic(err) }
	assert at(rl_load(mut s, 'a', pa), 'ok').as_bool()
	assert at(rl_load(mut s, 'b', pb), 'ok').as_bool()
	os.write_file(pa, rl_v2) or { panic(err) }
	r := result_of(rpc(mut s, 'script.reload', '{"name":"a"}'))
	assert !at(r, 'ok').as_bool()
	errs := items(at(r, 'errors'))
	assert errs.len == 1 && str_of(at(errs[0], 'file')) == pb
	assert str_of(at(errs[0], 'code')) == 'E_COMPONENT_CONFLICT'
	assert s.layout_generation() == 0
}

// If the migration does not fit the budget, 1015 is returned and the world does not change: pending script commands are not applied either (same hash).
fn test_reload_budget_refusal_keeps_hash() {
	mut s := Server.new(sim.Config{
		capacity:               64
		queue_capacity:         64
		record_capacity:        1024
		script_component_bytes: 2048
	}) or { panic(err) }
	path := rl_path('bud')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	rl_spawn3(mut s)
	rl_step(mut s, 3)
	h1 := rl_hash(mut s)
	big := '@component Health { hp f32 @[min: 0, max: 100]\n a i32\n b i32\n c i32\n d i32\n e i32\n f i32\n g i32\n h i32\n i i32\n j i32 }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n'
	os.write_file(path, big) or { panic(err) }
	r := rpc(mut s, 'script.reload', '{"name":"hp"}')
	assert error_code(r) == code_component_budget
	assert rl_hash(mut s) == h1
	assert s.layout_generation() == 0
}

fn test_reload_from_source_refused() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert at(script_load_call(mut s, 'src', rl_v1), 'ok').as_bool()
	r := rpc(mut s, 'script.reload', '{"name":"src"}')
	assert error_code(r) == code_invalid_params
	assert str_of(pick(pick(pick(r, 'error'), 'data'), 'hint')) == 'loaded from source; resend with script.load'
	assert error_code(rpc(mut s, 'script.reload', '{"name":"nope"}')) == code_invalid_params
}

fn test_reload_layout_while_recording_1008() {
	mut s := new_server()
	path := rl_path('rec')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	os.write_file(path, rl_v2) or { panic(err) }
	assert error_code(rpc(mut s, 'script.reload', '{"name":"hp"}')) == code_record_state
	h := s.reg().component(s.reg().find('Health') or { panic('') }) or { panic('') }
	assert h.fields.len == 1
	assert s.layout_generation() == 0
}

fn test_reload_code_while_recording_ok() {
	mut s := new_server()
	path := rl_path('rec2')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	os.write_file(path, rl_v1_rule2) or { panic(err) }
	r := rpc(mut s, 'script.reload', '{"name":"hp"}')
	assert error_code(r) == -1
	assert at(result_of(r), 'ok').as_bool()
	// Determinism: after a code-only reload during a recording, replaying that recording gives the same hash.
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Body":{"vx":3}}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":5}}')
	rec := rl_path('rec2_out') + '.vrec'
	defer {
		os.rm(rec) or {}
	}
	stop := result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"record.stop","params":{"path":"${rec}"}}'))
	live := str_of(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":6,"method":"sim.state_hash"}')), 'hash'))
	assert str_of(pick(stop, 'hash')) == live
	replay := result_of(call(mut s, '{"jsonrpc":"2.0","id":7,"method":"replay.run","params":{"path":"${rec}"}}'))
	assert str_of(pick(replay, 'hash')) == live
}

fn test_reload_while_group_open_1017() {
	mut s := new_server()
	path := rl_path('grp')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	os.write_file(path, rl_v2) or { panic(err) }
	s.history_begin_group()
	r := rpc(mut s, 'script.reload', '{"name":"hp"}')
	assert error_code(r) == 1017
	assert str_of(pick(pick(pick(r, 'error'), 'data'), 'hint')) == 'editor edit in progress'
	assert s.layout_generation() == 0
	// A code-only reload is allowed while a group is open.
	os.write_file(path, rl_v1_rule2) or { panic(err) }
	assert at(result_of(rpc(mut s, 'script.reload', '{"name":"hp"}')), 'ok').as_bool()
	s.history_end_group()
	os.write_file(path, rl_v2) or { panic(err) }
	assert at(result_of(rpc(mut s, 'script.reload', '{"name":"hp"}')), 'ok').as_bool()
	assert s.layout_generation() == 1
}

fn test_load_existing_name_migrates() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert at(script_load_call(mut s, 'hp', rl_v1), 'ok').as_bool()
	rl_spawn3(mut s)
	r := script_load_call(mut s, 'hp', rl_v2)
	assert at(r, 'ok').as_bool(), print(r)
	assert rl_names(at(r, 'migrated')) == ['Health']
	assert rl_comp(mut s, 2, 'Health', 'hp') == 3
	assert rl_comp(mut s, 2, 'Health', 'armor') == 0
	assert items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts')).len == 1
	assert s.layout_generation() == 1
}

fn test_compile_errors_listed() {
	mut s := new_server()
	path := rl_path('errs')
	defer {
		s.close()
		os.rm(path) or {}
	}
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	e0 := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))[0]
	assert str_of(at(e0, 'path')) == path
	assert items(at(e0, 'compile_errors')).len == 0
	os.write_file(path, '@event on_tick(e) with Nope {\n}\n') or { panic(err) }
	r := result_of(rpc(mut s, 'script.reload', '{"name":"hp"}'))
	assert !at(r, 'ok').as_bool()
	e1 := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))[0]
	ce := items(at(e1, 'compile_errors'))
	assert ce.len == 1
	assert str_of(at(ce[0], 'file')) == path
	infos := s.script_infos()
	assert infos.len == 1 && infos[0].name == 'hp' && infos[0].path == path && !infos[0].ok && infos[0].nerrors == 1
	assert infos[0].handlers == 1
	assert s.script_compile_errors('hp').len == 1
	assert s.script_compile_errors('zz').len == 0
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(result_of(rpc(mut s, 'script.reload', '{"name":"hp"}')), 'ok').as_bool()
	e2 := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))[0]
	assert items(at(e2, 'compile_errors')).len == 0
	assert s.script_infos()[0].ok
	// The path of a script loaded from source is null.
	assert at(script_load_call(mut s, 'src', rl_v1_rule2), 'ok').as_bool()
	e3 := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))[1]
	assert at(e3, 'path').is_null()
}

fn test_command_names_matches_docs() {
	mut s := new_server()
	defer {
		s.close()
	}
	cmds := items(pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"schema.commands"}')),
		'commands'))
	names := command_names()
	assert names == cmds.map(str_of(pick(it, 'method')))
	assert 'script.reload' in names
	for n in names {
		r := call(mut s, '{"jsonrpc":"2.0","id":3,"method":"${n}","params":{}}')
		assert error_code(r) != code_method_not_found, n
	}
}

// --- File watcher (poll_scripts) ---

// Waits before writing so that the write time changes for sure (file system resolution).
fn watch_write(path string, src string) {
	time.sleep(30 * time.millisecond)
	os.write_file(path, src) or { panic(err) }
}

fn watch_setup(tag string) (Server, string) {
	mut s := new_server()
	path := rl_path('w_${tag}')
	os.write_file(path, rl_v1) or { panic(err) }
	assert at(rl_load(mut s, 'hp', path), 'ok').as_bool()
	return s, path
}

fn watch_hash(s &Server) string {
	m := s.script_meta['hp'] or { panic('meta not found') }
	return m.hash
}

fn test_poll_reloads_after_debounce() {
	mut s, path := watch_setup('deb')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v1_rule2)
	// The change was seen, but the same stamp is not loaded until one more poll sees it.
	assert s.poll_scripts(250_000_000) == 0
	assert watch_hash(&s) == h0
	assert s.poll_scripts(500_000_000) == 1
	assert watch_hash(&s) != h0
	assert s.script_infos()[0].ok
	assert s.poll_scripts(750_000_000) == 0
}

fn test_poll_rate_limited() {
	mut s, path := watch_setup('rate')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v1_rule2)
	assert s.poll_scripts(250_000_000) == 0
	// Before 250 ms pass, a poll does nothing (it does not load either).
	assert s.poll_scripts(400_000_000) == 0
	assert watch_hash(&s) == h0
	assert s.poll_scripts(500_000_000) == 1
}

fn test_poll_same_content_no_reload() {
	mut s, path := watch_setup('same')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v1)
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 0
	assert watch_hash(&s) == h0
	m := s.script_meta['hp'] or { panic('meta not found') }
	assert m.stamp == (winfile.file_stamp(path) or { panic('stamp not found') })
}

fn test_poll_compile_error_no_retry() {
	mut s, path := watch_setup('err')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, '@event on_tick(e) with Nope {\n}\n')
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 1
	assert s.script_compile_errors('hp').len == 1
	assert watch_hash(&s) == h0
	// Not retried until the stamp changes.
	assert s.poll_scripts(750_000_000) == 0
	assert s.poll_scripts(1_000_000_000) == 0
	assert s.script_compile_errors('hp').len == 1
	// Retried when fixed, and the error is cleared.
	watch_write(path, rl_v1_rule2)
	assert s.poll_scripts(1_250_000_000) == 0
	assert s.poll_scripts(1_500_000_000) == 1
	assert s.script_compile_errors('hp').len == 0
	assert watch_hash(&s) != h0
}

fn test_poll_revert_clears_stale_errors() {
	mut s, path := watch_setup('rev')
	defer {
		s.close()
		os.rm(path) or {}
	}
	watch_write(path, '@event on_tick(e) with Nope {\n}\n')
	_ = s.poll_scripts(250_000_000)
	assert s.poll_scripts(500_000_000) == 1
	assert s.script_compile_errors('hp').len == 1
	// Back to the source that is already loaded: no reload is needed, and the old errors are cleared too.
	watch_write(path, rl_v1)
	assert s.poll_scripts(750_000_000) == 0
	assert s.poll_scripts(1_000_000_000) == 0
	assert s.script_compile_errors('hp').len == 0
}

fn test_poll_busy_retries() {
	mut s, path := watch_setup('busy')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v2)
	s.history_begin_group()
	assert s.poll_scripts(250_000_000) == 0
	// 1017 while a group is open: the hash does not change; it is retried on later polls.
	assert s.poll_scripts(500_000_000) == 1
	assert watch_hash(&s) == h0
	assert s.script_info_at(0).refusal == refusal_busy
	assert s.poll_scripts(750_000_000) == 1
	s.history_end_group()
	assert s.poll_scripts(1_000_000_000) == 1
	assert s.script_info_at(0).refusal == refusal_none
	assert watch_hash(&s) != h0
	assert s.layout_generation() == 1
	assert s.poll_scripts(1_250_000_000) == 0
}

// Locks the file against reads (no sharing): the stamp can be read, the content cannot. The return value is a handle to fclose.
#include <stdio.h>
#include <share.h>

fn C._wfsopen(&u16, &u16, int) voidptr
fn C.fclose(voidptr) int

fn srv_lock_file(path string) voidptr {
	f := C._wfsopen(path.to_wide(), 'r'.to_wide(), 0x10)
	assert f != unsafe { nil }
	return f
}

// An existing but unreadable file (locked against reads): it is not retried forever, its state is visible, and it is
// retried when the stamp changes.
fn test_poll_unreadable_file_stops_retrying() {
	mut s, path := watch_setup('unread')
	// No retry without a stamp change: first the new content is written, then the file is locked.
	watch_write(path, rl_v1_rule2)
	lk := srv_lock_file(path)
	mut locked := true
	defer {
		if locked {
			C.fclose(lk)
		}
		s.close()
		os.rm(path) or {}
	}
	mut now := i64(0)
	for _ in 0 .. 20 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	m := s.script_meta['hp'] or { panic('meta not found') }
	assert !m.retry, 'an unreadable file must not be retried forever'
	assert s.script_info_at(0).refusal == refusal_unreadable
	assert !s.script_info_at(0).missing
	// When the file comes back (the stamp changes), it is retried and the state is cleared.
	C.fclose(lk)
	locked = false
	watch_write(path, rl_v1_rule2 + '\n')
	now += 250_000_000
	assert s.poll_scripts(now) == 0
	now += 250_000_000
	assert s.poll_scripts(now) == 1
	assert s.script_info_at(0).refusal == refusal_none
}

fn test_poll_missing_file() {
	mut s, path := watch_setup('miss')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	os.rm(path) or { panic(err) }
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 0
	infos := s.script_infos()
	assert infos.len == 1 && infos[0].missing && infos[0].ok
	list := items(at(result_of(rpc(mut s, 'script.list', '{}')), 'scripts'))
	assert at(list[0], 'missing').as_bool()
	assert watch_hash(&s) == h0
	// When the file comes back, watching continues.
	watch_write(path, rl_v1_rule2)
	assert s.poll_scripts(750_000_000) == 0
	assert s.poll_scripts(1_000_000_000) == 1
	assert !s.script_infos()[0].missing
	assert watch_hash(&s) != h0
}

const watch_v1_rule3 = "@component Health { hp f32 @[min: 0, max: 100] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 3\n}\n"
const watch_v2b = "@component Health { hp f32 @[min: 0, max: 100]\n armor f32\n extra i32 }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"

fn test_poll_retry_keeps_debounce() {
	mut s, path := watch_setup('rdeb')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v2)
	s.history_begin_group()
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 1
	// While retry is on, the file is rewritten: it is not retried until the stamp has been seen stable for one poll.
	watch_write(path, watch_v2b)
	assert s.poll_scripts(750_000_000) == 0
	s.history_end_group()
	assert s.poll_scripts(1_000_000_000) == 1
	assert watch_hash(&s) != h0
	assert s.layout_generation() == 1
	assert s.script_compile_errors('hp').len == 0
}

fn test_poll_changing_file_waits_until_settled() {
	mut s, path := watch_setup('chg')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	watch_write(path, rl_v1_rule2)
	assert s.poll_scripts(250_000_000) == 0
	watch_write(path, watch_v1_rule3)
	assert s.poll_scripts(500_000_000) == 0
	assert watch_hash(&s) == h0
	assert s.poll_scripts(750_000_000) == 1
	assert watch_hash(&s) != h0
}

fn test_poll_recording_1008_retried_after_stop() {
	mut s, path := watch_setup('rec')
	defer {
		s.close()
		os.rm(path) or {}
	}
	h0 := watch_hash(&s)
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	watch_write(path, rl_v2)
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 1
	assert watch_hash(&s) == h0
	assert s.script_info_at(0).refusal == refusal_recording
	assert s.poll_scripts(750_000_000) == 1
	rec := rl_path('w_rec_out')
	defer {
		os.rm(rec) or {}
	}
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"record.stop","params":{"path":"${rec}"}}')) == -1
	assert s.poll_scripts(1_000_000_000) == 1
	assert watch_hash(&s) != h0
	assert s.layout_generation() == 1
	assert s.script_info_at(0).refusal == refusal_none
}

// A is rejected because of B; when B is fixed and loaded, A is retried once.
fn test_poll_blocked_script_retried_after_other_fixed() {
	mut s := new_server()
	pa := rl_path('wa')
	pb := rl_path('wb')
	defer {
		s.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	os.write_file(pa, "@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n") or {
		panic(err)
	}
	os.write_file(pb, '@event on_tick(e) with Health {\n e.Health.armor = 5\n}\n') or { panic(err) }
	assert at(rl_load(mut s, 'a', pa), 'ok').as_bool()
	assert at(rl_load(mut s, 'b', pb), 'ok').as_bool()
	ha := (s.script_meta['a'] or { panic('') }).hash
	watch_write(pa, "@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n")
	assert s.poll_scripts(250_000_000) == 0
	assert s.poll_scripts(500_000_000) == 1
	assert s.script_compile_errors('a').len >= 1
	assert (s.script_meta['a'] or { panic('') }).hash == ha
	// A's stamp did not change: not retried until B is fixed.
	assert s.poll_scripts(750_000_000) == 0
	watch_write(pb, '@event on_tick(e) with Health {\n e.Health.hp = 5\n}\n')
	assert s.poll_scripts(1_000_000_000) == 0
	assert s.poll_scripts(1_250_000_000) == 1
	// A is retried on the next poll (a single attempt).
	assert s.poll_scripts(1_500_000_000) == 1
	assert (s.script_meta['a'] or { panic('') }).hash != ha
	assert s.script_compile_errors('a').len == 0
	assert s.layout_generation() == 1
	assert s.poll_scripts(1_750_000_000) == 0
}

// ---- Arena Task 1: Input and key() ----

const key_script = "@event on_tick(e) with Body, Input {\n if key('left') {\n  e.Body.vx = 1\n } else {\n  e.Body.vx = -1\n }\n}\n"

fn test_script_with_key_defines_input_and_ensure_is_idempotent() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert s.registry().find('Input') == none
	// When a script uses key() while Input is undefined, Input is defined before the script is compiled.
	r := script_load_call(mut s, 'k', "@event on_tick(e) with Body {\n if key('up') {\n  e.Body.vy = 1\n }\n}\n")
	assert at(r, 'ok').as_bool(), print(r)
	id := s.registry().find('Input') or { panic('Input is not defined') }
	assert id == 6
	assert (s.ensure_input() or { panic(err) }) == id
	assert (s.ensure_input() or { panic(err) }) == id
	// If the layout differs, the script is rejected.
	bad := script_load_call(mut s, 'bad', '@component Input {\n left f32\n}\n')
	assert !at(bad, 'ok').as_bool()
	assert str_of(at(items(at(bad, 'errors'))[0], 'code')) == 'E_COMPONENT_CONFLICT'
	// When the script is removed, Input stays in place.
	_ = rpc(mut s, 'script.unload', '{"name":"k"}')
	assert (s.registry().find('Input') or { 0xFFFF }) == id
}

fn test_key_input_is_deterministic_in_replay() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_replay_input_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	assert at(script_load_call(mut s, 'k', key_script), 'ok').as_bool()
	_ = rpc(mut s, 'entity.spawn', '{"components":{"Transform":{"x":0},"Body":{},"Input":{}}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	mut seen_pos := false
	mut seen_neg := false
	for i in 0 .. 12 {
		v := if i % 3 == 1 { 'true' } else { 'false' }
		_ = rpc(mut s, 'component.set', '{"entity":0,"component":"Input","field":"left","value":${v}}')
		_ = rpc(mut s, 'sim.step', '{"n":10}')
		vx := rl_comp(mut s, 0, 'Body', 'vx')
		seen_pos = seen_pos || vx == 1
		seen_neg = seen_neg || vx == -1
	}
	// In live play key() affected both directions; otherwise the equality would be meaningless.
	assert seen_pos && seen_neg
	_ = rpc(mut s, 'record.stop', '{"path":"${path}"}')
	live := rl_hash(mut s)
	replay := result_of(rpc(mut s, 'replay.run', '{"path":"${path}"}'))
	assert str_of(pick(replay, 'hash')) == live
}

fn test_key_script_refused_when_input_layout_differs() {
	mut s := new_server()
	defer {
		s.close()
	}
	assert at(script_load_call(mut s, 'wrong', '@component Input {\n x f32\n}\n'), 'ok').as_bool()
	r := script_load_call(mut s, 'k', key_script)
	assert !at(r, 'ok').as_bool()
	assert str_of(at(items(at(r, 'errors'))[0], 'code')) == 'E_COMPONENT_CONFLICT'
	assert (s.registry().find('Input') or { 0xFFFF }) == 6
	assert (s.ensure_input() or { 0xFFFF }) == 0xFFFF
}

// The "components" part of the entity.get response; compares the component values of two entities as text.
fn comps_text(mut s Server, id i64) string {
	out := s.handle('{"jsonrpc":"2.0","id":9,"method":"entity.get","params":{"entity":${id}}}') or { panic('no response') }
	i := out.index('"components":') or { panic('components not found: ${out}') }
	return out[i..]
}

fn test_entity_clone_copies_and_undoes() {
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5,"y":-2},"Body":{"vx":2}}}}')
	c := result_of(call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.clone","params":{"entity":0}}'))
	assert pick(c, 'entity').f64() == 1
	assert s.world().alive_count() == 2
	want := comps_text(mut s, 0)
	assert comps_text(mut s, 1) == want
	assert pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"history.undo"}')), 'applied').as_bool()
	assert s.world().alive_count() == 1
	assert pick(result_of(call(mut s, '{"jsonrpc":"2.0","id":4,"method":"history.redo"}')), 'applied').as_bool()
	assert s.world().alive_count() == 2
	// Redo can build the copy with the new generation: the live id is read from the query.
	q := result_of(call(mut s, '{"jsonrpc":"2.0","id":5,"method":"query.entities","params":{"with":["Transform"]}}'))
	live := items(pick(q, 'entities'))
	assert live.len == 2
	copy_id := i64(live[1].f64())
	assert comps_text(mut s, copy_id) == want
}

fn test_entity_clone_dead_is_invalid_params() {
	mut s := new_server()
	defer {
		s.close()
	}
	r := call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.clone","params":{"entity":0}}')
	assert error_code(r) == -32602
	assert s.world().alive_count() == 0
}

// Script writes wait in the queue between ticks: they are applied before the template is read. The step also makes prev_x
// differ from x, so a copy that seeds prev again would be caught.
fn test_entity_clone_applies_pending_script_commands_first() {
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2},"Sprite":{"r":0}}}}')
	rpc(mut s, 'script.load', '{"name":"glow","source":"@event on_tick(e) with Sprite {\\n e.Sprite.r = e.Sprite.r + 1\\n}\\n"}')
	rpc(mut s, 'sim.step', '{"n":1}')
	c := result_of(rpc(mut s, 'entity.clone', '{"entity":0}'))
	assert pick(c, 'entity').f64() == 1
	assert comps_text(mut s, 1) == comps_text(mut s, 0)
	assert comps_text(mut s, 1).contains('"r":1')
}

fn test_entity_clone_of_template_with_pending_despawn_is_invalid_params() {
	mut s := new_server()
	defer {
		s.close()
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{}}}}')
	rpc(mut s, 'script.load', '{"name":"die","source":"@event on_tick(e) with Transform {\\n despawn(e)\\n}\\n"}')
	rpc(mut s, 'sim.step', '{"n":1}')
	assert error_code(rpc(mut s, 'entity.clone', '{"entity":0}')) == -32602
	assert s.world().alive_count() == 0
}

fn test_entity_clone_in_full_world_changes_nothing() {
	mut s := new_server()
	defer {
		s.close()
	}
	for _ in 0 .. 64 {
		call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{}}}}')
	}
	undo, _ := s.history_lens()
	assert error_code(rpc(mut s, 'entity.clone', '{"entity":0}')) == code_capacity_full
	assert s.world().alive_count() == 64
	after, _ := s.history_lens()
	assert after == undo
}

fn test_entity_clone_recorded_and_replay_matches() {
	mut s := new_server()
	path := os.join_path(os.temp_dir(), 'vcore_clone_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		s.close()
		os.rm(path) or {}
	}
	call(mut s, '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}')
	rpc(mut s, 'record.start', '{}')
	rpc(mut s, 'entity.clone', '{"entity":0}')
	rpc(mut s, 'sim.step', '{"n":3}')
	hash := pick(result_of(rpc(mut s, 'sim.state_hash', '{}')), 'hash').str().clone()
	result_of(rpc(mut s, 'record.stop', '{"path":"${path}"}'))
	replay := result_of(rpc(mut s, 'replay.run', '{"path":"${path}"}'))
	assert pick(replay, 'hash').str() == hash
}

// Without allow_truncated an overflowed recording is refused as before: io_error 1010, and the recording is stopped.
fn test_record_stop_default_still_refuses_overflow() {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 2 }) or { panic(err) }
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_default_refuse_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	for id in 2 .. 5 {
		_ = call(mut s, '{"jsonrpc":"2.0","id":${id},"method":"entity.spawn"}')
	}
	failed := call(mut s, '{"jsonrpc":"2.0","id":6,"method":"record.stop","params":{"path":"${path}"}}')
	assert error_code(failed) == 1010
	assert str_of(at(at(at(failed, 'error'), 'data'), 'hint')).contains('overflowed')
	assert !os.exists(path)
	assert error_code(call(mut s, '{"jsonrpc":"2.0","id":7,"method":"record.stop","params":{"path":"${path}"}}')) == 1008
}

// With allow_truncated true the file holds the entries before the overflow tick; the result has no hash.
fn test_record_stop_allow_truncated_reports() {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 2 }) or { panic(err) }
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_truncated_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":1}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":4,"method":"entity.spawn"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":1}}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":6,"method":"entity.spawn"}')
	// A failed write keeps the overflowed recording active, so the retry below still gets the truncated result.
	bad := os.join_path(os.temp_dir(), 'vcore_no_such_dir', 'x.vrec').replace('\\', '/')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":7,"method":"record.stop","params":{"path":"${bad}","allow_truncated":true}}')) == 1010
	stop := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":8,"method":"record.stop","params":{"path":"${path}","allow_truncated":true}}'))
	assert pick(stop, 'truncated').is_bool() && pick(stop, 'truncated').as_bool()
	assert pick(stop, 'commands').f64() == 2
	assert pick(stop, 'end_tick').f64() == 2
	assert !has(stop, 'hash')
	replay := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":9,"method":"replay.run","params":{"path":"${path}"}}'))
	assert pick(replay, 'end_tick').f64() == 2
	// The successful stop ended the recording.
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":10,"method":"record.stop","params":{"path":"${path}","allow_truncated":true}}')) == 1008
}

// allow_truncated true with nothing overflowed: the normal result, plus truncated false.
fn test_record_stop_allow_truncated_without_overflow() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_no_overflow_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	_ = call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn"}')
	stop := result_of(call(mut s,
		'{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${path}","allow_truncated":true}}'))
	assert pick(stop, 'truncated').is_bool() && !pick(stop, 'truncated').as_bool()
	assert pick(stop, 'commands').f64() == 1
	assert has(stop, 'hash')
}

// allow_truncated must be a bool; anything else is refused before the recording is stopped.
fn test_record_stop_allow_truncated_must_be_bool() {
	mut s := new_server()
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_protocol_bool_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	assert error_code(call(mut s,
		'{"jsonrpc":"2.0","id":2,"method":"record.stop","params":{"path":"${path}","allow_truncated":"yes"}}')) == -32602
	assert !os.exists(path)
	assert has(call(mut s, '{"jsonrpc":"2.0","id":3,"method":"record.stop","params":{"path":"${path}"}}'), 'result')
}
