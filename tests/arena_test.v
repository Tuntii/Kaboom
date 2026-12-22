module main

import os
import time
import protocol
import sim
import x.json2

// The arena game (examples/arena) driven in process, as an agent would: keys are written with component.set.

fn arena_path(file string) string {
	return os.join_path(@VMODROOT, 'examples', 'arena', file).replace('\\', '/')
}

fn rpc(mut s protocol.Server, method string, params string) map[string]json2.Any {
	line := '{"jsonrpc":"2.0","id":1,"method":"${method}","params":${params}}'
	out := s.handle(line) or { panic('no response: ${line}') }
	m := json2.decode[json2.Any](out) or { panic('response is not JSON: ${out}') }.as_map()
	return (m['result'] or { panic('${line}: ${out}') }).as_map()
}

fn load_script(mut s protocol.Server, path string) {
	r := rpc(mut s, 'script.load', '{"name":"arena","path":"${path}"}')
	assert (r['ok'] or { panic('') }).bool(), '${r}'
}

fn load_scene(mut s protocol.Server) {
	rpc(mut s, 'scene.load', '{"path":"${arena_path('scene.vscene')}"}')
}

// Scene first, then the script: the order of `vcore play`.
fn new_game(script string) protocol.Server {
	mut s := protocol.Server.new(sim.Config{
		capacity:        256
		queue_capacity:  1024
		record_capacity: 65536
	}) or { panic(err) }
	load_scene(mut s)
	load_script(mut s, script)
	return s
}

fn step(mut s protocol.Server, n int) {
	rpc(mut s, 'sim.step', '{"n":${n}}')
}

fn query(mut s protocol.Server, comp string) []u64 {
	r := rpc(mut s, 'query.entities', '{"with":["${comp}"]}')
	return (r['entities'] or { panic('') }).as_array().map(u64(it.f64()))
}

fn comp(mut s protocol.Server, e u64, name string) map[string]json2.Any {
	r := rpc(mut s, 'entity.get', '{"entity":${e}}')
	comps := (r['components'] or { panic('') }).as_map()
	return (comps[name] or { panic('no ${name}: ${comps}') }).as_map()
}

fn num(mut s protocol.Server, e u64, name string, field string) f64 {
	return (comp(mut s, e, name)[field] or { panic('no ${field}') }).f64()
}

fn flag(mut s protocol.Server, e u64, name string, field string) bool {
	return (comp(mut s, e, name)[field] or { panic('no ${field}') }).bool()
}

fn set(mut s protocol.Server, e u64, name string, field string, value string) {
	rpc(mut s, 'component.set', '{"entity":${e},"component":"${name}","field":"${field}","value":${value}}')
}

fn player(mut s protocol.Server) u64 {
	return query(mut s, 'Player')[0]
}

fn game(mut s protocol.Server) u64 {
	return query(mut s, 'Game')[0]
}

// Enemies: everything that chases, except the template.
fn enemies(mut s protocol.Server) []u64 {
	proto := query(mut s, 'Proto')
	return query(mut s, 'Chase').filter(it !in proto)
}

fn key(mut s protocol.Server, name string, down bool) {
	p := player(mut s)
	set(mut s, p, 'Input', name, '${down}')
}

fn records(mut s protocol.Server) []json2.Any {
	return (rpc(mut s, 'script.errors', '{}')['errors'] or { panic('') }).as_array()
}

fn hash(mut s protocol.Server) string {
	return (rpc(mut s, 'sim.state_hash', '{}')['hash'] or { panic('') }).str()
}

// Positive while a moves toward b.
fn closing(mut s protocol.Server, a u64, b u64) f64 {
	dx := num(mut s, b, 'Transform', 'x') - num(mut s, a, 'Transform', 'x')
	dy := num(mut s, b, 'Transform', 'y') - num(mut s, a, 'Transform', 'y')
	return dx * num(mut s, a, 'Body', 'vx') + dy * num(mut s, a, 'Body', 'vy')
}

fn test_arena_agent_drives_player() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	p := player(mut s)
	x0 := num(mut s, p, 'Transform', 'x')
	key(mut s, 'right', true)
	step(mut s, 240)
	assert num(mut s, p, 'Transform', 'x') - x0 >= 2
	list := enemies(mut s)
	assert list.len >= 2
	// They come after the player: a velocity that points at it (not just a distance, which the player changes too).
	assert list.any(closing(mut s, it, p) > 0)
	assert records(mut s).len == 0, '${records(mut s)}'
}

