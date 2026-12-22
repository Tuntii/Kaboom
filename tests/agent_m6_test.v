module main

import protocol
import sim
import x.json2

// M6a agent scenario (core components only): a script with a typo gives structured errors; the fixed one
// writes Sprite.g from Body.vx; an infinite-loop handler gives an instruction budget error and leaves the world hash unchanged.

const typo_script = '@event on_tick(e) with Body, Sprit {\n    e.Sprite.g = e.Body.vxx / 10\n}\n'
const fixed_script = '@event on_tick(e) with Body, Sprite {\n    e.Sprite.g = e.Body.vx / 10\n}\n'
const spin_script = '@event on_tick(e) with Body {\n    for true {\n    }\n}\n'

fn rpc(mut s protocol.Server, id int, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":${id},"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	return json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
}

fn result(m map[string]json2.Any) map[string]json2.Any {
	return (m['result'] or { panic('no result: ${m}') }).as_map()
}

fn js(src string) string {
	return json2.encode(src)
}

fn load(mut s protocol.Server, name string, src string) map[string]json2.Any {
	return result(rpc(mut s, 100, 'script.load', '{"name":"${name}","source":${js(src)}}'))
}

fn new_world() protocol.Server {
	mut s := protocol.Server.new(sim.Config{
		capacity:        64
		queue_capacity:  256
		record_capacity: 1024
	}) or { panic(err) }
	for i in 0 .. 3 {
		r := rpc(mut s, i, 'entity.spawn', '{"components":{"Transform":{"x":${i * 10},"y":0},"Body":{"vx":${
			i + 1},"vy":0},"Sprite":{"size":1,"g":0,"shape":1}}}')
		assert 'error' !in r, '${r}'
	}
	return s
}

fn world_hash(mut s protocol.Server) string {
	return (result(rpc(mut s, 200, 'sim.state_hash', '{}'))['hash'] or { panic('no hash') }).str()
}

fn sprite_g(mut s protocol.Server, e int) f64 {
	r := result(rpc(mut s, 300, 'entity.get', '{"entity":${e}}'))
	comps := (r['components'] or { panic('no components') }).as_map()
	return ((comps['Sprite'] or { panic('no Sprite') }).as_map()['g'] or { panic('no g') }).f64()
}

fn test_agent_m6_typos_fix_and_fuel() {
	mut s := new_world()
	r1 := load(mut s, 'rule', typo_script)
	assert (r1['ok'] or { panic('') }).bool() == false
	errs := (r1['errors'] or { panic('') }).as_array()
	assert errs.len == 2, '${r1}'
	for e in errs {
		m := e.as_map()
		assert (m['file'] or { panic('') }).str() == 'rule'
		assert (m['line'] or { panic('') }).int() >= 1
		assert (m['col'] or { panic('') }).int() >= 1
		assert (m['code'] or { panic('') }).str().starts_with('E_')
	}
	// Sprit: line 1, column 30 (with list); vxx: line 2, column 25.
	e0 := errs[0].as_map()
	e1 := errs[1].as_map()
	assert (e0['line'] or { panic('') }).int() == 1 && (e0['col'] or { panic('') }).int() == 30
	assert (e0['code'] or { panic('') }).str() == 'E_UNKNOWN_COMPONENT'
	assert (e1['line'] or { panic('') }).int() == 2 && (e1['col'] or { panic('') }).int() == 25
	assert (e1['code'] or { panic('') }).str() == 'E_UNKNOWN_FIELD'
	hints := errs.map((it.as_map()['hint'] or { panic('') }).str())
	assert 'Sprite' in hints, '${hints}'
	assert 'vx' in hints, '${hints}'

	r2 := load(mut s, 'rule', fixed_script)
	assert (r2['ok'] or { panic('') }).bool() == true, '${r2}'
	assert (r2['errors'] or { panic('') }).as_array().len == 0
	rpc(mut s, 1, 'sim.step', '{"n":2}')
	for i in 0 .. 3 {
		g := sprite_g(mut s, i)
		assert g > 0.09 * f64(i + 1) && g < 0.11 * f64(i + 1), 'g[${i}]=${g}'
	}
	h_clean := world_hash(mut s)
	rpc(mut s, 2, 'sim.step', '{"n":3}')
	h_clean5 := world_hash(mut s)
	s.close()

	// The same run, plus an infinite-loop handler: instruction budget error, world unchanged.
	mut s2 := new_world()
	assert (load(mut s2, 'rule', fixed_script)['ok'] or { panic('') }).bool()
	rpc(mut s2, 1, 'sim.step', '{"n":2}')
	assert world_hash(mut s2) == h_clean
	assert (load(mut s2, 'spin', spin_script)['ok'] or { panic('') }).bool()
	rpc(mut s2, 2, 'sim.step', '{"n":3}')
	e := result(rpc(mut s2, 3, 'script.errors', '{}'))
	list := (e['errors'] or { panic('') }).as_array()
	assert list.len > 0, '${e}'
	first := list[0].as_map()
	assert (first['code'] or { panic('') }).str() == 'E_FUEL', '${first}'
	assert (first['script'] or { panic('') }).str() == 'spin'
	assert world_hash(mut s2) == h_clean5
	s2.close()
}
