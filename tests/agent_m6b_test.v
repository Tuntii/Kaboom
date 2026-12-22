module main

import os
import protocol
import sim
import x.json2

// M6b agent scenario (spec §3): the script defines its own component, a collision reduces hp, the scene is saved;
// a new server with no script loads the scene (Health becomes visible), and the same script loads without conflict and its handler runs.

const health_script = "@component Health { hp f32 @[min: 0, max: 100, unit: 'hp', desc: 'can'] }\n@event on_collision(a, b) with Health {\n    a.Health.hp = a.Health.hp - 10\n}\n"

fn rpc(mut s protocol.Server, id int, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":${id},"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	return json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
}

fn result(m map[string]json2.Any) map[string]json2.Any {
	return (m['result'] or { panic('no result: ${m}') }).as_map()
}

fn new_server() protocol.Server {
	return protocol.Server.new(sim.Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 1024
	}) or { panic(err) }
}

fn hp(mut s protocol.Server, e int) f64 {
	r := result(rpc(mut s, 300, 'entity.get', '{"entity":${e}}'))
	comps := (r['components'] or { panic('no components') }).as_map()
	h := (comps['Health'] or { panic('no Health: ${comps}') }).as_map()
	return (h['hp'] or { panic('no hp') }).f64()
}

fn load_script(mut s protocol.Server, src string) map[string]json2.Any {
	return result(rpc(mut s, 100, 'script.load', '{"name":"health","source":${json2.encode(src)}}'))
}

fn test_agent_m6b_script_component_scenario() {
	dir := os.join_path(os.temp_dir(), 'vcore_agent_m6b_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'health.vscene').replace('\\', '/')

	// 1. Script that defines the component and lowers hp on collision.
	mut s := new_server()
	r := load_script(mut s, health_script)
	assert (r['ok'] or { panic('') }).bool() == true, '${r}'

	// 2. Two colliding circles, both with Health.
	for i in 0 .. 2 {
		sp := rpc(mut s, i, 'entity.spawn', '{"components":{"Transform":{"x":${f64(i) * 0.5 - 0.25},"y":0},"Body":{"vx":${1 - 2 * i},"vy":0},"Collider":{"radius":0.5,"restitution":0.5},"Dynamics":{},"Health":{"hp":100}}}')
		assert 'error' !in sp, '${sp}'
	}

	// 3. Advance until the collision; hp must have dropped.
	mut dropped := false
	for _ in 0 .. 30 {
		rpc(mut s, 1, 'sim.step', '{"n":1}')
		if hp(mut s, 0) < 100 {
			dropped = true
			break
		}
	}
	assert dropped, 'collision did not happen'
	assert hp(mut s, 0) <= 90

	// 4. Save the scene.
	sv := rpc(mut s, 2, 'scene.save', '{"path":"${path}"}')
	assert 'error' !in sv, '${sv}'
	s.close()

	// 5. New server, no script: scene.load defines Health and it is visible on the entities.
	mut s2 := new_server()
	ld := rpc(mut s2, 3, 'scene.load', '{"path":"${path}"}')
	assert 'error' !in ld, '${ld}'
	assert hp(mut s2, 0) <= 90
	hp_before := hp(mut s2, 1)

	// 6. Same script: no conflict, and the handler runs on the loaded entities.
	r2 := load_script(mut s2, health_script)
	assert (r2['ok'] or { panic('') }).bool() == true, '${r2}'
	assert (r2['errors'] or { panic('') }).as_array().len == 0
	// The two loaded circles collide again: push them toward each other.
	for i in 0 .. 2 {
		rpc(mut s2, 10 + i, 'component.set', '{"entity":${i},"component":"Body","field":"vx","value":${1 - 2 * i}}')
	}
	mut again := false
	for _ in 0 .. 30 {
		rpc(mut s2, 4, 'sim.step', '{"n":1}')
		if hp(mut s2, 1) < hp_before {
			again = true
			break
		}
	}
	assert again, 'handler did not run on the loaded entities'
	s2.close()
}
