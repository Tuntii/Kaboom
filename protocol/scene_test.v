module protocol

import os
import math
import sim
import ecs

// This file carries its own helpers (the helpers in server_test.v are not visible here).
fn pick(v Val, key string) Val {
	return v.get(key) or { null_val() }
}

fn error_code(v Val) int {
	e := v.get('error') or { return -1 }
	return int(pick(e, 'code').f64())
}

// Bit equality: reading back the f32 text must give the same bit pattern as the input.
fn round_trips(v f32, text string) bool {
	return math.f32_bits(C.strtof(&char(text.str), unsafe { nil })) == math.f32_bits(v)
}

fn test_f32_text_cases() {
	assert f32_text(f32(0.1)) == '0.1'
	assert f32_text(f32(1)) == '1'
	assert f32_text(f32(-3)) == '-3'
	assert f32_text(f32(100)) == '100'
	neg_zero := math.f32_from_bits(u32(0x80000000))
	assert f32_text(neg_zero) == '-0'
	// Rule R5: an integer with |v| < 1e7 is written plainly; others use the shortest %g text.
	assert f32_text(f32(9999999)) == '9999999'
	assert f32_text(f32(1e7)) == '1e+07'
	max := f32(3.4028235e38)
	assert f32_text(max) == '3.4028235e+38'
	assert round_trips(max, f32_text(max))
	denorm := math.f32_from_bits(u32(1))
	assert round_trips(denorm, f32_text(denorm))
	third := f32(1.0) / f32(3.0)
	third_text := f32_text(third)
	assert third_text == '0.33333334'
	assert round_trips(third, third_text)
	assert third_text.replace('-', '').replace('.', '').trim_left('0').len <= 9
	assert f32_text(f32(math.nan())) == 'nan'
	assert f32_text(f32(math.inf(1))) == 'inf'
	assert f32_text(f32(math.inf(-1))) == '-inf'
}

fn new_scene_server() Server {
	return Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn test_scene_text_golden() {
	mut s := new_scene_server()
	defer {
		s.close()
	}
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":1,"r":1,"g":0,"b":0}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":0.5,"y":-3}}}}') or { panic('no response') }
	want := '{"format":"vscene","version":1,"capacity":64,"entities":[
{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":1,"r":1,"g":0,"b":0,"h":0,"shape":0}}},
{"components":{"Transform":{"x":0.5,"y":-3}}}
]}
'
	assert scene_text(s.world(), s.registry()) == want
}

fn test_scene_text_empty_world() {
	mut s := new_scene_server()
	defer {
		s.close()
	}
	assert scene_text(s.world(), s.registry()) == '{"format":"vscene","version":1,"capacity":64,"entities":[\n]}\n'
}

fn test_scene_text_skips_readonly_and_holes() {
	mut s := new_scene_server()
	defer {
		s.close()
	}
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":6}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":3,"method":"entity.despawn","params":{"entity":0}}') or { panic('no response') }
	text := scene_text(s.world(), s.registry())
	assert !text.contains('prev_')
	assert !text.contains('"x":1,')
	assert text.contains('{"components":{"Transform":{"x":5,"y":6}}}')
	assert text.count('"components"') == 1
}

