module protocol

import os
import winfile
import memory
import sim

// Responses are produced in the request arena and are not freed by the test. The request lines are fixed literals, so the
// loop itself leaves no trace on the V heap; the measured growth belongs to the protocol itself.
fn test_requests_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	spawn_line := '{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}'
	_ = s.handle(spawn_line) or { panic('no response') }
	get_line := '{"jsonrpc":"2.0","id":2,"method":"entity.get","params":{"entity":0}}'
	set_line := '{"jsonrpc":"2.0","id":3,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":1}}'
	step_line := '{"jsonrpc":"2.0","id":4,"method":"sim.step","params":{"n":1}}'
	schema_line := '{"jsonrpc":"2.0","id":5,"method":"schema.components"}'
	// Warm-up: the one-time allocations of the first requests (counter records, etc.) happen before measuring.
	for _ in 0 .. 10 {
		_ = s.handle(get_line) or { panic('no response') }
		_ = s.handle(set_line) or { panic('no response') }
		_ = s.handle(step_line) or { panic('no response') }
		_ = s.handle(schema_line) or { panic('no response') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(get_line) or { panic('no response') }
		_ = s.handle(set_line) or { panic('no response') }
		_ = s.handle(step_line) or { panic('no response') }
		_ = s.handle(schema_line) or { panic('no response') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'live allocation growth: ${growth}'
}

// Undo, redo, save and load must also leave no V heap allocation per request: M4c will call Ctrl+Z/Ctrl+S for hours.
fn test_history_and_scene_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	// A backslash escape is invalid in JSON text, so the path is written with forward slashes (Windows).
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_test.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('no response') }
	set_line := '{"jsonrpc":"2.0","id":2,"method":"component.set","params":{"entity":0,"component":"Transform","field":"x","value":3}}'
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	save_line := '{"jsonrpc":"2.0","id":5,"method":"scene.save","params":{"path":"${path}"}}'
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	// Scene file to be saved: loading rebuilds the entities in the file.
	first_save := s.handle(save_line) or { panic('no response') }
	// The measurement must cover the success path: an error response (e.g. an invalid JSON path) would make it wrong.
	assert first_save.contains('"result"'), 'scene.save failed: ${first_save}'
	// Warm-up: the one-time allocations of the first requests happen before measuring.
	for _ in 0 .. 10 {
		_ = s.handle(set_line) or { panic('no response') }
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
		_ = s.handle(save_line) or { panic('no response') }
		_ = s.handle(load_line) or { panic('no response') }
	}
	before_hist := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(set_line) or { panic('no response') }
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
	}
	growth_hist := memory.heap_live_count() - before_hist
	assert growth_hist <= 16, 'undo/redo live allocation growth: ${growth_hist}'
	before_save := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(save_line) or { panic('no response') }
	}
	growth_save := memory.heap_live_count() - before_save
	assert growth_save <= 16, 'scene.save live allocation growth: ${growth_save}'
	before_load := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(load_line) or { panic('no response') }
	}
	growth_load := memory.heap_live_count() - before_load
	assert growth_load <= 16, 'scene.load live allocation growth: ${growth_load}'
}

// The undo/redo loop for a Transform+Body spawn: each step copies a block array, and those arrays must not leak.
fn test_spawn_undo_redo_cycles_do_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('no response') }
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	for _ in 0 .. 10 {
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'spawn undo/redo live allocation growth: ${growth}'
}

// Three deletions in one editor group: undo produces three blocks and three matches; array capacities prevent the leak.
fn test_editor_group_undo_redo_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	for i in 0 .. 3 {
		_ = s.handle('{"jsonrpc":"2.0","id":${i + 1},"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Body":{"vx":2}}}}') or { panic('no response') }
	}
	s.history_begin_group()
	for i in 0 .. 3 {
		_ = s.handle_from('{"jsonrpc":"2.0","id":${i + 10},"method":"entity.despawn","params":{"entity":${i}}}', .editor) or { panic('no response') }
	}
	s.history_end_group()
	undo_line := '{"jsonrpc":"2.0","id":3,"method":"history.undo"}'
	redo_line := '{"jsonrpc":"2.0","id":4,"method":"history.redo"}'
	for _ in 0 .. 10 {
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(undo_line) or { panic('no response') }
		_ = s.handle(redo_line) or { panic('no response') }
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'editor group undo/redo live allocation growth: ${growth}'
}

