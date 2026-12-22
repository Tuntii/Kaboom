module editor

import ecs
import os
import protocol
import sim
import time
import ui

// Script panel tests (M6c Task 5): real Server + Context, synthetic mouse frames (no GL).

const sp_good = '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.5\n}\n'
const sp_good2 = '@event on_tick(e) with Body, Sprite {\n e.Sprite.g = 0.75\n}\n'
const sp_typo = '@event on_tick(e) with Body, Sprit {\n e.Sprite.g = 1\n}\n'
const sp_spin = '@event on_tick(e) with Body {\n for true {\n }\n}\n'

fn sp_path(tag string) string {
	return os.join_path(os.temp_dir(), 'vcore_sp_${tag}_${os.getpid()}.vs').replace('\\', '/')
}

fn sp_put(path string, src string) {
	os.write_file(path, src) or { panic(err) }
}

fn sp_load(mut srv protocol.Server, name string, path string) string {
	return srv.handle('{"jsonrpc":"2.0","id":1,"method":"script.load","params":{"name":"${name}","path":"${path}"}}') or {
		panic('no response')
	}
}

fn sp_list(mut srv protocol.Server) string {
	// The response lives in the request arena: the next request overwrites it, so it is copied.
	return (srv.handle('{"jsonrpc":"2.0","id":2,"method":"script.list"}') or { panic('no response') }).clone()
}

fn sp_rpc(mut srv protocol.Server, method string, params string) {
	_ = srv.handle('{"jsonrpc":"2.0","id":3,"method":"${method}","params":${params}}') or {
		panic('no response')
	}
}

fn sp_server() protocol.Server {
	return protocol.Server.new(sim.Config{ capacity: 64, queue_capacity: 64, record_capacity: 1024 }) or {
		panic(err)
	}
}

fn sp_frame(mut c ui.Context, mut e Editor, mut srv protocol.Server, inp ui.Input) {
	c.begin(inp, 1440, 900, 1.0)
	e.frame(mut c, mut srv)
	c.end()
}

fn sp_mouse(x f32, y f32, down bool, pressed bool, released bool) ui.Input {
	mut inp := ui.Input{
		mouse_x: x
		mouse_y: y
	}
	inp.down[0] = down
	inp.pressed[0] = pressed
	inp.released[0] = released
	return inp
}

// Hover, press, release (three frames).
fn sp_click(mut c ui.Context, mut e Editor, mut srv protocol.Server, r ui.Rect) {
	x := r.x + r.w / 2
	y := r.y + r.h / 2
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, false, false, false))
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, true, true, false))
	sp_frame(mut c, mut e, mut srv, sp_mouse(x, y, false, false, true))
}

fn sp_set_letter(mut e Editor, i int, ch u8) {
	e.hier.letters[i] = ch
}

fn sp_letter(e &Editor, i int) u8 {
	return e.hier.letters[i]
}

fn sp_idle(mut c ui.Context, mut e Editor, mut srv protocol.Server, n int, t0 f64) {
	for k in 0 .. n {
		sp_frame(mut c, mut e, mut srv, ui.Input{ mouse_x: -1, mouse_y: -1, time_ms: t0 + f64(k) * 16 })
	}
}

fn test_panel_lists_scripts() {
	mut srv := sp_server()
	p := sp_path('list')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_count() == 1
	assert e.script_name(0) == 'rule'
	assert e.script_handlers(0) == 1
	assert e.script_status(0) == 'ok'
	r := e.script_row_rect('rule') or { panic('no row') }
	assert r.w > 100 && r.h > 20
	rr := e.script_reload_rect('rule') or { panic('no reload') }
	dr := e.script_remove_rect('rule') or { panic('no unload') }
	assert rr.w > 0 && dr.w > 0 && rr.x < dr.x
	// The buttons are inside the row, and the row is in the left column (x < 240).
	assert rr.x >= r.x && dr.x + dr.w <= r.x + r.w + 0.5
	assert r.x + r.w <= 241
	l := e.script_load_rect() or { panic('no load button') }
	assert l.w > 0
}

