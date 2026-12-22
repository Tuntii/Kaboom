module cmd

import ecs
import memory

// History mode: normal operation feeds the undo stack; undo/redo write their own inverse operations to the opposite
// stack.
pub enum HistoryMode {
	normal
	undoing
	redoing
	off // capture disabled: the inverse blocks of a cancelled group do not enter history
}

// The inverse block of a command. In the ring, start is the absolute command index; in the staging area it is a
// relative offset.
struct HistoryBlock {
	start u64
	n     u32
}

// A completed user step: command and block ranges (absolute index, half-open).
struct HistoryGroup {
	cstart u64
	cend   u64
	bstart u64
	bend   u64
}

// A single stack (undo or redo). Only completed groups are stored here; the open group is in History's staging area.
struct HistoryStack {
mut:
	cmds      &Command
	blocks    &HistoryBlock
	groups    &HistoryGroup
	cap       u64
	gcap      u64
	cmd_first u64
	cmd_next  u64
	blk_first u64
	blk_next  u64
	grp_first u64
	grp_next  u64
	dropped   u64
}

fn HistoryStack.new(mut parent memory.LinearArena, cap u32, gcap u32) ?HistoryStack {
	cmds := parent.alloc_aligned(u64(cap) * u64(sizeof(Command)), 8) or { return none }
	blocks := parent.alloc_aligned(u64(cap) * u64(sizeof(HistoryBlock)), 8) or { return none }
	groups := parent.alloc_aligned(u64(gcap) * u64(sizeof(HistoryGroup)), 8) or { return none }
	return HistoryStack{
		cmds:   unsafe { &Command(cmds) }
		blocks: unsafe { &HistoryBlock(blocks) }
		groups: unsafe { &HistoryGroup(groups) }
		cap:    u64(cap)
		gcap:   u64(gcap)
	}
}

// Resets the counters; the drop count (for diagnostics) is kept.
fn (mut s HistoryStack) reset() {
	s.cmd_first = 0
	s.cmd_next = 0
	s.blk_first = 0
	s.blk_next = 0
	s.grp_first = 0
	s.grp_next = 0
}

// Drops the oldest completed group; called on capacity pressure or when the group table is full.
fn (mut s HistoryStack) evict_oldest() {
	g := unsafe { s.groups[s.grp_first % s.gcap] }
	s.cmd_first = g.cend
	s.blk_first = g.bend
	s.grp_first++
	s.dropped++
}

// Stores a completed group on the stack. The n commands and nb blocks in the staging area are written as one contiguous
// piece: if wrap is needed, the gap is skipped, so the slice points directly into the ring.
// The oldest groups are dropped to make room; the group must fit the capacity by itself (the caller guarantees it).
fn (mut s HistoryStack) push_group(src &Command, n u32, sblk &HistoryBlock, nb u32) {
	if s.grp_next - s.grp_first == s.gcap {
		s.evict_oldest()
	}
	mut gs := s.cmd_next
	if gs % s.cap + u64(n) > s.cap {
		gs += s.cap - gs % s.cap
	}
	for gs + u64(n) - s.cmd_first > s.cap || s.blk_next - s.blk_first + u64(nb) > s.cap {
		if s.grp_first == s.grp_next {
			// No completed group left: the previous gap is not data; only this group is counted.
			s.cmd_first = gs
			s.blk_first = s.blk_next
			break
		}
		s.evict_oldest()
	}
	for k in 0 .. nb {
		b := unsafe { sblk[k] }
		for i in 0 .. b.n {
			unsafe {
				s.cmds[(gs + b.start + u64(i)) % s.cap] = src[b.start + u64(i)]
			}
		}
		unsafe {
			s.blocks[(s.blk_next + u64(k)) % s.cap] = HistoryBlock{
				start: gs + b.start
				n:     b.n
			}
		}
	}
	unsafe {
		s.groups[s.grp_next % s.gcap] = HistoryGroup{
			cstart: gs
			cend:   gs + u64(n)
			bstart: s.blk_next
			bend:   s.blk_next + u64(nb)
		}
	}
	s.grp_next++
	s.blk_next += u64(nb)
	s.cmd_next = gs + u64(n)
}