// Reloading a v2 .vscene (script component schema) repeatedly must not grow live allocations: the temporary registry is released on every load.
fn test_v2_scene_load_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v2_test.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"component.define","params":{"name":"Health","fields":[{"name":"hp","type":"f32","min":0,"max":100,"unit":"hp"},{"name":"armor","type":"i32"},{"name":"alive","type":"bool"}]}}') or {
		panic('no response')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Transform":{"x":1.5},"Health":{"hp":3,"armor":-2,"alive":true}}}}') or {
		panic('no response')
	}
	save_line := '{"jsonrpc":"2.0","id":5,"method":"scene.save","params":{"path":"${path}"}}'
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	saved := s.handle(save_line) or { panic('no response') }
	assert saved.contains('"result"'), 'scene.save failed: ${saved}'
	for _ in 0 .. 10 {
		_ = s.handle(save_line) or { panic('no response') }
		_ = s.handle(load_line) or { panic('no response') }
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(save_line) or { panic('no response') }
		r := s.handle(load_line) or { panic('no response') }
		assert r.contains('"result"')
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'v2 scene.save/load live allocation growth: ${growth}'
}

// A v2 file that defines a new component and fails on the entity value: the temporary registry and the V heap strings must be released every time.
fn test_v2_failed_load_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v2_fail.vscene').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	os.write_file(path, '{"format":"vscene","version":2,"capacity":64,"components":[{"name":"X","fields":[{"name":"a","type":"i32","unit":"u","desc":"d"},{"name":"b","type":"f32","min":0,"max":1}]}],"entities":[{"components":{"X":{"a":"x"}}}]}') or {
		panic(err)
	}
	v1_path := os.join_path(os.temp_dir(), 'vcore_leak_scene_v1_fail.vscene').replace('\\', '/')
	defer {
		os.rm(v1_path) or {}
	}
	os.write_file(v1_path, '{"format":"vscene","version":1,"entities":[{"components":{"Transform":{"x":"a"}}}]}') or {
		panic(err)
	}
	// The error path's own allocations (IError boxing, ${} hints) also occur in the v1 error, so the v2 schema path must not add anything on top.
	growth_v1 := failed_load_growth(mut s, v1_path)
	growth_v2 := failed_load_growth(mut s, path)
	assert s.registry().count() == 6
	assert growth_v2 <= growth_v1 + 16, 'failed v2 scene.load live allocation growth: ${growth_v2} (v1 error: ${growth_v1})'
}

fn failed_load_growth(mut s Server, path string) i64 {
	load_line := '{"jsonrpc":"2.0","id":6,"method":"scene.load","params":{"path":"${path}"}}'
	for _ in 0 .. 10 {
		r := s.handle(load_line) or { panic('no response') }
		assert r.contains('"error"'), r
	}
	before := memory.heap_live_count()
	for _ in 0 .. 1000 {
		_ = s.handle(load_line) or { panic('no response') }
	}
	return i64(memory.heap_live_count()) - i64(before)
}

const leak_rl_v1 = "@component Health { hp f32 @[min: 0, max: 100] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"
const leak_rl_v2 = "@component Health { hp f32 @[min: 0, max: 100]\n armor i32 @[unit: 'ar'] }\n@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 1\n}\n"
const leak_rl_bad = '@event on_tick(e) with Nope {\n}\n'

// Written with winfile: os.write_file leaks 2 allocations on every call and would skew the measurement. The data is a temporary array (released).
fn leak_write(path string, src string) {
	data := src.bytes()
	winfile.write_file(path, data) or { panic(err) }
	unsafe { data.free() }
}