fn test_reload_button_sends_reload() {
	mut srv := sp_server()
	p := sp_path('reload')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	before := sp_list(mut srv)
	sp_put(p, sp_good2)
	sp_click(mut c, mut e, mut srv, e.script_reload_rect('rule') or { panic('no reload') })
	after := sp_list(mut srv)
	assert before != after
	assert e.note_text().contains('reloaded'), e.note_text()
	assert e.note_text().contains('rule')
}

fn test_remove_button_unloads() {
	mut srv := sp_server()
	p := sp_path('remove')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert srv.script_count() == 1
	sp_click(mut c, mut e, mut srv, e.script_remove_rect('rule') or { panic('no unload') })
	assert srv.script_count() == 0
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_count() == 0
	assert e.note_text().contains('unloaded')
}

fn test_compile_errors_shown() {
	mut srv := sp_server()
	p := sp_path('cerr')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'rule', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"rule"}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_status(0) == 'error'
	t := e.script_error_text(0)
	assert t.starts_with(os.file_name(p) + ':1:'), t
	assert t.contains('E_UNKNOWN_COMPONENT'), t
	assert e.script_error_text(1) == ''
	assert e.script_error_hint(0).len > 0
}

fn test_runtime_errors_shown() {
	mut srv := sp_server()
	p := sp_path('spin')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_spin)
	sp_load(mut srv, 'spin', p)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Body":{}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":12}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	n := e.script_runtime_count()
	assert n == 8, '${n}'
	assert e.script_runtime_text(0).contains('E_FUEL'), e.script_runtime_text(0)
	assert e.script_runtime_text(8) == ''
	// Newest on top: ticks decrease.
	t0 := e.script_runtime_text(0).all_before(' ').trim_left('t').int()
	t7 := e.script_runtime_text(7).all_before(' ').trim_left('t').int()
	assert t0 > t7, '${t0} ${t7}'
	// Not polled unless the tick changes; records do not pile up.
	sp_idle(mut c, mut e, mut srv, 2, 600)
	assert e.script_runtime_count() == 8
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() == t0
	// New ticks arrive by polling, but not before 500 ms has passed since the first poll (0 ms).
	sp_rpc(mut srv, 'sim.step', '{"n":2}')
	sp_idle(mut c, mut e, mut srv, 1, 100)
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() == t0, 'the 500 ms has not yet elapsed'
	sp_idle(mut c, mut e, mut srv, 1, 700)
	assert e.script_runtime_text(0).all_before(' ').trim_left('t').int() > t0
	assert e.script_runtime_count() == 8
}

fn test_load_via_prompt() {
	mut srv := sp_server()
	p := sp_path('prompt')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	sp_click(mut c, mut e, mut srv, e.script_load_rect() or { panic('no load button') })
	assert e.file_field == .script_load
	assert e.field.str() == ''
	e.field.set(p)
	e.field_commit(mut srv)
	assert e.file_field == .idle
	assert srv.script_count() == 1
	stem := os.file_name(p).all_before_last('.')
	assert srv.script_info_at(0).name == stem
	assert e.note_text().contains('loaded')
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_name(0) == stem
}

fn test_layout_gen_resets_inspector_errors() {
	mut srv := sp_server()
	p := sp_path('layout')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	e.ins.group_comp = 5
	assert e.ins.errs[0].used
	// Badge letters left over from the old registry.
	sp_set_letter(mut e, 0, `?`)
	gen := srv.layout_generation()
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_rpc(mut srv, 'script.reload', '{"name":"hp"}')
	assert srv.layout_generation() == gen + 1
	sp_idle(mut c, mut e, mut srv, 2, 100)
	for k in 0 .. ins_err_slots {
		assert !e.ins.errs[k].used
	}
	assert e.ins.group_comp == 0
	assert sp_letter(&e, 0) == `T`
	// Not reset again with the same counter.
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.ins.errs[0].used
}