// Pops the newest group off the stack; returns a view that walks its blocks in reverse order.
fn (mut s HistoryStack) pop() ?GroupView {
	if s.grp_next == s.grp_first {
		return none
	}
	s.grp_next--
	g := unsafe { s.groups[s.grp_next % s.gcap] }
	s.cmd_next = g.cstart
	s.blk_next = g.bstart
	return GroupView{
		cmds:   s.cmds
		blocks: s.blocks
		cap:    s.cap
		bstart: g.bstart
		bend:   g.bend
	}
}

fn (mut s HistoryStack) remap(old ecs.EntityID, new ecs.EntityID) {
	for b in s.blk_first .. s.blk_next {
		blk := unsafe { s.blocks[b % s.cap] }
		for k in 0 .. blk.n {
			idx := (blk.start + u64(k)) % s.cap
			mut c := unsafe { s.cmds[idx] }
			if c.entity == old {
				c.entity = new
				unsafe {
					s.cmds[idx] = c
				}
			}
		}
	}
}

// The blocks of a group. block(0) is the last block; each block holds the commands in application order.
pub struct GroupView {
	cmds   &Command
	blocks &HistoryBlock
	cap    u64
	bstart u64
	bend   u64
}

pub fn (g &GroupView) block_count() int {
	return int(g.bend - g.bstart)
}

// The slice looks into the ring buffer; the caller copies it before modifying or writing new data.
pub fn (g &GroupView) block(i int) []Command {
	blk := unsafe { g.blocks[(g.bend - 1 - u64(i)) % g.cap] }
	mut v := []Command{}
	unsafe {
		v = array{
			data:         voidptr(&g.cmds[blk.start % g.cap])
			len:          int(blk.n)
			cap:          int(blk.n)
			element_size: int(sizeof(Command))
		}
	}
	return v
}

// Captured blocks of an open group: commands and block ranges; the group starts at 0.
struct Stage {
mut:
	cmds &Command
	blks &HistoryBlock
	cap  u32
	n    u32
	b    u32
	over bool
	t    int // target stack (0 undo, 1 redo); -1 means no open group
}

fn Stage.new(mut parent memory.LinearArena, cap u32) ?Stage {
	cmds := parent.alloc_aligned(u64(cap) * u64(sizeof(Command)), 8) or { return none }
	blks := parent.alloc_aligned(u64(cap) * u64(sizeof(HistoryBlock)), 8) or { return none }
	return Stage{
		cmds: unsafe { &Command(cmds) }
		blks: unsafe { &HistoryBlock(blks) }
		cap:  cap
		t:    -1
	}
}

fn (mut s Stage) reset() {
	s.n = 0
	s.b = 0
	s.over = false
	s.t = -1
}

// History core: the captured inverse commands. All of them use memory allocated at setup; the tick path does not
// allocate.
pub struct History {
mut:
	mode        HistoryMode
	depth       u32
	fresh       bool
	prepared    bool
	prep_kind   CommandKind
	scratch     &Command
	scratch_cap u32
	scratch_n   u32
	stacks      [2]HistoryStack // 0 undo, 1 redo
	// Open groups pile up in the staging areas without entering the stacks: a group that does not fit drops no older
	// group. stg[0] is the editor group and plain (request or automatic) groups; stg[1] is an agent request arriving while
	// the editor group is open.
	stg         [2]Stage
	cur         int  // staging area the capture is written to (0 or 1)
	iso         bool // agent request is open in its own group (stg[1])
	// The executor's inverse block: if the block starts with spawn, only that spawn's inverse (despawn) is captured.
	in_block    bool
	block_head  bool
	block_skip  bool // after the block head is captured, (some of) the remaining commands are not captured
	block_add   bool // if the block head is add_component, only sets of the same (entity, component) are skipped
	block_ent   ecs.EntityID
	block_comp  u16
	head_pending bool // the last captured command is the block's first command; if it succeeds, the skip is set up
	head_kind    CommandKind
	head_ent     ecs.EntityID
	head_comp    u16
	stage_base  u32 // start of the open block's inverse commands in the active staging area
}

// The maximum size of a block: the spawn/despawn inverse block, an add for each component and a set for each field.
// Since components can be added at runtime, it is allocated from upper bounds, not from the registry.
fn scratch_bound() u32 {
	return u32(1 + ecs.max_components * (1 + ecs.max_fields))
}

