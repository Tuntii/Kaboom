module main

import os
import protocol
import sim
import x.json2

// M6b ajan senaryosu (spec §3): betik kendi bileşenini tanımlar, çarpışma can düşürür, sahne kaydedilir;
// betiksiz yeni sunucu sahneyi yükler (Health görünür), aynı betik çakışmadan yüklenir ve handler çalışır.

const health_script = "@component Health { hp f32 @[min: 0, max: 100, unit: 'hp', desc: 'can'] }\n@event on_collision(a, b) with Health {\n    a.Health.hp = a.Health.hp - 10\n}\n"

fn rpc(mut s protocol.Server, id int, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":${id},"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('yanit yok: ${line}') }
	return json2.decode[json2.Any](out) or { panic('yanit JSON degil: ${out}') }.as_map()
}

fn result(m map[string]json2.Any) map[string]json2.Any {
	return (m['result'] or { panic('result yok: ${m}') }).as_map()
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
	comps := (r['components'] or { panic('components yok') }).as_map()
	h := (comps['Health'] or { panic('Health yok: ${comps}') }).as_map()
	return (h['hp'] or { panic('hp yok') }).f64()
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

	// 1. Bileşeni tanımlayan ve çarpışmada hp düşüren betik.
	mut s := new_server()
	r := load_script(mut s, health_script)
	assert (r['ok'] or { panic('') }).bool() == true, '${r}'

	// 2. Çarpışan iki daire, ikisinde de Health.
	for i in 0 .. 2 {
		sp := rpc(mut s, i, 'entity.spawn', '{"components":{"Transform":{"x":${f64(i) * 0.5 - 0.25},"y":0},"Body":{"vx":${1 - 2 * i},"vy":0},"Collider":{"radius":0.5,"restitution":0.5},"Dynamics":{},"Health":{"hp":100}}}')
		assert 'error' !in sp, '${sp}'
	}

	// 3. Çarpışma olana kadar ilerle; hp düşmüş olmalı.
	mut dropped := false
	for _ in 0 .. 30 {
		rpc(mut s, 1, 'sim.step', '{"n":1}')
		if hp(mut s, 0) < 100 {
			dropped = true
			break
		}
	}
	assert dropped, 'çarpışma olmadı'
	assert hp(mut s, 0) <= 90

	// 4. Sahneyi kaydet.
	sv := rpc(mut s, 2, 'scene.save', '{"path":"${path}"}')
	assert 'error' !in sv, '${sv}'
	s.close()

	// 5. Yeni sunucu, betik yok: scene.load Health'i tanımlar ve varlıklarda görünür.
	mut s2 := new_server()
	ld := rpc(mut s2, 3, 'scene.load', '{"path":"${path}"}')
	assert 'error' !in ld, '${ld}'
	assert hp(mut s2, 0) <= 90
	hp_before := hp(mut s2, 1)

	// 6. Aynı betik: çakışma yok ve handler yüklenen varlıklarda çalışır.
	r2 := load_script(mut s2, health_script)
	assert (r2['ok'] or { panic('') }).bool() == true, '${r2}'
	assert (r2['errors'] or { panic('') }).as_array().len == 0
	// Yüklenen iki daire yeniden çarpışsın: birbirine doğru it.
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
	assert again, 'handler yüklenen varlıklarda çalışmadı'
	s2.close()
}