fn test_save_atomic_preserves_old_file_on_failure() {
	dir := os.join_path(os.temp_dir(), 'vcore_scene_atomic_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'scene.vscene')
	os.write_file(path, 'OLD') or { panic(err) }
	// The Tmp path is a folder: tmp cannot be opened, the move is never attempted, and the old file stays in place.
	tmp_dir := path + '.tmp'
	os.mkdir(tmp_dir) or { panic(err) }
	mut s := new_scene_server()
	defer {
		s.close()
	}
	jpath := path.replace('\\', '/')
	res := s.handle('{"jsonrpc":"2.0","id":1,"method":"scene.save","params":{"path":"${jpath}"}}') or { panic('no response') }
	assert error_code(parse(res) or { panic('not JSON') }) == code_io_error
	assert (os.read_file(path) or { panic(err) }) == 'OLD'
	assert os.is_dir(tmp_dir)
}

fn test_save_unicode_path() {
	dir := os.join_path(os.temp_dir(), 'vcore_scene_unicode_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'scene_ğüş.vscene')
	mut s := new_scene_server()
	defer {
		s.close()
	}
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":2}}}}') or { panic('no response') }
	jpath := path.replace('\\', '/')
	res := s.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${jpath}"}}') or { panic('no response') }
	out := parse(res) or { panic('not JSON') }
	result := pick(out, 'result')
	assert pick(result, 'entities').f64() == 1
	content := scene_text(s.world(), s.registry())
	assert pick(result, 'bytes').f64() == f64(content.len)
	assert (os.read_file(path) or { panic(err) }) == content
	assert !os.exists(path + '.tmp')
}

fn scene_load_dir() string {
	return os.join_path(os.temp_dir(), 'vcore_scene_load_test')
}

// Writes a test file; the returned path uses forward slashes for the JSON text.
fn write_scene_file(name string, content string) string {
	dir := scene_load_dir()
	os.mkdir_all(dir) or { panic(err) }
	path := os.join_path(dir, name)
	os.write_file(path, content) or { panic(err) }
	return path.replace('\\', '/')
}

fn load_reply(mut s Server, path string) Val {
	return scene_call(mut s, '{"jsonrpc":"2.0","id":9,"method":"scene.load","params":{"path":"${path}"}}')
}

fn spawn_one(mut s Server) {
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":7,"y":8}}}}') or { panic('no response') }
}

fn test_save_load_save_byte_equal() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":1,"r":0.5,"g":0,"b":1}}}}') or { panic('no response') }
	spawn_one(mut s)
	path_a := write_scene_file('a.vscene', scene_text(s.world(), s.registry()))
	path_b := os.join_path(dir, 'b.vscene').replace('\\', '/')
	s.handle('{"jsonrpc":"2.0","id":2,"method":"scene.save","params":{"path":"${path_a}"}}') or { panic('no response') }
	load_reply(mut s, path_a)
	s.handle('{"jsonrpc":"2.0","id":3,"method":"scene.save","params":{"path":"${path_b}"}}') or { panic('no response') }
	assert (os.read_file(path_a) or { panic(err) }) == (os.read_file(path_b) or { panic(err) })
}

fn test_load_twice_same_hash() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	spawn_one(mut s)
	path := write_scene_file('twice.vscene', scene_text(s.world(), s.registry()))
	load_reply(mut s, path)
	h1 := s.engine.state_hash()
	load_reply(mut s, path)
	assert s.engine.state_hash() == h1
}

fn test_dense_world_roundtrip_same_hash() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	for i in 0 .. 5 {
		s.handle('{"jsonrpc":"2.0","id":${i},"method":"entity.spawn","params":{"components":{"Transform":{"x":${i}.5,"y":-${i}},"Body":{"vx":1,"vy":0.25}}}}') or { panic('no response') }
	}
	before := s.engine.state_hash()
	path := write_scene_file('dense.vscene', scene_text(s.world(), s.registry()))
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == 5
	assert s.engine.state_hash() == before
}

fn test_holey_world_roundtrip_values() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1,"y":2}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":5,"y":6}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Transform":{"x":9,"y":10}}}}') or { panic('no response') }
	s.handle('{"jsonrpc":"2.0","id":4,"method":"entity.despawn","params":{"entity":1}}') or { panic('no response') }
	saved := scene_text(s.world(), s.registry())
	path := write_scene_file('holey.vscene', saved)
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == 2
	assert scene_text(s.world(), s.registry()) == saved
}

fn test_load_errors_leave_world_untouched() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	spawn_one(mut s)
	before := s.engine.state_hash()
	mut many := []string{}
	for _ in 0 .. 65 {
		many << '{"components":{}}'
	}
	cases := [
		// broken JSON
		['broken.vscene', '{"format":"vscene","version":1,"entities":[', '-32602'],
		// wrong format and version
		['format.vscene', '{"format":"json","version":1,"entities":[]}', '-32602'],
		['version.vscene', '{"format":"vscene","version":3,"entities":[]}', '-32602'],
		// unknown component
		['unknown.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Nope":{}}}]}', '1002'],
		// readonly field (prev_x)
		['readonly.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":1,"prev_x":0}}}]}', '1009'],
		// type mismatch (a non-i32 value, or a non-number f32)
		['type.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Sprite":{"r":true}}}]}', '-32602'],
		// world capacity (test: 64)
		['many.vscene', '{"format":"vscene","version":1,"entities":[${many.join(',')}]}', '1006'],
	]
	for c in cases {
		path := write_scene_file(c[0], c[1])
		reply := load_reply(mut s, path)
		assert error_code(reply).str() == c[2], 'code ${c[0]}: ${error_code(reply)}'
		assert s.engine.state_hash() == before, 'world changed: ${c[0]}'
	}
}