// Memory for both stacks, the staging areas and scratch. On error the parent is rolled back.
pub fn History.new(mut parent memory.LinearArena, reg &ecs.Registry, capacity u32, max_groups u32) ?History {
	if capacity == 0 || max_groups == 0 {
		return none
	}
	m := parent.mark()
	undo := HistoryStack.new(mut parent, capacity, max_groups) or {
		parent.rewind(m)
		return none
	}
	redo := HistoryStack.new(mut parent, capacity, max_groups) or {
		parent.rewind(m)
		return none
	}
	stage0 := Stage.new(mut parent, capacity) or {
		parent.rewind(m)
		return none
	}
	stage1 := Stage.new(mut parent, capacity) or {
		parent.rewind(m)
		return none
	}
	bound := scratch_bound()
	scratch := parent.alloc_aligned(u64(bound) * u64(sizeof(Command)), 8) or {
		parent.rewind(m)
		return none
	}
	return History{
		scratch:     unsafe { &Command(scratch) }
		scratch_cap: bound
		stacks:      [undo, redo]!
		stg:         [stage0, stage1]!
	}
}

// The total bytes to allocate at setup; Config.bytes_needed uses this. A 64-byte alignment pad for each allocation.
pub fn History.bytes_needed(reg &ecs.Registry, capacity u32, max_groups u32) u64 {
	per_stack := u64(capacity) * u64(sizeof(Command)) + u64(capacity) * u64(sizeof(HistoryBlock)) +
		u64(max_groups) * u64(sizeof(HistoryGroup))
	stage := u64(capacity) * u64(sizeof(Command)) + u64(capacity) * u64(sizeof(HistoryBlock))
	scratch := u64(scratch_bound()) * u64(sizeof(Command))
	return 2 * per_stack + 2 * stage + scratch + 11 * 64
}

// A user step begins. Depth counter: nested calls wait for the outer group.
pub fn (mut h History) begin_group() {
	if h.depth == 0 {
		h.fresh = true
	}
	h.depth++
}

// When the outer group closes, the open group enters the stack (it does not if it is empty or overflowed).
pub fn (mut h History) end_group() {
	if h.depth == 0 {
		return
	}
	h.depth--
	if h.depth == 0 {
		h.close_stage(0)
	}
}

// Request group. While the editor group is open (depth > 0), an agent request (isolate) is set up in its own staging
// area: it does not mix into the editor group; when it ends, it enters the stack as its own group. Otherwise it is the
// same as begin_group.
pub fn (mut h History) begin_request(isolate bool) {
	if !isolate || h.depth == 0 {
		h.begin_group()
		return
	}
	h.iso = true
	h.cur = 1
	h.fresh = true
}

// Closes what begin_request opened: an isolated request pushes its own group to the stack; the other one is end_group.
pub fn (mut h History) end_request() {
	if h.iso {
		h.iso = false
		h.close_stage(1)
		h.cur = 0
		return
	}
	h.end_group()
}

// Places the staging area's group in the target stack. If it overflowed, it counts as dropped without touching any
// stack.
fn (mut h History) close_stage(i int) {
	t := h.stg[i].t
	if t == -1 {
		return
	}
	if h.stg[i].over {
		h.stacks[t].dropped++
	} else if h.stg[i].b > 0 {
		h.stacks[t].push_group(h.stg[i].cmds, h.stg[i].n, h.stg[i].blks, h.stg[i].b)
	}
	h.stg[i].reset()
}

pub fn (mut h History) set_mode(m HistoryMode) {
	h.mode = m
}

fn (mut h History) put(c Command) {
	// The bound is computed at setup by scratch_bound; overflow is a setup error.
	assert h.scratch_n < h.scratch_cap
	unsafe {
		h.scratch[h.scratch_n] = c
	}
	h.scratch_n++
}

// Writes a set with the old value for each field of the component. If a read fails it returns false: a zero-valued
// (wrong) inverse is not written, and the caller cancels the capture.
fn (mut h History) put_fields(w &ecs.World, e ecs.EntityID, comp u16, source Source) bool {
	for f in 0 .. w.store(comp).field_count() {
		v := w.get_field(e, comp, f) or { return false }
		h.put(Command{
			kind:   .set_field
			source: source
			comp:   comp
			field:  f
			entity: e
			value:  v
		})
	}
	return true
}

