module main

import os
import time
import protocol
import sim
import x.json2

// Arena scene: `v -gc none run bench/arena_scene.v examples/arena/scene.vscene`.
// The components come from examples/arena/arena.vs, so the script is loaded first and the entities are built through
// the protocol, as an agent would.
// With --bench nothing is written: `v -prod -gc none run bench/arena_scene.v --bench` times ticks with 50 enemies.
const half = 15.0 // the arena is 30 x 30 m around (0, 0); the walls are 1 m thick, outside it

fn call(mut s protocol.Server, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":1,"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	m := json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
	return (m['result'] or { panic('${line}: ${out}') }).as_map()
}

fn add_entity(mut s protocol.Server, components string) u64 {
	r := call(mut s, 'entity.spawn', '{"components":{${components}}}')
	return u64((r['entity'] or { panic('no entity') }).f64())
}

fn set(mut s protocol.Server, e u64, comp string, field string, value u64) {
	call(mut s, 'component.set', '{"entity":${e},"component":"${comp}","field":"${field}","value":${value}}')
}

fn sprite(size f64, h f64, r f64, g f64, b f64, shape int) string {
	return '"Sprite":{"size":${size},"h":${h},"r":${r},"g":${g},"b":${b},"shape":${shape}}'
}

fn repo_path(rel string) string {
	return os.join_path(@VMODROOT, rel).replace('\\', '/')
}

fn write_scene(mut s protocol.Server, path string) {
	loaded := call(mut s, 'script.load', '{"name":"arena","path":"${repo_path('examples/arena/arena.vs')}"}')
	if !(loaded['ok'] or { panic('no ok') }).bool() {
		panic('arena.vs does not compile: ${loaded}')
	}
	s.ensure_input() or { panic(err) }

	// Walls: bottom, top, left, right.
	c := half + 0.5
	for w in [[0.0, -c, half + 1, 0.5], [0.0, c, half + 1, 0.5], [-c, 0.0, 0.5, half], [c, 0.0, 0.5, half]] {
		add_entity(mut s, '"Transform":{"x":${w[0]},"y":${w[1]}},"Wall":{"hx":${w[2]},"hy":${w[3]}},' +
			sprite(2 * w[2], 2 * w[3], 0.45, 0.47, 0.52, 0))
	}
	player := add_entity(mut s, '"Transform":{},"Body":{},"Dynamics":{"damping":4},"Collider":{"radius":0.5},' +
		'"Player":{},"Health":{"hp":100},"Input":{},' + sprite(1, 0, 1, 1, 1, 1))
	// The template waits outside the arena, invisible.
	proto := add_entity(mut s, '"Transform":{"x":100},"Body":{},"Dynamics":{"damping":2},"Collider":{"radius":0.45},' +
		'"Chase":{"speed":4},"Proto":{"on":true},' + sprite(0, 0, 0.95, 0.65, 0.25, 1))
	// The game entity is the score bar on the top wall. It comes after the walls, so it is drawn over them.
	game := add_entity(mut s, '"Transform":{"y":${c}},"Game":{"next_spawn":90},' + sprite(0.3, 0.4, 0.4, 0.85, 0.55, 0))
	set(mut s, player, 'Player', 'game', game)
	set(mut s, proto, 'Chase', 'target', player)
	set(mut s, proto, 'Proto', 'game', game)
	set(mut s, game, 'Game', 'proto', proto)
	set(mut s, game, 'Game', 'player', player)

	os.mkdir_all(os.dir(path)) or { panic(err) }
	call(mut s, 'scene.save', '{"path":"${os.abs_path(path).replace('\\', '/')}"}')
	println('scene written: ${path}')
}

fn enemy_count(mut s protocol.Server) int {
	// The template chases too.
	return int((call(mut s, 'query.entities', '{"with":["Chase"]}')['count'] or { panic('') }).f64()) - 1
}

// Times 600 single-step requests with all 50 enemies alive. The player is healed between them (not timed), because
// a finished game stops spawning.
fn bench(mut s protocol.Server) {
	call(mut s, 'scene.load', '{"path":"${repo_path('examples/arena/scene.vscene')}"}')
	call(mut s, 'script.load', '{"name":"arena","path":"${repo_path('examples/arena/arena.vs')}"}')
	found := call(mut s, 'query.entities', '{"with":["Player"]}')
	player := u64((found['entities'] or { panic('') }).as_array()[0].f64())
	for i := 0; enemy_count(mut s) < 50; i++ {
		if i == 100 {
			panic('50 enemies never appeared')
		}
		set(mut s, player, 'Health', 'hp', 100)
		call(mut s, 'sim.step', '{"n":60}')
	}
	mut ns := []u64{cap: 600}
	for i in 0 .. 600 {
		if i % 60 == 0 {
			set(mut s, player, 'Health', 'hp', 100)
		}
		t0 := time.sys_mono_now()
		call(mut s, 'sim.step', '{"n":1}')
		ns << time.sys_mono_now() - t0
	}
	ns.sort()
	mut sum := u64(0)
	for v in ns {
		sum += v
	}
	average := f64(sum) / ns.len / 1000000
	p99 := f64(ns[ns.len * 99 / 100]) / 1000000
	println('arena, ${enemy_count(mut s)} enemies, ${ns.len} ticks: average ${average:.3f} ms, p99 ${p99:.3f} ms')
}

fn main() {
	if os.args.len != 2 {
		eprintln('usage: arena_scene <path.vscene> | --bench')
		exit(2)
	}
	mut s := protocol.Server.new(sim.Config{
		capacity:        256
		queue_capacity:  1024
		record_capacity: 1
	}) or { panic(err) }
	defer {
		s.close()
	}
	if os.args[1] == '--bench' {
		bench(mut s)
	} else {
		write_scene(mut s, os.args[1])
	}
}