fn test_load_error_data_names_entity_component_field() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('ro.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":1}}},{"components":{"Transform":{"x":1,"prev_y":0}}}]}')
	data := pick(pick(load_reply(mut s, path), 'error'), 'data')
	assert pick(data, 'entity_index').f64() == 1
	assert pick(data, 'component').str() == 'Transform'
	assert pick(data, 'field').str() == 'prev_y'
}

// A non-finite number error (text value) also names the entity, component and field: the -32602 contract.
fn test_load_nonfinite_error_names_entity_component_field() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('nonfinite.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":1}}},{"components":{"Transform":{"x":"abc"}}}]}')
	reply := load_reply(mut s, path)
	assert error_code(reply) == -32602
	data := pick(pick(reply, 'error'), 'data')
	assert pick(data, 'entity_index').f64() == 1
	assert pick(data, 'component').str() == 'Transform'
	assert pick(data, 'field').str() == 'x'
}

fn test_load_refused_while_recording() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('rec.vscene', '{"format":"vscene","version":1,"entities":[]}')
	scene_call(mut s, '{"jsonrpc":"2.0","id":1,"method":"record.start"}')
	assert error_code(load_reply(mut s, path)) == code_record_state
}

fn test_load_clears_history() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	spawn_one(mut s)
	path := write_scene_file('hist.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":3}}}]}')
	load_reply(mut s, path)
	undo := scene_call(mut s, '{"jsonrpc":"2.0","id":5,"method":"history.undo"}')
	assert pick(scene_result(undo), 'applied').as_bool() == false
	assert s.engine.world.entities().high_water() == 1
}

fn test_load_accepts_bom_and_crlf() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	body := '{\r\n"format":"vscene",\r\n"version":1,\r\n"entities":[\r\n{"components":{"Transform":{"x":2,"y":"nan"}}}\r\n]\r\n}\r\n'
	path := write_scene_file('bom.vscene', '\xef\xbb\xbf' + body)
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == 1
	assert scene_text(s.world(), s.registry()).contains('"x":2')
}

fn test_component_set_rejects_nan_string_in_explicit_range() {
	mut s := new_scene_server()
	defer {
		s.close()
	}
	spawn_one(mut s)
	reply := scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"component.set","params":{"entity":0,"component":"Sprite","field":"r","value":"nan"}}')
	assert error_code(reply) == -32602
}

// The out-of-range value (NaN) declared in the scene is loaded, because it matches the type.
fn test_load_accepts_nan_in_explicit_range() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('nan_range.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Sprite":{"r":"nan"}}}]}')
	assert error_code(load_reply(mut s, path)) == -1
	assert scene_text(s.world(), s.registry()).contains('"r":"nan"')
}

fn test_load_nonfinite_default_range_roundtrip_byte_equal() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('nonfinite.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":"inf","y":0}}},{"components":{"Transform":{"x":"-inf","y":1}}},{"components":{"Transform":{"x":"nan","y":2}}}]}')
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == 3
	first := scene_text(s.world(), s.registry())
	path2 := write_scene_file('nonfinite2.vscene', first)
	load_reply(mut s, path2)
	assert scene_text(s.world(), s.registry()) == first
}

