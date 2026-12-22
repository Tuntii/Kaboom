module protocol

import cmd
import ecs

// Undo/redo execution and the editor group API. A stack group is copied with its inverse blocks;
// the commands are applied one by one in the queue (each with its own flush).

// Old and new id of an entity reborn through spawn.
struct IdPair {
	old ecs.EntityID
	new ecs.EntityID
}

pub fn (mut s Server) history_undo() !Val {
	return s.history_run(true)
}

pub fn (mut s Server) history_redo() !Val {
	return s.history_run(false)
}

fn (mut s Server) history_run(undo bool) !Val {
	// Undo is undefined inside an open editor group: it is rejected without touching the stacks.
	if s.editor_depth > 0 {
		return history_refused('editor_group_open')
	}
	popped := if undo { s.engine.history.pop_undo() } else { s.engine.history.pop_redo() }
	// An empty stack is not an error: applied false.
	view := popped or { return history_refused('empty') }
	// The copy is taken first: the capture of the inverse operation overwrites the ring. Commands carry the source of the requester.
	mut blocks := copy_blocks(view, s.source)
	defer {
		free_blocks(mut blocks)
	}
	mode := if undo { cmd.HistoryMode.undoing } else { cmd.HistoryMode.redoing }
	// The whole execution is one group: it enters the opposing stack (redo or undo) as a single step.
	s.engine.history.begin_group()
	s.engine.history.set_mode(mode)
	ok, failed, pairs := s.apply_blocks(mut blocks)
	s.engine.history.set_mode(.normal)
	s.engine.history.end_group()
	res := history_result(true, ok, failed, pairs)
	unsafe { pairs.free() }
	return res
}

// Editor API (not a protocol command): an open group collects in-process requests into a single undo step.
pub fn (mut s Server) history_begin_group() {
	s.editor_depth++
	s.engine.history.begin_group()
}

// If there is no open editor group, do nothing: an unbalanced end must not close a request's group early.
pub fn (mut s Server) history_end_group() {
	if s.editor_depth == 0 {
		return
	}
	s.editor_depth--
	s.engine.history.end_group()
}

// Applies the open group's inverse blocks right away, in reverse order (capture off), and puts the group on no stack.
// If the staging area exceeded its capacity, nothing is applied, the group stays open and an error is returned: the caller
// can close it normally with history_end_group (the overflowing group is dropped).
pub fn (mut s Server) history_cancel_group() ! {
	// If no editor group is open, cancel does nothing: the request-level staging area is not touched.
	if s.editor_depth == 0 {
		return error('no editor group open')
	}
	if s.engine.history.stage_overflowed() {
		return error('history: open group overflowed the staging area; nothing was undone, end the group normally')
	}
	view := s.engine.history.staged()
	// Editor APIs are called only from the editor (R4): since cancel is called outside handle_from, it tags .editor rather than s.source (default agent).
	mut blocks := copy_blocks(view, .editor)
	defer {
		free_blocks(mut blocks)
	}
	s.engine.history.abandon_group()
	s.editor_depth = 0
	s.engine.history.set_mode(.off)
	_, _, pairs := s.apply_blocks(mut blocks)
	unsafe { pairs.free() }
	s.engine.history.set_mode(.normal)
}

// Applies the blocks in order. A failed command is counted and execution continues. The old id of a spawn is
// replaced with the new id: history stacks and the remaining commands of these blocks are remapped.
fn (mut s Server) apply_blocks(mut blocks [][]cmd.Command) (u32, u32, []IdPair) {
	// Pending script commands are applied first (a full queue must not lock undo; they do not enter the history).
	if s.engine.flush() > 0 {
		s.changes++
	}
	mut ok := u32(0)
	mut failed := u32(0)
	mut total := 0
	for b in blocks {
		total += b.len
	}
	// The match count cannot exceed the command count: the array is allocated up front with this capacity (under -gc none, growth would leak the old buffer).
	mut pairs := []IdPair{cap: total}
	for bi in 0 .. blocks.len {
		s.engine.history.begin_block()
		for ci in 0 .. blocks[bi].len {
			c := blocks[bi][ci]
			// Pending script commands may be at the head of the queue: this command's result is at the mark() base.
			base := s.engine.queue.mark()
			if s.engine.push(c) != .ok {
				failed++
				continue
			}
			_ = s.engine.flush()
			r := s.engine.queue.result(base)
			if r.status != .ok {
				failed++
				continue
			}
			ok++
			s.changes++
			if c.kind == .spawn && r.entity != c.entity {
				pairs << IdPair{
					old: c.entity
					new: r.entity
				}
				s.engine.history.remap(c.entity, r.entity)
				rewrite_after(mut blocks, bi, ci, c.entity, r.entity)
			}
		}
		s.engine.history.end_block()
	}
	return ok, failed, pairs
}

// Applies the new id to the commands after command (bi, ci): the copies are not re-read from the ring.
fn rewrite_after(mut blocks [][]cmd.Command, bi int, ci int, old ecs.EntityID, new ecs.EntityID) {
	for bj in bi .. blocks.len {
		for cj in 0 .. blocks[bj].len {
			if bj == bi && cj <= ci {
				continue
			}
			if blocks[bj][cj].entity == old {
				mut c := blocks[bj][cj]
				c.entity = new
				blocks[bj][cj] = c
			}
		}
	}
}

// Frees the outer and inner arrays allocated by copy_blocks.
fn free_blocks(mut blocks [][]cmd.Command) {
	for mut b in blocks {
		unsafe { b.free() }
	}
	unsafe { blocks.free() }
}

// Copies the blocks from ring memory into separate arrays; block(0) is the most recent block, i.e. the application order.
// Each command carries the source of the request that triggered this operation (so the recording shows who did it).
fn copy_blocks(view cmd.GroupView, src cmd.Source) [][]cmd.Command {
	// Capacity up front: a growing array would not free the old buffer under -gc none.
	mut out := [][]cmd.Command{cap: view.block_count()}
	for i in 0 .. view.block_count() {
		blk := view.block(i)
		mut dst := []cmd.Command{cap: blk.len}
		for c in blk {
			mut sc := c
			sc.source = src
			dst << sc
		}
		out << dst
	}
	return out
}

// Rejected undo/redo: not applied; the reason field tells the caller what happened ("empty" or "editor_group_open").
fn history_refused(reason string) Val {
	out := history_result(false, 0, 0, []IdPair{})
	out.set('reason', str_val(reason))
	return out
}

fn history_result(applied bool, ok u32, failed u32, pairs []IdPair) Val {
	out := obj()
	out.set('applied', bool_val(applied))
	out.set('commands', num(f64(ok)))
	out.set('failed', num(f64(failed)))
	list := arr()
	for p in pairs {
		e := obj()
		e.set('old', num(f64(u64(p.old))))
		e.set('new', num(f64(u64(p.new))))
		list.push(e)
	}
	out.set('remap', list)
	return out
}
