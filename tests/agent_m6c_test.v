module main

import os
import protocol
import sim
import x.json2

// M6c agent scenario (spec §3): the agent loads health.vs from the file, steps, edits the file, then calls script.reload.
// The hash stays the same after a code change; when a new field is added, the remaining values, entity ids and tick are kept, and the new rule runs.

const health_v1 = "@component Health { hp f32 @[min: 0, max: 1000, unit: 'hp'] }\n@event on_tick(e) with Health {\n    e.Health.hp = e.Health.hp + 1\n}\n"
const health_v1_code = "@component Health { hp f32 @[min: 0, max: 1000, unit: 'hp'] }\n@event on_tick(e) with Health {\n    e.Health.hp = e.Health.hp + 10\n}\n"
const health_v2 = "@component Health {\n    hp f32 @[min: 0, max: 1000, unit: 'hp']\n    armor i32\n}\n@event on_tick(e) with Health {\n    e.Health.armor = e.Health.armor + 1\n}\n"

fn rpc(mut s protocol.Server, id int, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":${id},"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	return json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
}

fn result(m map[string]json2.Any) map[string]json2.Any {
	return (m['result'] or { panic('no result: ${m}') }).as_map()
}

fn health_of(mut s protocol.Server, e int) map[string]json2.Any {
	r := result(rpc(mut s, 300, 'entity.get', '{"entity":${e}}'))
	comps := (r['components'] or { panic('no components') }).as_map()
	return (comps['Health'] or { panic('no Health: ${comps}') }).as_map()
}

fn transform_x(mut s protocol.Server, e int) f64 {
	r := result(rpc(mut s, 302, 'entity.get', '{"entity":${e}}'))
	comps := (r['components'] or { panic('no components') }).as_map()
	return ((comps['Transform'] or { panic('no Transform') }).as_map()['x'] or { panic('no x') }).f64()
}

fn state_hash(mut s protocol.Server) string {
	return (result(rpc(mut s, 301, 'sim.state_hash', '{}'))['hash'] or { panic('no hash') }).str()
}

fn test_agent_m6c_hot_reload_scenario() {
	dir := os.join_path(os.temp_dir(), 'vcore_agent_m6c_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'health.vs').replace('\\', '/')
	mut s := protocol.Server.new(sim.Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 1024
	}) or { panic(err) }
	defer {
		s.close()
	}

	// 1. health.vs is loaded from the file; three entities, five steps.
	os.write_file(path, health_v1) or { panic(err) }
	r := result(rpc(mut s, 1, 'script.load', '{"name":"health","path":"${path}"}'))
	assert (r['ok'] or { panic('') }).bool() == true, '${r}'
	mut ids := []int{}
	for i in 0 .. 3 {
		sp := result(rpc(mut s, 2, 'entity.spawn', '{"components":{"Transform":{"x":${i}},"Health":{"hp":${10 * (i + 1)}}}}'))
		ids << int((sp['entity'] or { panic('') }).f64())
	}
	rpc(mut s, 3, 'sim.step', '{"n":5}')
	tick0 := int((result(rpc(mut s, 4, 'sim.state_hash', '{}'))['tick'] or { panic('') }).f64())

	// 2. Code change: the hash is the same, the file is read again.
	h1 := state_hash(mut s)
	os.write_file(path, health_v1_code) or { panic(err) }
	rc := result(rpc(mut s, 5, 'script.reload', '{"name":"health"}'))
	assert (rc['ok'] or { panic('') }).bool() == true, '${rc}'
	assert (rc['migrated'] or { panic('') }).as_array().len == 0
	assert state_hash(mut s) == h1

	// 3. Field added: the hp values (the migration applies the queue first, so the pending +1 of the last step is visible), ids and tick are the same;
	// armor at its default value; the new rule runs.
	hp_before := ids.map((health_of(mut s, it)['hp'] or { panic('') }).f64())
	x_before := ids.map(transform_x(mut s, it))
	os.write_file(path, health_v2) or { panic(err) }
	rm := result(rpc(mut s, 6, 'script.reload', '{"name":"health"}'))
	assert (rm['ok'] or { panic('') }).bool() == true, '${rm}'
	assert (rm['migrated'] or { panic('') }).as_array().map(it.str()) == ['Health']
	assert int((result(rpc(mut s, 7, 'sim.state_hash', '{}'))['tick'] or { panic('') }).f64()) == tick0
	// Static components (Transform) are not affected by the migration.
	assert ids.map(transform_x(mut s, it)) == x_before
	for k, e in ids {
		h := health_of(mut s, e)
		assert (h['hp'] or { panic('') }).f64() == hp_before[k] + 1
		assert (h['armor'] or { panic('') }).f64() == 0
	}
	assert (result(rpc(mut s, 8, 'query.entities', '{"with":["Health"]}'))['entities'] or { panic('') }).as_array().map(int(it.f64())) == ids
	rpc(mut s, 9, 'sim.step', '{"n":4}')
	for e in ids {
		assert (health_of(mut s, e)['armor'] or { panic('') }).f64() > 0
	}

	// 4. Broken file: ok false, nothing changes; fixing it brings it back.
	h2 := state_hash(mut s)
	os.write_file(path, '@event on_tick(e) with Health {\n    e.Health.nope = 1\n}\n') or { panic(err) }
	rb := result(rpc(mut s, 10, 'script.reload', '{"name":"health"}'))
	assert (rb['ok'] or { panic('') }).bool() == false
	assert state_hash(mut s) == h2
	os.write_file(path, health_v2) or { panic(err) }
	assert (result(rpc(mut s, 11, 'script.reload', '{"name":"health"}'))['ok'] or { panic('') }).bool() == true
}
