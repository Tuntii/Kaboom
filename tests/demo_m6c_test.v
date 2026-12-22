module main

import math
import os
import protocol
import sim
import x.json2

// M6c demo scene (spec §3): health_demo.vscene + health.vs run deterministically for 300 steps; some entities die.

const steps = 300

fn rpc(mut s protocol.Server, id int, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":${id},"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	return json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
}

fn result(m map[string]json2.Any) map[string]json2.Any {
	return (m['result'] or { panic('no result: ${m}') }).as_map()
}

fn demo_path(rel string) string {
	return os.join_path(@VMODROOT, 'examples', 'health', rel).replace('\\', '/')
}

// (live entity count, count with Health, count of hp outside range) — in-process, no JSON.
fn survey(s &protocol.Server) (int, int, int) {
	w := s.world()
	reg := s.registry()
	hid := reg.find('Health') or { panic('Health is not defined') }
	hc := reg.component(hid) or { panic('no Health schema') }
	hp_i := hc.field_index('hp') or { panic('no hp field') }
	alloc := w.entities()
	mut alive := 0
	mut with_health := 0
	mut bad := 0
	for i in 0 .. alloc.high_water() {
		e := alloc.handle_at(i) or { continue }
		alive++
		if !w.has(e, hid) {
			continue
		}
		with_health++
		hp := f64(math.f32_from_bits(u32(w.get_field(e, hid, hp_i) or { panic('hp could not be read') })))
		if !(hp >= 0 && hp <= 100) {
			bad++
		}
	}
	return alive, with_health, bad
}

fn run_demo() (int, int, int, int, string) {
	mut s := protocol.Server.new(sim.Config{
		capacity:        5004
		record_capacity: 1
	}) or { panic(err) }
	defer {
		s.close()
	}
	ld := result(rpc(mut s, 1, 'scene.load', '{"path":"${demo_path('health_demo.vscene')}"}'))
	assert (ld['entities'] or { panic('no entities') }).as_array().len == 5004
	sl := result(rpc(mut s, 2, 'script.load', '{"name":"health","path":"${demo_path('health.vs')}"}'))
	assert (sl['ok'] or { panic('no ok: ${sl}') }).bool() == true, '${sl}'
	alive0, health0, bad0 := survey(&s)
	assert bad0 == 0
	rpc(mut s, 3, 'sim.step', '{"n":${steps}}')
	alive1, health1, bad1 := survey(&s)
	assert bad1 == 0, 'hp outside [0,100]: ${bad1}'
	errs := result(rpc(mut s, 5, 'script.errors', '{}'))
	assert (errs['errors'] or { panic('no errors') }).as_array().len == 0, 'runtime errors: ${errs}'
	h := (result(rpc(mut s, 4, 'sim.state_hash', '{}'))['hash'] or { panic('no hash') }).str()
	return alive0, health0, alive1, health1, h
}

fn test_health_demo_runs_deterministically() {
	a0, h0, a1, h1, hash1 := run_demo()
	assert h0 == 5000
	assert a1 < a0, 'entity count did not drop: ${a0} -> ${a1}'
	assert h1 < h0
	_, _, _, _, hash2 := run_demo()
	assert hash1 == hash2
}
