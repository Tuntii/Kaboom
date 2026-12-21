module cmd

import ecs
import memory

// Sabit kapasiteli komut kuyruğu. Komutlar kurulumda ayrılan bellekte tutulur; push ve flush tahsis yapmaz.
// Flush her kaynak sınıfını script, editor, agent sırasıyla tarar; sınıf içinde push sırası geçerlidir.
pub struct CommandQueue {
mut:
	cmds     &Command
	results  &ApplyResult
	capacity u32
	count    u32
	applied  bool
	// Bariyerde reddedilen script komutları (ör. despawn'dan sonra yazma), toplam.
	script_rejected u64
}

pub fn CommandQueue.new(mut parent memory.LinearArena, capacity u32) ?CommandQueue {
	m := parent.mark()
	cmds := parent.alloc_aligned(u64(capacity) * u64(sizeof(Command)), 8) or {
		parent.rewind(m)
		return none
	}
	results := parent.alloc_aligned(u64(capacity) * u64(sizeof(ApplyResult)), 8) or {
		parent.rewind(m)
		return none
	}
	return CommandQueue{
		cmds:     unsafe { &Command(cmds) }
		results:  unsafe { &ApplyResult(results) }
		capacity: capacity
	}
}

pub enum PushResult as u8 {
	ok
	full
	bad_source
}

// Flush'tan sonraki ilk push kuyruğu ve sonuçları temizler. Geçersiz kaynak .bad_source, dolu kuyruk .full döner.
pub fn (mut q CommandQueue) push(c Command) PushResult {
	if q.applied {
		q.count = 0
		q.applied = false
	}
	if u8(c.source) > u8(Source.agent) {
		return .bad_source
	}
	if q.count >= q.capacity {
		return .full
	}
	unsafe {
		q.cmds[q.count] = c
	}
	q.count++
	return .ok
}

// Atomik handler için: o anki uzunluk. Flush'tan sonra kuyruk sıfırlanmış sayılır.
pub fn (mut q CommandQueue) mark() u32 {
	if q.applied {
		q.count = 0
		q.applied = false
	}
	return q.count
}

// Kuyruğu mark anındaki uzunluğa geri alır; mark'tan büyükse hiçbir şey yapmaz.
pub fn (mut q CommandQueue) truncate(mark u32) {
	if mark < q.count {
		q.count = mark
	}
}

// Tüm kuyruğu kaynak sınıfı sırasıyla uygular; ok olanları kayda yazar. Bu kuyruk için ikinci çağrı 0 döner.
pub fn (mut q CommandQueue) flush(mut w ecs.World, tick u64, mut rec Recorder, mut hist History) u32 {
	if q.applied {
		return 0
	}
	mut ok := u32(0)
	for src in [Source.script, Source.editor, Source.agent]! {
		for i in 0 .. q.count {
			c := unsafe { q.cmds[i] }
			if c.source != src {
				continue
			}
			// Geçmiş ters bloğu uygulamadan önce hazırlar; script komutları geçmişe girmez.
			if c.source != .script {
				hist.capture_before(&w, c)
			}
			r := apply(mut w, c)
			if c.source != .script {
				hist.commit_capture(r)
			}
			unsafe {
				q.results[i] = r
			}
			if r.status == .ok {
				ok++
				// Script komutları da kaydedilir (spec §9): replay betik çalıştırmaz, bu yüzden bir kez uygulanır.
				mut rc := c
				if c.kind == .spawn {
					rc.entity = r.entity
				} else if c.kind == .clone {
					// entity şablon kalır; yeni id value'da tutulur, replay ayrışmayı bununla yakalar.
					rc.value = u64(r.entity)
				}
				rec.append(tick, rc)
			} else if c.source == .script {
				q.script_rejected++
			}
		}
	}
	q.applied = true
	return ok
}

pub fn (q &CommandQueue) script_rejected() u64 {
	return q.script_rejected
}

pub fn (q &CommandQueue) len() u32 {
	return q.count
}

// i'inci push edilen komut; aralık dışında sıfır değerli Command.
pub fn (q &CommandQueue) command(i u32) Command {
	if i >= q.count {
		return Command{}
	}
	return unsafe { q.cmds[i] }
}

// i'inci push edilen komutun sonucu; flush'tan önce ya da aralık dışında invalid_command döner.
pub fn (q &CommandQueue) result(i u32) ApplyResult {
	if !q.applied || i >= q.count {
		return ApplyResult{
			status: .invalid_command
			entity: ecs.null_entity
		}
	}
	return unsafe { q.results[i] }
}