// Scene at full capacity: the parse arena is sized from the file size, and the request arena is not enough.
fn test_full_capacity_scene_roundtrip_byte_equal() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	n := 20000
	mut s := Server.new(sim.Config{ capacity: u32(n), queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	mut ents := []string{}
	for i in 0 .. n {
		ents << '{"components":{"Transform":{"x":${i}.25,"y":-${i % 97}},"Sprite":{"size":1,"r":0.5,"g":0,"b":1}}}'
	}
	path := write_scene_file('full.vscene', '{"format":"vscene","version":1,"capacity":${n},"entities":[${ents.join(',\n')}]}')
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == n
	first := scene_text(s.world(), s.registry())
	path2 := write_scene_file('full2.vscene', first)
	load_reply(mut s, path2)
	assert scene_text(s.world(), s.registry()) == first
}

// The helpers from server_test.v are not visible in this file: it does the same work here.
fn scene_call(mut s Server, line string) Val {
	out := s.handle(line) or { panic('no response: ${line}') }
	return parse(out) or { panic('response is not JSON: ${out}') }
}

fn scene_result(v Val) Val {
	return pick(v, 'result')
}

// JSON cannot carry a NaN number: NaN is passed directly to field_write; the explicit range guard in protocol writes must catch it.
fn test_field_write_nan_number_rejected_in_explicit_range() {
	s := new_scene_server()
	schema := s.registry().component(ecs.sprite_id) or { panic('Sprite not found') }
	mut code := 0
	s.field_write('Sprite', schema, 'r', num(math.nan()), false) or {
		if err is RpcError {
			code = err.err_code
		}
	}
	assert code == code_invalid_params
}

// The out-of-range value (inf) declared in the scene is loaded, because it matches the type.
fn test_load_accepts_inf_in_explicit_range() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('inf_range.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Sprite":{"r":"inf"}}}]}')
	assert error_code(load_reply(mut s, path)) == -1
	assert scene_text(s.world(), s.registry()).contains('"r":"inf"')
}

// A successful scene.load increments the counter; a failed load (no path) does not increment it.
fn test_load_count_counts_successful_loads() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	spawn_one(mut s)
	path := write_scene_file('count.vscene', scene_text(s.world(), s.registry()))
	assert s.load_count() == 0
	load_reply(mut s, path)
	assert s.load_count() == 1
	load_reply(mut s, path + '.missing')
	assert s.load_count() == 1, 'a failed load is not counted'
}

// Old format (Sprite with only size,r,g,b): the new fields count as missing and are read as zero.
fn test_scene_load_without_new_fields() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('old.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":1,"y":2},"Sprite":{"size":1,"r":0.5,"g":0,"b":1}}}]}')
	reply := load_reply(mut s, path)
	assert pick(scene_result(reply), 'entities').len() == 1
	assert scene_text(s.world(), s.registry()).contains('"Sprite":{"size":1,"r":0.5,"g":0,"b":1,"h":0,"shape":0}')
}

// sim.reset and scene.load keep the loaded scripts (same order); the script keeps affecting the new world.
fn test_scripts_survive_reset_and_scene_load() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	for sc in [['first', '@event on_tick(e) with Sprite {\n log(1)\n}\n'],
		['rule', '@event on_tick(e) with Sprite {\n e.Sprite.g = 0.5\n}\n']] {
		esc := sc[1].replace('\n', '\\n')
		r := scene_call(mut s, '{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"${sc[0]}","source":"${esc}"}}')
		assert pick(scene_result(r), 'ok').as_bool()
	}
	spawn_sprite := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{},"Body":{},"Sprite":{"size":1}}}}'
	scene_call(mut s, spawn_sprite)
	path := write_scene_file('keep.vscene', scene_text(s.world(), s.registry()))
	for how in ['sim.reset', 'scene.load'] {
		if how == 'sim.reset' {
			scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"sim.reset"}')
			scene_call(mut s, spawn_sprite)
		} else {
			assert error_code(scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"scene.load","params":{"path":"${path}"}}')) == -1
		}
		assert s.engine.scripts() == ['first', 'rule']
		assert s.engine.runtime_errors(0).len == 0
		scene_call(mut s, '{"jsonrpc":"2.0","id":5,"method":"sim.step","params":{"n":2}}')
		bits := s.engine.world.get_field(ecs.make_entity(0, 0), ecs.sprite_id, 2) or { panic('field not found') }
		assert math.f32_from_bits(u32(bits)) == 0.5
		lst := pick(pick(scene_call(mut s, '{"jsonrpc":"2.0","id":6,"method":"script.list"}'), 'result'), 'scripts')
		assert lst.len() == 2
		assert pick(lst.at(0) or { null_val() }, 'name').str() == 'first'
		assert pick(lst.at(1) or { null_val() }, 'name').str() == 'rule'
		assert pick(lst.at(1) or { null_val() }, 'source_hash').str().len > 0
	}
}

