module cmd

import os
import memory

// File header: magic "VCRC", 32 bytes. Version 2 body: start_tick u64, snapshot_len u64, snapshot, inputs. Version 1
// (inputs only, empty world, tick 0) is still read. Raw bytes are written in natural order (little-endian on x86).
const record_magic = u32(0x43524356)
const record_version_1 = u32(1)
const record_version = u32(2)
const record_header_size = u64(32)
const record_prefix_v2 = u64(16)

// A single record: tick and command. A 32-byte fixed-size binary record.
pub struct RecordEntry {
pub:
	tick u64
	cmd  Command
}

// A recording loaded from a file and validated. If the snapshot is empty, the recording starts with an empty world
// (version 1).
pub struct Recording {
pub:
	capacity   u32
	start_tick u64
	end_tick   u64
	snapshot   []u8
	entries    []RecordEntry
}

// A recording buffer allocated from parent at setup, once. append does not allocate on the tick path.
pub struct Recorder {
mut:
	buf        &RecordEntry
	capacity   u32
	count      u32
	active     bool
	overflow   bool
	// Tick of the first dropped entry; the entries before it are a complete prefix.
	overflow_tick u64
	start_tick    u64
	// The world snapshot when recording starts; released on stop.
	snap []u8
}

pub fn Recorder.new(mut parent memory.LinearArena, capacity u32) ?Recorder {
	p := parent.alloc_aligned(u64(capacity) * u64(sizeof(RecordEntry)), 8) or { return none }
	return Recorder{
		buf:      unsafe { &RecordEntry(p) }
		capacity: capacity
	}
}

// Starts a new recording: the previous recording and overflow state are cleared. snapshot is the world snapshot at
// start_tick.
pub fn (mut r Recorder) start(snapshot []u8, start_tick u64) {
	r.drop_snapshot()
	r.snap = snapshot
	r.start_tick = start_tick
	r.count = 0
	r.overflow = false
	r.overflow_tick = 0
	r.active = true
}

pub fn (mut r Recorder) stop() {
	r.active = false
	r.drop_snapshot()
}

fn (mut r Recorder) drop_snapshot() {
	if r.snap.len > 0 {
		unsafe { r.snap.free() }
	}
	r.snap = []u8{}
}

// Tick path: no-op if not active; if the buffer is full the record is dropped and overflow is marked.
pub fn (mut r Recorder) append(tick u64, c Command) {
	if !r.active {
		return
	}
	if r.count >= r.capacity {
		if !r.overflow {
			r.overflow = true
			r.overflow_tick = tick
		}
		return
	}
	unsafe {
		r.buf[r.count] = RecordEntry{
			tick: tick
			cmd:  c
		}
	}
	r.count++
}

pub fn (r &Recorder) is_active() bool {
	return r.active
}

pub fn (r &Recorder) len() u32 {
	return r.count
}

pub fn (r &Recorder) overflowed() bool {
	return r.overflow
}

// Number of entries save_truncated writes: all of them, or those before the overflow tick.
pub fn (r &Recorder) saved_len() u32 {
	if !r.overflow {
		return r.count
	}
	// Ticks never decrease, so the entries of the overflow tick are at the end.
	mut n := r.count
	for n > 0 && unsafe { r.buf[n - 1].tick } >= r.overflow_tick {
		n--
	}
	return n
}

// File I/O; outside the tick. Does not write an overflowed recording: an incomplete recording is not saved silently.
pub fn (r &Recorder) save(path string, world_capacity u32, end_tick u64) ! {
	if r.overflow {
		return error('recording buffer overflowed, file not written')
	}
	r.write_file(path, world_capacity, r.count, end_tick)!
}

// Saves the recording: without an overflow everything with the caller's end_tick; with one, the entries before the
// overflow tick, which becomes the end tick. Returns the end tick written.
pub fn (r &Recorder) save_truncated(path string, world_capacity u32, end_tick u64) !u64 {
	end := if r.overflow { r.overflow_tick } else { end_tick }
	r.write_file(path, world_capacity, r.saved_len(), end)!
	return end
}

// Writes the header, the snapshot and the first `entries` entries; end_tick is written as given.
fn (r &Recorder) write_file(path string, world_capacity u32, entries u32, end_tick u64) ! {
	n := int(entries)
	snap_len := r.snap.len
	entries_off := int(record_header_size + record_prefix_v2) + snap_len
	mut buf := []u8{len: entries_off + n * int(sizeof(RecordEntry))}
	put_u32(mut buf, 0, record_magic)
	put_u32(mut buf, 4, record_version)
	put_u32(mut buf, 8, world_capacity)
	put_u32(mut buf, 12, 0)
	put_u64(mut buf, 16, end_tick)
	put_u64(mut buf, 24, u64(n))
	put_u64(mut buf, int(record_header_size), r.start_tick)
	put_u64(mut buf, int(record_header_size) + 8, u64(snap_len))
	if snap_len > 0 {
		unsafe { vmemcpy(&buf[record_header_size + record_prefix_v2], &r.snap[0], snap_len) }
	}
	if n > 0 {
		unsafe { vmemcpy(&buf[entries_off], r.buf, n * int(sizeof(RecordEntry))) }
	}
	put_u32(mut buf, 12, record_checksum(buf[int(record_header_size)..]))
	os.write_file_array(path, buf)!
}