fn test_arena_diagonal_is_not_faster() {
	mut speeds := []f64{}
	for names in [['right'], ['right', 'up']] {
		mut s := new_game(arena_path('arena.vs'))
		for n in names {
			key(mut s, n, true)
		}
		step(mut s, 120)
		p := player(mut s)
		vx := num(mut s, p, 'Body', 'vx')
		vy := num(mut s, p, 'Body', 'vy')
		speeds << vx * vx + vy * vy
		s.close()
	}
	// About 8 m/s either way (twice an enemy).
	assert speeds[0] > 7.5 * 7.5 && speeds[0] < 8.5 * 8.5, '${speeds}'
	assert speeds[1] > 7.5 * 7.5 && speeds[1] < 8.5 * 8.5, '${speeds}'
}

fn play_sequence(mut s protocol.Server) string {
	key(mut s, 'right', true)
	step(mut s, 60)
	key(mut s, 'right', false)
	key(mut s, 'up', true)
	step(mut s, 60)
	key(mut s, 'up', false)
	step(mut s, 60)
	return hash(mut s)
}

fn test_arena_deterministic_with_same_inputs() {
	mut a := new_game(arena_path('arena.vs'))
	mut b := new_game(arena_path('arena.vs'))
	path := os.join_path(os.temp_dir(), 'vcore_arena_${os.getpid()}.vrec').replace('\\', '/')
	defer {
		a.close()
		b.close()
		os.rm(path) or {}
	}
	rpc(mut b, 'record.start', '{}')
	want := play_sequence(mut a)
	assert play_sequence(mut b) == want
	rpc(mut b, 'record.stop', '{"path":"${path}"}')
	replayed := rpc(mut b, 'replay.run', '{"path":"${path}"}')
	assert (replayed['hash'] or { panic('') }).str() == want
}

fn test_arena_game_over_and_restart() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	p := player(mut s)
	g := game(mut s)
	step(mut s, 3000)
	assert flag(mut s, g, 'Game', 'over')
	assert num(mut s, p, 'Health', 'hp') == 0
	logs := records(mut s)
	// The survived seconds, logged once.
	assert logs.len == 1, '${logs}'
	seconds := (logs[0].as_map()['value'] or { panic('${logs}') }).str().f64()
	println('standing still survives ${seconds:.1f} s')
	// The first seconds are survivable and standing still loses.
	assert seconds > 4 && seconds < 20
	bar := num(mut s, g, 'Sprite', 'size')
	step(mut s, 120)
	assert num(mut s, g, 'Sprite', 'size') == bar

	key(mut s, 'restart', true)
	step(mut s, 2)
	key(mut s, 'restart', false)
	assert !flag(mut s, g, 'Game', 'over')
	assert num(mut s, p, 'Health', 'hp') == 100
	assert num(mut s, p, 'Player', 'invuln') == 0
	for f in ['x', 'y'] {
		assert num(mut s, p, 'Transform', f) == 0
	}
	for f in ['vx', 'vy'] {
		assert num(mut s, p, 'Body', f) == 0
	}
	assert enemies(mut s).len == 0
	assert num(mut s, g, 'Game', 'alive') == 0
	assert num(mut s, g, 'Game', 'spawn_i') == 0
	assert num(mut s, g, 'Sprite', 'size') < 1
	// The second round starts its own clock and spawns on the same schedule.
	step(mut s, 92)
	assert enemies(mut s).len == 1
}

fn test_arena_held_restart_key() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	g := game(mut s)
	// Held while playing: nothing restarts.
	key(mut s, 'restart', true)
	step(mut s, 300)
	assert num(mut s, g, 'Game', 'started') == 0
	assert enemies(mut s).len >= 3
	// Held through the death: one restart, then a normal round with a matching counter.
	step(mut s, 2700)
	assert num(mut s, g, 'Game', 'started') > 0
	assert int(num(mut s, g, 'Game', 'alive')) == enemies(mut s).len
}

fn test_arena_restart_while_an_enemy_is_born() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	p := player(mut s)
	g := game(mut s)
	// Tick 90 queues the first clone; the next request applies it, so the copy is born but not yet set up.
	step(mut s, 91)
	set(mut s, g, 'Game', 'over', 'true')
	assert enemies(mut s).len == 0 && query(mut s, 'Proto').len == 2
	set(mut s, p, 'Input', 'restart', 'true')
	step(mut s, 3)
	assert !flag(mut s, g, 'Game', 'over')
	assert query(mut s, 'Chase').len == 1
	assert num(mut s, g, 'Game', 'alive') == 0
	assert num(mut s, g, 'Game', 'spawn_i') == 0
	assert records(mut s).len == 0
}