const scene_health_fields = '[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp \\"x\\"","desc":"can"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"},{"name":"target","type":"entity"},{"name":"kind","type":"symbol","readonly":true}]'

fn health_scene_server() Server {
	mut s := new_scene_server()
	r := scene_call(mut s, '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":${scene_health_fields}}}')
	assert error_code(r) == -1
	scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1},"Health":{"hp":12.5,"armor":-3,"alive":true,"target":null}}}}')
	scene_call(mut s, '{"jsonrpc":"2.0","id":3,"method":"entity.spawn","params":{"components":{"Health":{"hp":100,"armor":2147483647,"alive":false,"target":0}}}}')
	return s
}

fn scene_get(mut s Server, e int) string {
	return s.handle('{"jsonrpc":"2.0","id":4,"method":"entity.get","params":{"entity":${e}}}') or { panic('no response') }
}

fn test_save_non_f32_no_longer_asserts() {
	mut s := health_scene_server()
	defer {
		s.close()
	}
	text := scene_text(s.world(), s.registry())
	assert text.starts_with('{"format":"vscene","version":2,"capacity":64,"components":[{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp \\"x\\"","desc":"can"},{"name":"armor","type":"i32"}')
	assert text.contains('"armor":-3,"alive":true,"target":null}')
	assert text.contains('"armor":2147483647,"alive":false,"target":0}')
}

fn test_v2_scene_defines_components_and_round_trips() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut a := health_scene_server()
	defer {
		a.close()
	}
	path_a := write_scene_file('v2a.vscene', scene_text(a.world(), a.registry()))
	mut b := new_scene_server()
	defer {
		b.close()
	}
	assert b.registry().count() == 6
	reply := load_reply(mut b, path_a)
	assert error_code(reply) == -1
	assert pick(scene_result(reply), 'entities').len() == 2
	assert b.registry().count() == 7
	assert scene_get(mut b, 0) == scene_get(mut a, 0)
	assert scene_get(mut b, 1) == scene_get(mut a, 1)
	assert scene_text(b.world(), b.registry()) == scene_text(a.world(), a.registry())
	// The same file is reloaded: the schema is already in the same layout.
	assert error_code(load_reply(mut b, path_a)) == -1
	assert b.registry().count() == 7
}

fn test_v2_conflict_keeps_world() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut a := health_scene_server()
	defer {
		a.close()
	}
	path_a := write_scene_file('v2c.vscene', scene_text(a.world(), a.registry()))
	mut b := new_scene_server()
	defer {
		b.close()
	}
	scene_call(mut b, '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32"}]}}')
	scene_call(mut b, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Health":{"hp":3}}}}')
	before := b.handle('{"jsonrpc":"2.0","id":5,"method":"schema.components"}') or { panic('no response') }
	hash := b.engine.state_hash()
	reply := load_reply(mut b, path_a)
	assert error_code(reply) == 1016
	assert pick(pick(pick(reply, 'error'), 'data'), 'component').str() == 'Health'
	assert b.world().alive_count() == 1
	assert b.engine.state_hash() == hash
	assert (b.handle('{"jsonrpc":"2.0","id":5,"method":"schema.components"}') or { panic('no response') }) == before
}

