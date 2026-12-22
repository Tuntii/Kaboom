module winfile

// Windows file writes: paths are given as UTF-16 (for Unicode paths), and the write is flushed to disk.
// image/png.v and protocol/scene.v use this module, so the write logic stays in one place.

fn C._wfopen(filename &u16, mode &u16) voidptr
fn C.MultiByteToWideChar(cp u32, flags u32, src &char, srclen int, dst &u16, dstlen int) int
fn C.fwrite(ptr voidptr, size usize, n usize, stream voidptr) usize
fn C.fflush(stream voidptr) int
fn C.fclose(stream voidptr) int
fn C._fileno(stream voidptr) int
fn C._commit(fd int) int
fn C.MoveFileExW(existing &u16, new &u16, flags u32) bool
fn C.DeleteFileW(name &u16) bool
fn C.fread(ptr voidptr, size usize, n usize, stream voidptr) usize
// On Windows a long is 32 bit: ftell goes negative above 2 GiB, which becomes a rejected size.
fn C.fseek(stream voidptr, offset int, origin int) int
fn C.ftell(stream voidptr) int
fn C.ferror(stream voidptr) int

// One unit of the capacity is reserved for the NUL: the longest path is 1023 UTF-16 units.
const max_path_units = 1023

// Converts a UTF-8 path to a NUL-terminated UTF-16 buffer; the buffer is zeroed and filled up to the number of converted units.
fn wide_path(path string, mut w [1024]u16) ! {
	n := C.MultiByteToWideChar(65001, 0, &char(path.str), path.len, &w[0], max_path_units)
	if n <= 0 {
		return error('could not convert path to UTF-16')
	}
}

// Writes the file and flushes it to disk. If the write, flush or close fails, the created file is deleted:
// a half-written file is never reported as a success.
pub fn write_file(path string, data []u8) ! {
	mut wpath := [1024]u16{}
	wide_path(path, mut wpath)!
	mut wmode := [3]u16{}
	wmode[0] = u16(`w`)
	wmode[1] = u16(`b`)
	f := C._wfopen(&wpath[0], &wmode[0])
	if f == unsafe { nil } {
		return error('could not open file')
	}
	mut ok := true
	written := C.fwrite(data.data, 1, usize(data.len), f)
	if written != usize(data.len) {
		ok = false
	}
	// The buffer reaches the disk only through flush and commit; a close error is a write error too.
	if C.fflush(f) != 0 || C._commit(C._fileno(f)) != 0 {
		ok = false
	}
	if C.fclose(f) != 0 {
		ok = false
	}
	if !ok {
		C.DeleteFileW(&wpath[0])
		return error('could not write file to disk')
	}
}

// Largest file that can be read: scene and recording files are far below this limit; a bigger one would use too much memory.
const max_read_bytes = i64(256 * 1024 * 1024)

// Reads the file from start to end; the UTF-8 path is opened with the wide API (Turkish paths). Error if it cannot be opened, exceeds the limit, or the read is incomplete.
pub fn read_file(path string) ![]u8 {
	return read_file_capped(path, max_read_bytes)
}

// The size is queried first and the buffer is allocated after it: if the limit is exceeded, no memory is allocated at all.
fn read_file_capped(path string, cap i64) ![]u8 {
	mut wpath := [1024]u16{}
	wide_path(path, mut wpath)!
	mut wmode := [3]u16{}
	wmode[0] = u16(`r`)
	wmode[1] = u16(`b`)
	f := C._wfopen(&wpath[0], &wmode[0])
	if f == unsafe { nil } {
		return error('could not open file')
	}
	defer {
		C.fclose(f)
	}
	if C.fseek(f, 0, 2) != 0 {
		return error('could not read file')
	}
	size := i64(C.ftell(f))
	if size < 0 {
		return error('could not read file')
	}
	if size > cap {
		return error('file too large: ${size} bytes, the limit is ${cap} bytes')
	}
	if C.fseek(f, 0, 0) != 0 {
		return error('could not read file')
	}
	mut data := []u8{len: int(size)}
	if size > 0 {
		n := unsafe { C.fread(&data[0], 1, usize(size), f) }
		if n != usize(size) || C.ferror(f) != 0 {
			unsafe { data.free() }
			return error('could not read file')
		}
	}
	return data
}

// Moves the tmp file over the target (MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH = 0x9).
// On failure the tmp file is deleted; the target is unchanged until the move succeeds.
pub fn replace_file(tmp string, dst string) ! {
	mut wtmp := [1024]u16{}
	mut wdst := [1024]u16{}
	wide_path(tmp, mut wtmp)!
	wide_path(dst, mut wdst) or {
		C.DeleteFileW(&wtmp[0])
		return err
	}
	if !C.MoveFileExW(&wtmp[0], &wdst[0], 0x9) {
		C.DeleteFileW(&wtmp[0])
		return error('could not move file into place')
	}
}

fn C.GetFileAttributesExW(name &u16, level int, info voidptr) bool

// The file's last write time (FILETIME, 100 ns) and size: for detecting changes; the content is not read.
pub struct FileStamp {
pub:
	write u64
	size  u64
}

// None if the file is missing, is a directory, or cannot be queried. The WIN32_FILE_ATTRIBUTE_DATA (36 bytes) is read as a u32 array:
// [0] attributes, [5] [6] last write (low, high), [7] [8] size (high, low). The wide path is on the stack; there is nothing to free.
pub fn file_stamp(path string) ?FileStamp {
	mut wpath := [1024]u16{}
	wide_path(path, mut wpath) or { return none }
	mut d := [9]u32{}
	if !C.GetFileAttributesExW(&wpath[0], 0, &d[0]) || d[0] & 0x10 != 0 {
		return none
	}
	return FileStamp{
		write: (u64(d[6]) << 32) | u64(d[5])
		size:  (u64(d[7]) << 32) | u64(d[8])
	}
}
