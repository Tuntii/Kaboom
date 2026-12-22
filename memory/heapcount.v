module memory

#include "@VMODROOT/memory/heapcount.h"

fn C.vcore_heap_count() u64
fn C.vcore_heap_free_count() u64

// Number of V heap allocations so far; stays 0 without -d track_heap.
pub fn heap_alloc_count() u64 {
	return C.vcore_heap_count()
}

// Live allocation count: allocations minus frees. For leak measurement.
pub fn heap_live_count() i64 {
	return i64(C.vcore_heap_count()) - i64(C.vcore_heap_free_count())
}

pub fn heap_tracking_enabled() bool {
	$if track_heap ? {
		return true
	}
	return false
}