// A static component name in the v2 schema gives 1016, even with a fully static layout: the same rule as component.define.
fn test_v2_static_component_name_conflicts() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut b := new_scene_server()
	defer {
		b.close()
	}
	spawn_one(mut b)
	hash := b.engine.state_hash()
	tr := b.registry().component(ecs.transform_id) or { panic('Transform not found') }
	mut fs := []string{}
	for f in tr.fields {
		mut o := '{"name":"${f.name}","type":"${f.typ.name()}"'
		if f.ranged {
			o += ',"min":${f.min},"max":${f.max}'
		}
		if f.unit.len > 0 {
			o += ',"unit":"${f.unit}"'
		}
		if f.desc.len > 0 {
			o += ',"desc":"${f.desc}"'
		}
		if f.readonly {
			o += ',"readonly":true'
		}
		fs << o + '}'
	}
	head := '{"format":"vscene","version":2,"capacity":64,"components":[{"name":"Transform","fields":'
	for i, fields in ['[{"name":"x","type":"f32"}]', '[' + fs.join(',') + ']'] {
		path := write_scene_file('static${i}.vscene', head + fields + '}],"entities":[]}')
		reply := load_reply(mut b, path)
		assert error_code(reply) == 1016, fields
		assert pick(pick(pick(reply, 'error'), 'data'), 'component').str() == 'Transform'
		assert b.world().alive_count() == 1
		assert b.engine.state_hash() == hash
		assert b.registry().count() == 6
	}
}

fn spawn_health(mut s Server, fields string) {
	r := scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Health":{${fields}}}}}')
	assert error_code(r) == -1
}

// In the file an entity field holds the target's position in file order: a world with holes and a reused slot loads
// with the correct references.
fn test_v2_entity_refs_are_file_ordinals() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut a := new_scene_server()
	defer {
		a.close()
	}
	scene_call(mut a, '{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":${scene_health_fields}}}')
	spawn_health(mut a, '"hp":1')
	spawn_health(mut a, '"hp":2,"target":2')
	spawn_health(mut a, '"hp":3,"target":0')
	scene_call(mut a, '{"jsonrpc":"2.0","id":3,"method":"entity.despawn","params":{"entity":0}}')
	spawn_health(mut a, '"hp":4')
	// File order: the entity that reuses slot 0, then 1 and 2. A dead target (0, generation 0) becomes null.
	text := scene_text(a.world(), a.registry())
	assert text.contains('"hp":2,"armor":0,"alive":false,"target":2}')
	assert text.contains('"hp":3,"armor":0,"alive":false,"target":null}')
	path := write_scene_file('refs.vscene', text)
	mut b := new_scene_server()
	defer {
		b.close()
	}
	assert error_code(load_reply(mut b, path)) == -1
	e1 := ecs.make_entity(1, 0)
	e2 := ecs.make_entity(2, 0)
	assert (b.world().get_field(e1, 6, 3) or { panic('field not found') }) == u64(e2)
	assert (b.world().get_field(e2, 6, 3) or { panic('field not found') }) == u64(ecs.null_entity)
	assert scene_text(b.world(), b.registry()) == text
	// An out-of-range position gives -32602; the world does not change.
	hash := b.engine.state_hash()
	bad := write_scene_file('refs_bad.vscene', text.replace('"target":2}', '"target":9}'))
	assert error_code(load_reply(mut b, bad)) == -32602
	assert b.engine.state_hash() == hash
}

fn test_v2_component_cap_is_1015() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut b := new_scene_server()
	defer {
		b.close()
	}
	spawn_one(mut b)
	hash := b.engine.state_hash()
	mut cs := []string{}
	for i in 0 .. 59 {
		cs << '{"name":"C${i}","fields":[{"name":"a","type":"i32"}]}'
	}
	path := write_scene_file('cap.vscene', '{"format":"vscene","version":2,"capacity":64,"components":[${cs.join(',')}],"entities":[]}')
	assert error_code(load_reply(mut b, path)) == 1015
	assert b.world().alive_count() == 1
	assert b.engine.state_hash() == hash
	assert b.registry().count() == 6
}

// If the script stores do not fit in script_component_bytes, the result is 1015 and the old world stays (not internal_error).
fn test_v2_script_budget_is_1015() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut a := health_scene_server()
	defer {
		a.close()
	}
	path := write_scene_file('budget.vscene', scene_text(a.world(), a.registry()))
	mut b := Server.new(sim.Config{
		capacity:               64
		queue_capacity:         64
		record_capacity:        1024
		script_component_bytes: 1024
	}) or { panic(err) }
	defer {
		b.close()
	}
	spawn_one(mut b)
	hash := b.engine.state_hash()
	assert error_code(load_reply(mut b, path)) == 1015
	assert b.world().alive_count() == 1
	assert b.engine.state_hash() == hash
	assert b.registry().count() == 6
}

