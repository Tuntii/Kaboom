module main

import os
import x.json2
import math
import sim

// Agent scenario: the vcore headless binary is built, the scenario is fed from stdin, and responses are checked by id.

// Quote the path; wrapping the whole command in extra quotes breaks it in Windows cmd.exe.
fn run_cmd(exe string, args string) os.Result {
	return os.execute('"${exe}" ${args}')
}

fn test_agent_scenario_over_stdio() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m2_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output

	scenario := os.join_path(@VMODROOT, 'tests', 'scenarios', 'm2_agent.jsonl')
	old_wd := os.getwd()
	os.chdir(tmp) or { panic(err) }
	defer {
		os.chdir(old_wd) or {}
	}

	run := run_cmd(exe, 'headless < "${scenario}"')
	assert run.exit_code == 0, run.output

	mut by_id := map[int]map[string]json2.Any{}
	for line in run.output.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		m := json2.decode[json2.Any](line) or { panic('invalid JSON response: ${line}') }
		obj := m.as_map()
		id := (obj['id'] or { panic('no id: ${line}') }).int()
		by_id[id] = obj.clone()
	}
	assert by_id.len == 15, 'expected 15 responses, got ${by_id.len}: ${run.output}'

	// Spawn ids in order: 0, 1, 2.
	assert by_id[3]['result'] or { panic('no spawn 3 result') }.as_map()['entity'] or { panic('') }.int() == 0
	assert by_id[4]['result'] or { panic('') }.as_map()['entity'] or { panic('') }.int() == 1
	assert by_id[5]['result'] or { panic('') }.as_map()['entity'] or { panic('') }.int() == 2

	// Step 1000 ticks: x = 1000*dt, y = 500*dt (f32 dt, compared as f64).
	dt := f64(sim.dt)
	e0 := by_id[7]['result'] or { panic('no entity.get result') }.as_map()
	comps := e0['components'] or { panic('no components') }.as_map()
	tr := comps['Transform'] or { panic('no Transform') }.as_map()
	x := tr['x'] or { panic('no x') }.f64()
	y := tr['y'] or { panic('no y') }.f64()
	assert math.abs(x - 1000.0 * dt) < 1e-3, 'x=${x} expected ${1000.0 * dt}'
	assert math.abs(y - 500.0 * dt) < 1e-3, 'y=${y} expected ${500.0 * dt}'

	assert ids_of(by_id[8]) == [0, 2], 'query Body: ${ids_of(by_id[8])}'
	assert ids_of(by_id[10]) == [0, 1], 'query Transform: ${ids_of(by_id[10])}'

	err := by_id[11]['error'] or { panic('component.set should return an error') }.as_map()
	assert err['code'] or { panic('') }.int() == 1001

	h :=
		by_id[12]['result'] or { panic('no state_hash result') }.as_map()['hash'] or { panic('') }.str()
	assert by_id[13]['result'] or { panic('') }.as_map()['hash'] or { panic('') }.str() == h
	assert by_id[14]['result'] or { panic('') }.as_map()['hash'] or { panic('') }.str() == h
	assert by_id[15]['result'] or { panic('') }.as_map()['hash'] or { panic('') }.str() == h

	replay_end := by_id[14]['result'] or { panic('') }.as_map()['end_tick'] or { panic('') }.int()
	assert replay_end == 1000, 'end_tick=${replay_end}'
}

fn test_unknown_mode_exits_with_usage_code() {
	tmp := os.join_path(os.temp_dir(), 'vcore_m2_usage_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	exe := os.join_path(tmp, 'vcore.exe')
	build := os.execute('"${@VEXE}" -gc none -o "${exe}" "${@VMODROOT}/cmd_main"')
	assert build.exit_code == 0, build.output
	assert run_cmd(exe, 'nope').exit_code == 2
	assert run_cmd(exe, 'headless --capacity 0').exit_code == 2
	assert run_cmd(exe, 'headless --capacity x').exit_code == 2
}

fn ids_of(obj map[string]json2.Any) []int {
	arr := (obj['result'] or { panic('no result') }).as_map()['entities'] or {
		panic('no entities')
	}.as_array()
	mut out := []int{}
	for v in arr {
		out << v.int()
	}
	return out
}