// Called before applying: writes the command's inverse block to the scratch area. Script commands and
// commands that cannot be applied (missing entity/component, unreadable field) are not prepared.
pub fn (mut h History) capture_before(w &ecs.World, c Command) {
	h.prepared = false
	// If the block starts with spawn, only that spawn is captured (inverse: despawn); the rest of the block is inside it.
	first := h.in_block && h.block_head
	h.block_head = false
	h.head_pending = first
	if first {
		h.head_kind = c.kind
		h.head_ent = c.entity
		h.head_comp = c.comp
	}
	// Single-entity rule: a block starts with at most one entity's spawn/add; the skip is set up accordingly.
	if h.block_skip && (!h.block_add || (c.kind == .set_field && c.entity == h.block_ent && c.comp == h.block_comp)) {
		return
	}
	if h.mode == .off || c.source == .script {
		return
	}
	h.scratch_n = 0
	h.prep_kind = c.kind
	match c.kind {
		.spawn, .clone {
			// The new id is written in commit_capture.
			h.put(Command{
				kind:   .despawn
				source: c.source
				entity: ecs.null_entity
			})
		}
		.despawn {
			if !w.is_alive(c.entity) {
				return
			}
			h.put(Command{
				kind:   .spawn
				source: c.source
				entity: c.entity
			})
			for comp in 0 .. w.store_count() {
				if !w.has(c.entity, comp) {
					continue
				}
				h.put(Command{
					kind:   .add_component
					source: c.source
					comp:   comp
					entity: c.entity
				})
				if !h.put_fields(w, c.entity, comp, c.source) {
					return
				}
			}
		}
		.add_component {
			h.put(Command{
				kind:   .remove_component
				source: c.source
				comp:   c.comp
				entity: c.entity
			})
		}
		.remove_component {
			if !w.has(c.entity, c.comp) {
				return
			}
			h.put(Command{
				kind:   .add_component
				source: c.source
				comp:   c.comp
				entity: c.entity
			})
			if !h.put_fields(w, c.entity, c.comp, c.source) {
				return
			}
		}
		.set_field {
			old := w.get_field(c.entity, c.comp, c.field) or { return }
			h.put(Command{
				kind:   .set_field
				source: c.source
				comp:   c.comp
				field:  c.field
				entity: c.entity
				value:  old
			})
		}
	}
	h.prepared = true
}

// The executor calls this before applying an inverse block, so the block's commands enter history as one piece. The
// block must be called inside a group (otherwise the captured inverse is silently dropped); a nested block breaks the
// outer one.
pub fn (mut h History) begin_block() {
	// When capture is off (cancelled), no group is needed: nothing is written.
	assert h.depth > 0 || h.mode == .off, 'begin_block outside a group'
	assert !h.in_block, 'begin_block nested'
	h.in_block = true
	h.block_head = true
	h.block_skip = false
	h.stage_base = h.stg[h.cur].n
}

// All inverse commands of the block become one staged block: the undo/redo step count stays independent of the number
// of blocks.
pub fn (mut h History) end_block() {
	if h.in_block && h.stg[h.cur].t != -1 && !h.stg[h.cur].over && h.stg[h.cur].n > h.stage_base {
		if h.stg[h.cur].b >= h.stg[h.cur].cap {
			h.stg[h.cur].over = true
		} else {
			unsafe {
				h.stg[h.cur].blks[h.stg[h.cur].b] = HistoryBlock{
					start: u64(h.stage_base)
					n:     h.stg[h.cur].n - h.stage_base
				}
			}
			h.stg[h.cur].b++
		}
	}
	h.in_block = false
	h.block_head = false
	h.block_skip = false
}

// Inside a block, puts the inverse commands in front of those already captured: commands captured later are applied
// first (reverse order).
fn (mut h History) prepend_inverse(t int, src &Command, n u32) {
	if h.stg[h.cur].t == -1 {
		h.stg[h.cur].t = t
	}
	if h.stg[h.cur].over {
		return
	}
	if h.stg[h.cur].n + n > h.stg[h.cur].cap {
		h.stg[h.cur].over = true
		return
	}
	mut i := h.stg[h.cur].n
	for i > h.stage_base {
		i--
		unsafe {
			h.stg[h.cur].cmds[i + n] = h.stg[h.cur].cmds[i]
		}
	}
	for k in 0 .. n {
		unsafe {
			h.stg[h.cur].cmds[h.stage_base + k] = src[k]
		}
	}
	h.stg[h.cur].n += n
}

