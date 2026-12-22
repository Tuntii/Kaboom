module cmd

import ecs
import memory

// Fixed-capacity command queue. Commands are held in memory allocated at setup; push and flush do not allocate.
// Flush scans each source class in the order script, editor, agent; within a class, push order applies.
pub struct CommandQueue {
mut:
	cmds     &Command
	results  &ApplyResult
	capacity u32
	count    u32
	applied  bool
	// Total script commands rejected at the barrier (e.g. a write after despawn).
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

// The first push after a flush clears the queue and its results. An invalid source returns .bad_source, a full queue
// returns .full.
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

// For atomic handlers: the current length. After a flush the queue counts as reset.
pub fn (mut q CommandQueue) mark() u32 {
	if q.applied {
		q.count = 0
		q.applied = false
	}
	return q.count
}

// Rolls the queue back to its length at the mark; does nothing if the mark is not below the current length.
pub fn (mut q CommandQueue) truncate(mark u32) {
	if mark < q.count {
		q.count = mark
	}
}

// Applies the whole queue in source-class order; records the ones that succeeded. A second call for this queue returns
// 0.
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
			// Prepares the history inverse block before applying; script commands do not enter history.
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
				// Script commands are recorded too (spec §9): replay does not run scripts, so they are applied once.
				mut rc := c
				if c.kind == .spawn {
					rc.entity = r.entity
				} else if c.kind == .clone {
					// The entity stays the template; the new id is kept in value, and replay catches divergence with it.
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

// The i-th pushed command; a zero-valued Command outside the range.
pub fn (q &CommandQueue) command(i u32) Command {
	if i >= q.count {
		return Command{}
	}
	return unsafe { q.cmds[i] }
}

// The result of the i-th pushed command; before flush or outside the range it returns invalid_command.
pub fn (q &CommandQueue) result(i u32) ApplyResult {
	if !q.applied || i >= q.count {
		return ApplyResult{
			status: .invalid_command
			entity: ecs.null_entity
		}
	}
	return unsafe { q.results[i] }
}