// script.reload: a layout migration and a compile error alternate 100 times (with a dependent script); live allocation must stay
// constant (including meta, old strings, chunks, the proposed registry and the compiler's scratch memory). File writes are done with winfile (os.write_file leaks on every call).
fn test_script_reload_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_reload_${os.getpid()}.vs').replace('\\', '/')
	defer {
		os.rm(path) or {}
	}
	leak_write(path, leak_rl_v1)
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"hp","path":"${path}"}}') or {
		panic('no response')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Health":{"hp":3}}}}') or {
		panic('no response')
	}
	// Dependent reader: it is recompiled and swapped in at every layout migration (this path is measured too).
	_ = s.handle('{"jsonrpc":"2.0","id":4,"method":"script.load","params":{"name":"rd","source":"@event on_tick(e) with Health {\n e.Health.hp = e.Health.hp + 0\n}\n"}}') or {
		panic('no response')
	}
	reload_line := '{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"hp"}}'
	srcs := [leak_rl_v2, leak_rl_bad, leak_rl_v1, leak_rl_bad]
	// Warm-up: the one-time allocations of the first loops (array capacities, etc.) happen before measuring.
	for i in 0 .. 12 {
		leak_write(path, srcs[i % 4])
		r := s.handle(reload_line) or { panic('no response') }
		assert r.contains('"result"'), r
	}
	before := memory.heap_live_count()
	for i in 0 .. 100 {
		leak_write(path, srcs[i % 4])
		r := s.handle(reload_line) or { panic('no response') }
		assert r.contains('"result"'), r
	}
	growth := memory.heap_live_count() - before
	assert s.layout_generation() >= 50
	assert growth <= 16, 'script.reload live allocation growth: ${growth}'
}

fn leak_watch_server(tag string) (Server, string) {
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	path := os.join_path(os.temp_dir(), 'vcore_leak_watch_${tag}_${os.getpid()}.vs').replace('\\', '/')
	leak_write(path, leak_rl_v1)
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"hp","path":"${path}"}}') or {
		panic('no response')
	}
	return s, path
}

// Unchanged file: 500 idle polls must not grow live allocations.
fn test_poll_scripts_idle_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('idle')
	defer {
		s.close()
		os.rm(path) or {}
	}
	mut now := i64(0)
	for _ in 0 .. 10 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	before := memory.heap_live_count()
	for _ in 0 .. 500 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	growth := memory.heap_live_count() - before
	assert growth <= 0, 'idle poll live allocation growth: ${growth}'
}

// A compile error on every save: 50 attempts (each takes one observing poll and one attempting poll) must not grow by more than 16.
fn test_poll_scripts_compile_error_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('err')
	defer {
		s.close()
		os.rm(path) or {}
	}
	bad := [leak_rl_bad, leak_rl_bad + '\n']
	mut now := i64(0)
	mut tried := 0
	// Consecutive writes differ in size: the stamp changes on every save.
	mut before := i64(0)
	for i in 0 .. 60 {
		if i == 10 {
			before = memory.heap_live_count()
			tried = 0
		}
		leak_write(path, bad[i % 2])
		now += 250_000_000
		tried += s.poll_scripts(now)
		now += 250_000_000
		tried += s.poll_scripts(now)
	}
	growth := memory.heap_live_count() - before
	assert tried == 50
	assert growth <= 16, 'erroneous save poll live allocation growth: ${growth}'
}

fn leak_growth_check(label string, before i64) {
	growth := memory.heap_live_count() - before
	assert growth <= 16, '${label} live allocation growth: ${growth}'
}

// Successful poll loads (meta_path copy, source, arena reset): 60 loops.
fn test_poll_scripts_successful_reload_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('ok')
	defer {
		s.close()
		os.rm(path) or {}
	}
	srcs := [leak_rl_v1 + '\n', leak_rl_v1]
	mut now := i64(0)
	mut tried := 0
	mut before := i64(0)
	for i in 0 .. 70 {
		if i == 10 {
			before = memory.heap_live_count()
			tried = 0
		}
		leak_write(path, srcs[i % 2])
		now += 250_000_000
		tried += s.poll_scripts(now)
		now += 250_000_000
		tried += s.poll_scripts(now)
	}
	assert tried == 60
	leak_growth_check('successful poll load', before)
}

