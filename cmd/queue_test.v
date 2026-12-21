module cmd

import ecs
import memory
import math
import os

fn bits(f f32) u64 {
	return u64(math.f32_bits(f))
}

fn f32_of(b u64) f32 {
	return math.f32_from_bits(u32(b))
}

// Test ortamı: dünya, kuyruk ve kayıt ayni bölgeden kurulur; çağıran bölgeyi serbest bırakır.
fn queue_env(queue_cap u32, rec_cap u32) (&u8, ecs.World, CommandQueue, Recorder, History) {
	reg := ecs.core_registry() or { panic('registry basarisiz') }
	region := memory.reserve(1 << 20) or { panic('reserve basarisiz') }
	mut a := memory.LinearArena.new(region, 1 << 20)
	w := ecs.World.new(mut a, &reg, 8) or { panic('World.new none') }
	q := CommandQueue.new(mut a, queue_cap) or { panic('CommandQueue.new none') }
	rec := Recorder.new(mut a, rec_cap) or { panic('Recorder.new none') }
	hist := History.new(mut a, &reg, 64, 16) or { panic('History.new none') }
	return region, w, q, rec, hist
}

// Flush dış komutları geçmişe yazar; script komutu yazmaz.
fn test_flush_captures_external_only() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	q.push(Command{ kind: .set_field, source: .script, entity: e, comp: 0, field: 0, value: bits(2.0) })
	q.push(Command{ kind: .set_field, source: .agent, entity: e, comp: 0, field: 0, value: bits(3.0) })
	assert q.flush(mut w, 0, mut rec, mut hist) == 2
	assert hist.undo_len() == 1
}

// Script komutu commit_capture'a da girmez: geçmişte hazır bekleyen yakalama script sonucuyla işlenmemeli.
fn test_flush_script_skips_commit_capture() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	hist.capture_before(&w, Command{ kind: .set_field, source: .agent, entity: e, comp: 0, field: 0, value: bits(5.0) })
	q.push(Command{ kind: .set_field, source: .script, entity: e, comp: 0, field: 0, value: bits(2.0) })
	assert q.flush(mut w, 0, mut rec, mut hist) == 1
	assert hist.undo_len() == 0
}

fn test_flush_applies_by_source_class_then_push_order() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	q.push(Command{ kind: .set_field, source: .agent, entity: e, comp: 0, field: 0, value: bits(3.0) })
	q.push(Command{ kind: .set_field, source: .script, entity: e, comp: 0, field: 0, value: bits(1.0) })
	q.push(Command{ kind: .set_field, source: .editor, entity: e, comp: 0, field: 0, value: bits(2.0) })
	assert q.flush(mut w, 0, mut rec, mut hist) == 3
	assert f32_of(w.get_field(e, 0, 0) or { panic('get') }) == 3.0 // agent en son uygulanır
	assert q.result(1).status == .ok
	assert q.result(0).status == .ok
	assert q.result(2).status == .ok
}

// Aynı sınıftaki komutlar push sırasıyla uygulanır: son push edilen kazanır.
fn test_flush_push_order_within_class() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	q.push(Command{ kind: .set_field, source: .editor, entity: e, comp: 0, field: 0, value: bits(5.0) })
	q.push(Command{ kind: .set_field, source: .editor, entity: e, comp: 0, field: 0, value: bits(6.0) })
	assert q.flush(mut w, 0, mut rec, mut hist) == 2
	assert f32_of(w.get_field(e, 0, 0) or { panic('get') }) == 6.0
}

fn test_flush_records_ok_only_with_spawn_id() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	rec.start([]u8{}, 0)
	q.push(Command{ kind: .spawn, source: .agent })
	q.push(Command{ kind: .despawn, source: .agent, entity: ecs.make_entity(99, 0) }) // dead_entity
	assert q.flush(mut w, 7, mut rec, mut hist) == 1
	assert rec.len() == 1
	spawned := q.result(0).entity
	assert q.result(1).status == .dead_entity
	path := os.join_path(os.temp_dir(), 'vcore_cmd_flush_ids.vcrc')
	defer {
		os.rm(path) or {}
	}
	rec.save(path, 8, 7) or { panic(err) }
	got := load_recording(path) or { panic(err) }
	assert got.entries.len == 1
	assert got.entries[0].tick == 7
	assert got.entries[0].cmd.kind == .spawn
	assert got.entries[0].cmd.entity == spawned
	assert !spawned.is_null()
}

// Flush iki kez çağrılırsa komutlar yeniden uygulanmaz.
fn test_flush_twice_applies_once() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	q.push(Command{ kind: .spawn, source: .script })
	assert q.flush(mut w, 0, mut rec, mut hist) == 1
	assert q.flush(mut w, 0, mut rec, mut hist) == 0
	assert w.alive_count() == 1
}

fn test_push_full_returns_false() {
	region, _, mut q, _, _ := queue_env(2, 8)
	defer {
		memory.release(region)
	}
	assert q.push(Command{ kind: .spawn, source: .agent }) == .ok
	assert q.push(Command{ kind: .spawn, source: .agent }) == .ok
	assert q.push(Command{ kind: .spawn, source: .agent }) == .full
	assert q.len() == 2
}