// The runtime error ring belongs to each script: the noisy script does not erase the error of an unselected one.
fn test_runtime_errors_per_selected_script() {
	mut srv := sp_server()
	pa := sp_path('noisy')
	pb := sp_path('quiet')
	defer {
		srv.close()
		os.rm(pa) or {}
		os.rm(pb) or {}
	}
	sp_put(pa, sp_spin)
	sp_put(pb, '@event on_tick(e) with Sprite {\n for true {\n }\n}\n')
	sp_load(mut srv, 'noisy', pa)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Body":{}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":12}')
	sp_load(mut srv, 'quiet', pb)
	sp_rpc(mut srv, 'entity.spawn', '{"components":{"Sprite":{"size":1}}}')
	sp_rpc(mut srv, 'sim.step', '{"n":1}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_selected() == 'noisy'
	assert e.script_runtime_count() == 8
	// quiet is selected: its single error is visible despite the noisy script's 13 errors.
	sp_click(mut c, mut e, mut srv, e.script_row_rect('quiet') or { panic('no row') })
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_selected() == 'quiet'
	assert e.script_runtime_count() == 1, '${e.script_runtime_count()}'
	assert e.script_runtime_text(0).contains('E_FUEL')
	// Back to it: noisy fills up again.
	sp_click(mut c, mut e, mut srv, e.script_row_rect('noisy') or { panic('no row') })
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.script_runtime_count() == 8
}

fn sp_load_inline(mut srv protocol.Server, name string) {
	sp_rpc(mut srv, 'script.load', '{"name":"${name}","source":"@event on_tick(e) with Body {\\n}\\n"}')
}

// Many scripts: the row block scrolls in its own box; the last row can be reached and clicked; the error area stays.
fn test_many_scripts_rows_scroll_and_click() {
	mut srv := sp_server()
	p := sp_path('many')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'bad', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"bad"}')
	for i in 0 .. 11 {
		sp_load_inline(mut srv, 's${i}')
	}
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_selected() == 'bad'
	assert e.script_error_text(0) != '', 'the error area is visible regardless of the row count'
	errs_r := c.last_rect('script_errs') or { panic('no error area') }
	assert errs_r.h >= 2 * atl.line_height(.caption), 'error area at least two lines: ${errs_r.h}'
	panel_top := (e.script_load_rect() or { panic('no load button') }).y
	panel_bottom := panel_top + e.sp.h
	first := e.script_row_rect('bad') or { panic('no row') }
	// The last row is outside the panel at the start (clipped); it comes in with the wheel.
	last0 := e.script_row_rect('s10') or { panic('no row') }
	assert last0.y + last0.h > panel_bottom
	mut inp := ui.Input{
		mouse_x: first.x + first.w / 2
		mouse_y: first.y + first.h / 2
	}
	inp.wheel_y = -10
	sp_frame(mut c, mut e, mut srv, inp)
	sp_idle(mut c, mut e, mut srv, 2, 100)
	last := e.script_row_rect('s10') or { panic('no row') }
	assert last.y + last.h <= panel_bottom + 0.5, '${last.y + last.h} > ${panel_bottom}'
	assert last.y >= panel_top
	sp_click(mut c, mut e, mut srv, last)
	assert e.script_selected() == 's10'
}

// A very long file name fills the error line buffer: the frame is still drawn when its segments are invalid, and the text is kept.
fn test_long_file_label_does_not_break_error_row() {
	mut srv := sp_server()
	long := 'a'.repeat(150)
	p := os.join_path(os.temp_dir(), '${long}_${os.getpid()}.vs').replace('\\', '/')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, sp_good)
	sp_load(mut srv, 'lng', p)
	sp_put(p, sp_typo)
	sp_rpc(mut srv, 'script.reload', '{"name":"lng"}')
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	t := e.script_error_text(0)
	assert t.starts_with('aaaa'), t
	assert t.len > 100
	assert e.sp.ce_b[0] <= t.len
	// The frame is sound: the node count is reasonable, no crash.
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert c.node_count() > 10
}