fn test_arena_scene_load_again_keeps_the_template() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	step(mut s, 100)
	load_scene(mut s)
	step(mut s, 200)
	g := game(mut s)
	proto := u64(num(mut s, g, 'Game', 'proto'))
	assert query(mut s, 'Proto') == [proto]
	assert enemies(mut s).len >= 2
	assert records(mut s).len == 0
}

fn test_arena_code_reload_keeps_state() {
	source := os.read_file(arena_path('arena.vs')) or { panic(err) }
	assert source.contains('speed := 4 ')
	path := os.join_path(os.temp_dir(), 'vcore_arena_${os.getpid()}.vs').replace('\\', '/')
	os.write_file(path, source) or { panic(err) }
	defer {
		os.rm(path) or {}
	}
	mut s := new_game(path)
	defer {
		s.close()
	}
	step(mut s, 300)
	before := query(mut s, 'Transform')
	rpc(mut s, 'record.start', '{}')
	os.write_file(path, source.replace('speed := 4 ', 'speed := 5 ')) or { panic(err) }
	r := rpc(mut s, 'script.reload', '{"name":"arena"}')
	assert (r['ok'] or { panic('') }).bool(), '${r}'
	assert query(mut s, 'Transform') == before
	assert (rpc(mut s, 'sim.state_hash', '{}')['tick'] or { panic('') }).f64() == 300
	step(mut s, 2)
	// Live enemies take the new value, not only the next ones.
	assert num(mut s, enemies(mut s)[0], 'Chase', 'speed') == 5
	assert records(mut s).len == 0
}

// A player that runs a square around the middle: the simplest way of not standing still.
fn run_square(mut s protocol.Server, max_ticks int) f64 {
	p := player(mut s)
	g := game(mut s)
	corners := [[9.0, 9.0], [-9.0, 9.0], [-9.0, -9.0], [9.0, -9.0]]
	mut next := 0
	for tick := 0; tick < max_ticks; tick += 6 {
		x := num(mut s, p, 'Transform', 'x')
		y := num(mut s, p, 'Transform', 'y')
		c := corners[next % 4]
		if (x - c[0]) * (x - c[0]) + (y - c[1]) * (y - c[1]) < 4 {
			next++
		}
		key(mut s, 'right', c[0] - x > 1)
		key(mut s, 'left', x - c[0] > 1)
		key(mut s, 'up', c[1] - y > 1)
		key(mut s, 'down', y - c[1] > 1)
		step(mut s, 6)
		if flag(mut s, g, 'Game', 'over') {
			return (records(mut s)[0].as_map()['value'] or { panic('') }).str().f64()
		}
	}
	return f64(max_ticks) / 120
}

fn test_arena_moving_survives_longer() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	seconds := run_square(mut s, 120 * 90)
	println('running a square survives ${seconds:.1f} s')
	assert seconds > 20
}

// Measurement only; the production numbers come from `bench/arena_scene.v --bench`.
fn test_arena_tick_cost_50_enemies() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	p := player(mut s)
	// The player is healed, or the game ends and stops spawning before there are 50.
	for _ in 0 .. 100 {
		set(mut s, p, 'Health', 'hp', '100')
		step(mut s, 60)
		if enemies(mut s).len == 50 {
			break
		}
	}
	assert enemies(mut s).len == 50
	mut ns := []u64{cap: 600}
	for i in 0 .. 600 {
		if i % 60 == 0 {
			set(mut s, p, 'Health', 'hp', '100')
		}
		t0 := time.sys_mono_now()
		step(mut s, 1)
		ns << time.sys_mono_now() - t0
	}
	ns.sort()
	mut sum := u64(0)
	for v in ns {
		sum += v
	}
	average := f64(sum) / ns.len / 1000000
	p99 := f64(ns[ns.len * 99 / 100]) / 1000000
	println('50 enemies: average ${average:.3f} ms, p99 ${p99:.3f} ms')
}

fn test_arena_key_to_motion_ticks() {
	mut s := new_game(arena_path('arena.vs'))
	defer {
		s.close()
	}
	step(mut s, 10)
	p := player(mut s)
	x0 := num(mut s, p, 'Transform', 'x')
	key(mut s, 'right', true)
	mut n := 0
	for n < 10 && num(mut s, p, 'Transform', 'x') == x0 {
		step(mut s, 1)
		n++
	}
	println('key to motion: ${n} ticks')
	assert n <= 3
}
