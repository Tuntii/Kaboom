module winfile

import os
import time

fn test_write_and_replace_unicode_path() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	dst := os.join_path(dir, 'file_ğüş.bin')
	tmp := dst + '.tmp'
	write_file(dst, 'OLD'.bytes()) or { panic(err) }
	write_file(tmp, 'NEW'.bytes()) or { panic(err) }
	replace_file(tmp, dst) or { panic(err) }
	assert (os.read_file(dst) or { panic(err) }) == 'NEW'
	assert !os.exists(tmp)
}

fn test_write_file_missing_folder_fails() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_missing_test')
	os.rmdir_all(dir) or {}
	path := os.join_path(dir, 'missing', 'a.bin')
	write_file(path, 'X'.bytes()) or {
		assert !os.exists(path)
		return
	}
	assert false, 'missing folder must fail'
}

fn test_replace_file_missing_tmp_keeps_dst() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_replace_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	dst := os.join_path(dir, 'a.bin')
	os.write_file(dst, 'OLD') or { panic(err) }
	replace_file(os.join_path(dir, 'missing.tmp'), dst) or {
		assert (os.read_file(dst) or { panic(err) }) == 'OLD'
		return
	}
	assert false, 'missing tmp must fail'
}

fn test_read_file_unicode_path_roundtrip() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_read_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'scene_ğüş.vscene')
	write_file(path, [u8(0x00), 0x0a, 0xff, 0x0d]) or { panic(err) }
	got := read_file(path) or { panic(err) }
	assert got == [u8(0x00), 0x0a, 0xff, 0x0d]
}

fn test_read_file_missing_fails() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_read_missing_test')
	os.rmdir_all(dir) or {}
	read_file(os.join_path(dir, 'missing.vscene')) or { return }
	assert false, 'missing file must fail'
}

// The limit is enforced before the file is allocated: a small limit is injected instead of a real 256 MiB file.
fn test_read_file_refuses_over_cap_before_reading() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_cap_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'limit.bin')
	write_file(path, 'ABCDEFGHIJKLMNOP'.bytes()) or { panic(err) }
	mut refused := false
	read_file_capped(path, 8) or { refused = true }
	assert refused
	// A file exactly as large as the limit is read.
	got := read_file_capped(path, 16) or { panic(err) }
	assert got.len == 16
}

fn test_file_stamp_changes_on_write() {
	dir := os.join_path(os.temp_dir(), 'vcore_winfile_stamp_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	p := os.join_path(dir, 'stamp_ğ.vs')
	if _ := file_stamp(p) {
		assert false, 'missing file must have no stamp'
	}
	write_file(p, 'AB'.bytes()) or { panic(err) }
	a := file_stamp(p) or { panic('no stamp') }
	assert a.size == 2 && a.write > 0
	assert (file_stamp(p) or { panic('no stamp') }) == a
	time.sleep(40 * time.millisecond)
	write_file(p, 'ABC'.bytes()) or { panic(err) }
	b := file_stamp(p) or { panic('no stamp') }
	assert b.size == 3 && b != a
	time.sleep(40 * time.millisecond)
	write_file(p, 'XYZ'.bytes()) or { panic(err) }
	c := file_stamp(p) or { panic('no stamp') }
	assert c.size == 3 && c.write > b.write
	// A directory is not a script file.
	if _ := file_stamp(dir) {
		assert false, 'directory must have no stamp'
	}
}