fn test_v2_bad_schema_rejected() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut b := new_scene_server()
	defer {
		b.close()
	}
	spawn_one(mut b)
	hash := b.engine.state_hash()
	head := '{"format":"vscene","version":2,"capacity":64,'
	bad := [
		head + '"components":[{"name":"H","fields":[{"name":"a","type":"quat"}]}],"entities":[]}',
		head + '"components":[{"name":"H","fields":[{"name":"a","type":"i32"}]},{"name":"H","fields":[{"name":"a","type":"i32"}]}],"entities":[]}',
		head + '"components":[{"name":"H","fields":[{"name":"a","type":"i32"}]}],"entities":[{"components":{"H":{"a":"x"}}}]}',
		head + '"components":[{"name":"H","fields":[{"name":"a","type":"i32","min":-1e10}]}],"entities":[]}',
		head + '"components":{"H":1},"entities":[]}',
	]
	for i, text in bad {
		path := write_scene_file('bad${i}.vscene', text)
		assert error_code(load_reply(mut b, path)) == -32602, text
		assert b.registry().count() == 6, text
		assert b.engine.state_hash() == hash, text
	}
}

fn test_v1_loader_still_works() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	path := write_scene_file('v1.vscene', '{"format":"vscene","version":1,"capacity":64,"entities":[{"components":{"Transform":{"x":1}}}]}')
	assert error_code(load_reply(mut s, path)) == -1
	assert s.world().alive_count() == 1
	undef := write_scene_file('v1u.vscene', '{"format":"vscene","version":1,"entities":[{"components":{"Health":{"hp":1}}}]}')
	assert error_code(load_reply(mut s, undef)) == 1002
	assert s.world().alive_count() == 1
}

// A min/max declared in scene mode is an editing constraint: a script may write out of range, and the saved scene still loads.
fn test_scene_accepts_out_of_range_script_values() {
	dir := scene_load_dir()
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	mut s := new_scene_server()
	defer {
		s.close()
	}
	src := '@component Vit { hp f32 @[min: 0, max: 100] n i32 @[min: 0, max: 10] }\\n@event on_tick(e) with Vit {\\n e.Vit.hp = e.Vit.hp - 7\\n}\\n'
	r := scene_call(mut s, '{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"v","source":"${src}"}}')
	assert pick(scene_result(r), 'ok').as_bool()
	for i in 0 .. 3 {
		scene_call(mut s, '{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Vit":{"hp":3,"n":4}}}}')
		_ = i
	}
	scene_call(mut s, '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":2}}')
	vit := s.registry().find('Vit') or { panic('Vit not found') }
	// Entity 1: infinite, entity 2: NaN; entity 0: -4 by the script; i32 out of range: 99.
	assert s.engine.world.set_field(ecs.make_entity(1, 0), vit, 0, u64(math.f32_bits(f32(math.inf(1))))) == .ok
	assert s.engine.world.set_field(ecs.make_entity(2, 0), vit, 0, u64(math.f32_bits(f32(math.nan())))) == .ok
	assert s.engine.world.set_field(ecs.make_entity(0, 0), vit, 1, u64(u32(i32(99)))) == .ok
	hp0 := s.engine.world.get_field(ecs.make_entity(0, 0), vit, 0) or { panic('field not found') }
	assert math.f32_from_bits(u32(hp0)) == -4
	text := scene_text(s.world(), s.registry())
	path := write_scene_file('oor.vscene', text)
	assert error_code(load_reply(mut s, path)) == -1
	assert scene_text(s.world(), s.registry()) == text
	hp1 := s.engine.world.get_field(ecs.make_entity(1, 0), vit, 0) or { panic('field not found') }
	assert math.is_inf(f64(math.f32_from_bits(u32(hp1))), 1)
	n0 := s.engine.world.get_field(ecs.make_entity(0, 0), vit, 1) or { panic('field not found') }
	assert i32(u32(n0)) == 99
	// Protocol writes still enforce the range.
	assert error_code(scene_call(mut s, '{"jsonrpc":"2.0","id":9,"method":"component.set","params":{"entity":0,"component":"Vit","field":"hp","value":101}}')) == -32602
}