// The panel's "load" does not silently replace a script from another path with the same file name: the error is visible and nothing is sent.
fn test_load_same_stem_other_path_refused() {
	mut srv := sp_server()
	da := os.join_path(os.temp_dir(), 'vcore_sp_dira_${os.getpid()}').replace('\\', '/')
	db := os.join_path(os.temp_dir(), 'vcore_sp_dirb_${os.getpid()}').replace('\\', '/')
	os.mkdir_all(da) or { panic(err) }
	os.mkdir_all(db) or { panic(err) }
	pa := da + '/health.vs'
	pb := db + '/health.vs'
	defer {
		srv.close()
		os.rmdir_all(da) or {}
		os.rmdir_all(db) or {}
	}
	sp_put(pa, sp_good)
	sp_put(pb, sp_good2)
	sp_load(mut srv, 'health', pa)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	before := sp_list(mut srv)
	e.show_field(.script_load)
	e.field.set(pb)
	e.field_commit(mut srv)
	assert sp_list(mut srv) == before, 'script must not change'
	assert srv.script_info_at(0).path == pa
	assert e.flash_text().contains('health.vs'), e.flash_text()
	assert e.flash_text().contains('dirb') == false && e.flash_text().contains('dira'), e.flash_text()
	// The same file (with a backslash / different letter case) still counts as a reload.
	e.flash_len = 0
	sp_put(pa, sp_good2)
	e.field.set(pa.replace('/', '\\'))
	e.field_commit(mut srv)
	assert e.flash_text() == '', e.flash_text()
	assert sp_list(mut srv) != before
}

// When the panel's reload button migrates the component layout, Inspector field errors reset on the same frame (not
// even one stale frame).
fn test_panel_reload_resets_inspector_errors_same_frame() {
	mut srv := sp_server()
	p := sp_path('m7')
	defer {
		srv.close()
		os.rm(p) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	e.ins.set_range_err(ecs.EntityID(0), 0, 0, 'X', ecs.FieldSchema{})
	assert e.ins.errs[0].used
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	gen := srv.layout_generation()
	sp_click(mut c, mut e, mut srv, e.script_reload_rect('hp') or { panic('no reload') })
	assert srv.layout_generation() == gen + 1
	assert !e.ins.errs[0].used, 'must reset on the same frame after the migration'
}

// The watcher's rejected reload (recording in progress) is shown on the row; it is removed when the recording ends.
fn test_watcher_refusal_shown_in_panel() {
	mut srv := sp_server()
	p := sp_path('refuse')
	rec := sp_path('refuse_out')
	defer {
		srv.close()
		os.rm(p) or {}
		os.rm(rec) or {}
	}
	sp_put(p, '@component Health { hp f32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	sp_load(mut srv, 'hp', p)
	mut atl := ui.Atlas.build(1.0) or { panic(err) }
	mut c := ui.Context.new(&atl, 4096, 8192) or { panic(err) }
	mut e := Editor.new('')
	sp_idle(mut c, mut e, mut srv, 3, 0)
	assert e.script_refusal_text(0) == ''
	sp_rpc(mut srv, 'record.start', '{}')
	time.sleep(30 * time.millisecond)
	sp_put(p, '@component Health { hp f32\n armor i32 }\n@event on_tick(e) with Health {\n e.Health.hp = 1\n}\n')
	assert srv.poll_scripts(250_000_000) == 0
	assert srv.poll_scripts(500_000_000) == 1
	sp_idle(mut c, mut e, mut srv, 2, 100)
	assert e.script_refusal_text(0).contains('recording'), e.script_refusal_text(0)
	assert e.script_status(0) == 'ok'
	sp_rpc(mut srv, 'record.stop', '{"path":"${rec}"}')
	assert srv.poll_scripts(750_000_000) == 1
	sp_idle(mut c, mut e, mut srv, 2, 200)
	assert e.script_refusal_text(0) == ''
}