// Adds a block to the staging area. The target stack is fixed at the group's first block; later blocks go to the same
// stack.
fn (mut h History) stage_block(t int, src &Command, n u32) {
	if h.stg[h.cur].t == -1 {
		h.stg[h.cur].t = t
	}
	if h.stg[h.cur].over {
		return
	}
	if h.stg[h.cur].n + n > h.stg[h.cur].cap || h.stg[h.cur].b >= h.stg[h.cur].cap {
		h.stg[h.cur].over = true
		return
	}
	for i in 0 .. n {
		unsafe {
			h.stg[h.cur].cmds[h.stg[h.cur].n + i] = src[i]
		}
	}
	unsafe {
		h.stg[h.cur].blks[h.stg[h.cur].b] = HistoryBlock{
			start: u64(h.stg[h.cur].n)
			n:     n
		}
	}
	h.stg[h.cur].b++
	h.stg[h.cur].n += n
}

// Called after applying: if successful, adds the prepared block to the open group. Outside a group, each block is its
// own group.
pub fn (mut h History) commit_capture(r ApplyResult) {
	head := h.head_pending
	h.head_pending = false
	if !h.prepared {
		return
	}
	h.prepared = false
	if r.status != .ok {
		return
	}
	// The skip is set up only if the block head was applied successfully: a failed head has no inverse, so the sets must
	// be captured.
	if head {
		h.block_skip = h.head_kind == .spawn || h.head_kind == .clone || h.head_kind == .add_component
		h.block_add = h.head_kind == .add_component
		h.block_ent = h.head_ent
		h.block_comp = h.head_comp
	}
	auto := h.depth == 0
	if auto {
		h.begin_group()
	}
	// The spawn's inverse block deletes the new id; the id is known only after applying.
	if h.prep_kind == .spawn || h.prep_kind == .clone {
		mut c := unsafe { h.scratch[0] }
		c.entity = r.entity
		unsafe {
			h.scratch[0] = c
		}
	}
	// In normal mode, the first block of a new group invalidates the redo stack.
	if h.mode == .normal && h.fresh {
		h.stacks[1].reset()
		h.fresh = false
	}
	t := if h.mode == .undoing { 1 } else { 0 }
	if h.in_block {
		h.prepend_inverse(t, h.scratch, h.scratch_n)
	} else {
		h.stage_block(t, h.scratch, h.scratch_n)
	}
	if auto {
		h.end_group()
	}
}

// Pops the newest undo group. The returned view looks into the ring buffer; it must be copied before modifying.
pub fn (mut h History) pop_undo() ?GroupView {
	if h.stg[0].t != -1 {
		return none
	}
	return h.stacks[0].pop()
}

pub fn (mut h History) pop_redo() ?GroupView {
	if h.stg[0].t != -1 {
		return none
	}
	return h.stacks[1].pop()
}

// Changes the entity field from old to new in all commands of both stacks (for an entity re-born by spawn).
pub fn (mut h History) remap(old ecs.EntityID, new ecs.EntityID) {
	for i in 0 .. h.stacks.len {
		h.stacks[i].remap(old, new)
	}
}

// Captured blocks of the open group (in reverse order: block(0) is the last block). The stack is not read; the staging
// area is read. The blocks of the editor group (stg[0]); the agent request group (stg[1]) is not visible here.
pub fn (h &History) staged() GroupView {
	return GroupView{
		cmds:   h.stg[0].cmds
		blocks: h.stg[0].blks
		cap:    u64(h.stg[0].cap)
		bstart: 0
		bend:   u64(h.stg[0].b)
	}
}

// If the open group exceeded capacity, some blocks were not captured; staged is left incomplete.
pub fn (h &History) stage_overflowed() bool {
	return h.stg[0].over
}

// Discards the open group without putting it in any stack and resets the depth. The caller must read the blocks with
// staged first.
pub fn (mut h History) abandon_group() {
	h.depth = 0
	h.stg[0].reset()
}

// Both staging areas and stacks are cleared; the isolated request state is not touched (if open, its own end closes
// it).
pub fn (mut h History) clear() {
	h.stacks[0].reset()
	h.stacks[1].reset()
	h.prepared = false
	h.stg[0].reset()
	h.stg[1].reset()
}

pub fn (h &History) undo_len() int {
	return int(h.stacks[0].grp_next - h.stacks[0].grp_first)
}

pub fn (h &History) redo_len() int {
	return int(h.stacks[1].grp_next - h.stacks[1].grp_first)
}

// The total of groups lost to ring pressure or to a group that cannot fit by itself.
pub fn (h &History) dropped_groups() u64 {
	return h.stacks[0].dropped + h.stacks[1].dropped
}