// Reads the file. First only the 32-byte header is read and the length is validated; the body is read after that.
// Then the checksum and each input are validated: the file counts as untrusted input.
pub fn load_recording(path string) !Recording {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut hdr := []u8{len: int(record_header_size)}
	got := f.read_from(0, mut hdr) or { return error('could not read recording file: ${err}') }
	if u64(got) < record_header_size {
		return error('recording file too short: ${got} bytes')
	}
	if get_u32(hdr, 0) != record_magic {
		return error('recording file: wrong magic')
	}
	version := get_u32(hdr, 4)
	if version != record_version_1 && version != record_version {
		return error('recording file: unsupported version ${version}')
	}
	count := get_u64(hdr, 24)
	size := os.file_size(path)
	body := size - record_header_size
	// count <= body/32 is checked first: count*32 cannot overflow at this point.
	if count > body / 32 {
		return error('recording file: ${size} bytes do not match the record count ${count}')
	}
	mut data := []u8{len: int(body)}
	if body > 0 {
		read := f.read_from(record_header_size, mut data) or { return error('could not read recording file body: ${err}') }
		if u64(read) != body {
			return error('recording file body incomplete: ${read} / ${body} bytes')
		}
	}
	if record_checksum(data) != get_u32(hdr, 12) {
		return error('recording file: checksum mismatch')
	}
	// Version 1 body is inputs only; in version 2 there is a prefix and a world snapshot.
	mut start_tick := u64(0)
	mut snapshot := []u8{}
	mut entries_off := u64(0)
	if version == record_version {
		if body < record_prefix_v2 {
			return error('recording file: body is ${body} bytes, not enough for the prefix')
		}
		start_tick = get_u64(data, 0)
		snap_len := get_u64(data, 8)
		if snap_len > body - record_prefix_v2 {
			return error('recording file: snapshot length ${snap_len} does not fit in the body')
		}
		snapshot = data[record_prefix_v2..record_prefix_v2 + snap_len].clone()
		entries_off = record_prefix_v2 + snap_len
	}
	if body - entries_off != count * 32 {
		return error('recording file: ${size} bytes do not match the record count ${count}')
	}
	n := int(count)
	mut entries := []RecordEntry{len: n}
	if n > 0 {
		unsafe { vmemcpy(&entries[0], &data[int(entries_off)], n * int(sizeof(RecordEntry))) }
	}
	mut prev_tick := start_tick
	for i, e in entries {
		kind := u8(e.cmd.kind)
		if kind >= 6 {
			return error('record ${i}: invalid command type ${kind}')
		}
		source := u8(e.cmd.source)
		if source >= 3 {
			return error('record ${i}: invalid source ${source}')
		}
		if e.cmd.pad != 0 {
			return error('record ${i}: pad is not zero')
		}
		if e.tick < prev_tick {
			return error('record ${i}: tick goes backwards (${e.tick} < ${prev_tick})')
		}
		prev_tick = e.tick
	}
	end_tick := get_u64(hdr, 16)
	if end_tick < prev_tick {
		return error('recording file: end_tick ${end_tick} is below the last record tick ${prev_tick}')
	}
	return Recording{
		capacity:   get_u32(hdr, 8)
		start_tick: start_tick
		end_tick:   end_tick
		snapshot:   snapshot
		entries:    entries
	}
}

// Body integrity checksum: the low 32 bits of FNV-1a 64 (byte by byte). Written to the reserved field of the header.
fn record_checksum(body []u8) u32 {
	mut h := u64(0xcbf29ce484222325)
	for b in body {
		h = (h ^ u64(b)) * u64(0x100000001b3)
	}
	return u32(h)
}

fn put_u32(mut buf []u8, off int, v u32) {
	unsafe { vmemcpy(&buf[off], &v, 4) }
}

fn put_u64(mut buf []u8, off int, v u64) {
	unsafe { vmemcpy(&buf[off], &v, 8) }
}

fn get_u32(data []u8, off int) u32 {
	mut v := u32(0)
	unsafe { vmemcpy(&v, &data[off], 4) }
	return v
}

fn get_u64(data []u8, off int) u64 {
	mut v := u64(0)
	unsafe { vmemcpy(&v, &data[off], 8) }
	return v
}