fn test_push_bad_source_is_distinct_from_full() {
	region, _, mut q, _, _ := queue_env(1, 8)
	defer {
		memory.release(region)
	}
	bad := unsafe { Source(7) }
	assert q.push(Command{ kind: .spawn, source: bad }) == .bad_source
	assert q.len() == 0
	assert q.push(Command{ kind: .spawn, source: .agent }) == .ok
	// Dolu kuyrukta da geçersiz kaynak bad_source kalır.
	assert q.push(Command{ kind: .spawn, source: bad }) == .bad_source
	assert q.push(Command{ kind: .spawn, source: .agent }) == .full
}

fn test_mark_and_truncate() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	q.push(Command{ kind: .spawn, source: .script })
	m := q.mark()
	assert m == 1
	q.push(Command{ kind: .spawn, source: .script })
	q.push(Command{ kind: .spawn, source: .script })
	assert q.len() == 3
	q.truncate(m)
	assert q.len() == 1
	q.truncate(5) // mark'tan büyük: değişmez
	assert q.len() == 1
	assert q.flush(mut w, 0, mut rec, mut hist) == 1
	// Flush'tan sonra mark yeni turun başıdır.
	assert q.mark() == 0
	assert q.len() == 0
}

// Kayıt script dahil uygulanan bütün komutları uygulama sırasıyla tutar (spec §9; replay betik çalıştırmaz).
fn test_flush_records_all_sources_in_applied_order() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	assert w.add_component(e, ecs.transform_id) == .ok
	rec.start([]u8{}, 0)
	q.push(Command{ kind: .set_field, source: .agent, entity: e, comp: 0, field: 0, value: bits(1.0) })
	q.push(Command{ kind: .set_field, source: .script, entity: e, comp: 0, field: 0, value: bits(2.0) })
	q.push(Command{ kind: .set_field, source: .editor, entity: e, comp: 0, field: 0, value: bits(3.0) })
	assert q.flush(mut w, 4, mut rec, mut hist) == 3
	assert rec.len() == 3
	path := os.join_path(os.temp_dir(), 'vcore_cmd_script_recorded.vcrc')
	defer {
		os.rm(path) or {}
	}
	rec.save(path, 8, 4) or { panic(err) }
	got := load_recording(path) or { panic(err) }
	assert got.entries.len == 3
	assert got.entries[0].cmd.source == .script
	assert got.entries[0].cmd.value == bits(2.0)
	assert got.entries[1].cmd.source == .editor
	assert got.entries[1].cmd.value == bits(3.0)
	assert got.entries[2].cmd.source == .agent
	assert got.entries[2].cmd.value == bits(1.0)
}

// Bariyerde reddedilen script komutu sayılır; reddedilen dış komut sayılmaz.
fn test_flush_counts_rejected_script_commands() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	e := w.spawn() or { panic('spawn') }
	q.push(Command{ kind: .despawn, source: .script, entity: e })
	q.push(Command{ kind: .set_field, source: .script, entity: e, comp: 0, field: 0, value: bits(2.0) })
	q.push(Command{ kind: .despawn, source: .agent, entity: e })
	assert q.flush(mut w, 0, mut rec, mut hist) == 1
	assert q.script_rejected() == 1
}

// Flush'tan sonraki ilk push kuyruğu ve sonuçları temizler.
fn test_push_after_flush_resets_queue() {
	region, mut w, mut q, mut rec, mut hist := queue_env(2, 8)
	defer {
		memory.release(region)
	}
	q.push(Command{ kind: .spawn, source: .agent })
	q.push(Command{ kind: .spawn, source: .agent })
	assert q.flush(mut w, 0, mut rec, mut hist) == 2
	assert q.push(Command{ kind: .spawn, source: .agent }) == .ok
	assert q.len() == 1
	assert q.flush(mut w, 1, mut rec, mut hist) == 1
	assert w.alive_count() == 3
}

// clone kaydı şablon kimliğini tutar (spawn gibi yeni kimlikle değiştirilmez); replay yeni kimliği yeniden üretir.
fn test_flush_records_clone_with_template_id() {
	region, mut w, mut q, mut rec, mut hist := queue_env(8, 8)
	defer {
		memory.release(region)
	}
	t := w.spawn()?
	w.add_component(t, ecs.transform_id)
	rec.start([]u8{}, 0)
	q.push(Command{ kind: .clone, source: .script, entity: t })
	q.push(Command{ kind: .clone, source: .script, entity: ecs.make_entity(99, 0) }) // ölü şablon
	assert q.flush(mut w, 3, mut rec, mut hist) == 1
	assert q.result(0).status == .ok && q.result(0).entity != t
	assert q.result(1).status == .dead_entity
	assert q.script_rejected() == 1
	assert rec.len() == 1
	path := os.join_path(os.temp_dir(), 'vcore_cmd_clone_rec.vcrc')
	defer {
		os.rm(path) or {}
	}
	rec.save(path, 8, 3) or { panic(err) }
	got := load_recording(path) or { panic(err) }
	assert got.entries[0].cmd.kind == .clone && got.entries[0].cmd.entity == t
}