// A layout change rejected with 1017 and retried on every poll: 50 attempts.
fn test_poll_scripts_busy_retry_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('busy')
	defer {
		s.close()
		os.rm(path) or {}
	}
	leak_write(path, leak_rl_v2)
	s.history_begin_group()
	mut now := i64(250_000_000)
	assert s.poll_scripts(now) == 0
	mut before := i64(0)
	for i in 0 .. 60 {
		if i == 10 {
			before = memory.heap_live_count()
		}
		now += 250_000_000
		assert s.poll_scripts(now) == 1
	}
	leak_growth_check('1017 retry', before)
	s.history_end_group()
}

// Locks the file against reads (no sharing): the stamp can be read, the content cannot. The return value is a handle to fclose.
#include <stdio.h>
#include <share.h>

fn C._wfsopen(&u16, &u16, int) voidptr
fn C.fclose(voidptr) int

fn leak_lock_file(path string) voidptr {
	f := C._wfsopen(path.to_wide(), 'r'.to_wide(), 0x10)
	assert f != unsafe { nil }
	return f
}

// An existing but unreadable file (locked against reads): the read-error box is released and the retry ends.
fn test_poll_scripts_unreadable_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('unread')
	leak_write(path, leak_rl_v1 + "\n")
	lk := leak_lock_file(path)
	defer {
		C.fclose(lk)
		s.close()
		os.rm(path) or {}
	}
	mut now := i64(0)
	for _ in 0 .. 3 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	before := memory.heap_live_count()
	for _ in 0 .. 60 {
		now += 250_000_000
		assert s.poll_scripts(now) == 0
	}
	leak_growth_check('unreadable file poll', before)
}

// A dependent script cannot survive the layout change: the rejected path (dep_errs, set_compile_errors) and the successful path alternate.
fn test_script_reload_dependent_failure_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s, path := leak_watch_server('dep')
	defer {
		s.close()
		os.rm(path) or {}
	}
	leak_write(path, leak_rl_v2)
	reload_line := '{"jsonrpc":"2.0","id":3,"method":"script.reload","params":{"name":"hp"}}'
	r0 := s.handle(reload_line) or { panic('no response') }
	assert r0.contains('"ok":true'), r0
	_ = s.handle('{"jsonrpc":"2.0","id":4,"method":"script.load","params":{"name":"ar","source":"@event on_tick(e) with Health {\n e.Health.armor = 1\n}\n"}}') or {
		panic('no response')
	}
	srcs := [leak_rl_v1, leak_rl_v2]
	mut before := i64(0)
	for i in 0 .. 70 {
		if i == 10 {
			before = memory.heap_live_count()
		}
		leak_write(path, srcs[i % 2])
		r := s.handle(reload_line) or { panic('no response') }
		assert r.contains('"result"'), r
		// v1 removes the armor field: the dependent script cannot compile, so the reload is rejected; v2 is accepted.
		assert r.contains('"ok":false') == (i % 2 == 0), r
	}
	leak_growth_check('dependent script rejection', before)
}

// Polling while running: a script that errors on every tick, with 100 script.errors polls, must not grow live allocations.
fn test_script_errors_polling_does_not_grow_live_heap() {
	if !memory.heap_tracking_enabled() {
		eprintln('skipped: -d track_heap is not set; leak test did not run')
		return
	}
	mut s := Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
	defer {
		s.close()
	}
	_ = s.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"spin","source":"@event on_tick(e) with Body {\n for true {\n }\n}\n"}}') or {
		panic('no response')
	}
	_ = s.handle('{"jsonrpc":"2.0","id":2,"method":"entity.spawn","params":{"components":{"Body":{}}}}') or {
		panic('no response')
	}
	step_line := '{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":1}}'
	poll_line := '{"jsonrpc":"2.0","id":4,"method":"script.errors","params":{"since_tick":0}}'
	for _ in 0 .. 20 {
		_ = s.handle(step_line) or { panic('no response') }
		r := s.handle(poll_line) or { panic('no response') }
		assert r.contains('E_FUEL'), r
	}
	before := memory.heap_live_count()
	for _ in 0 .. 100 {
		_ = s.handle(step_line) or { panic('no response') }
		r := s.handle(poll_line) or { panic('no response') }
		assert r.contains('E_FUEL'), r
	}
	growth := memory.heap_live_count() - before
	assert growth <= 16, 'script.errors poll live allocation growth: ${growth}'
}
