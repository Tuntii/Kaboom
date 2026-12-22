module memory

#include <windows.h>

fn C.VirtualAlloc(addr voidptr, size usize, typ u32, protect u32) voidptr
fn C.VirtualFree(addr voidptr, size usize, typ u32) int

// Reserves and commits a virtual address range. Returns none on failure.
pub fn reserve(size u64) ?&u8 {
	if size == 0 {
		return none
	}
	p := C.VirtualAlloc(unsafe { nil }, usize(size), u32(C.MEM_RESERVE | C.MEM_COMMIT), u32(C.PAGE_READWRITE))
	if p == unsafe { nil } {
		return none
	}
	return &u8(p)
}

// Releases a region obtained from reserve. True on success.
pub fn release(p &u8) bool {
	return C.VirtualFree(voidptr(p), 0, u32(C.MEM_RELEASE)) != 0
}
