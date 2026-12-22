module platform

#include "@VMODROOT/platform/win_state.h"

fn C.QueryPerformanceCounter(counter &u64) int
fn C.vcore_qpc_freq() u64

// Monotonic wall clock, in ns.
pub fn now_ns() u64 {
	mut c := u64(0)
	C.QueryPerformanceCounter(&c)
	return qpc_to_ns(c, C.vcore_qpc_freq())
}

#flag -lwinmm
#include <mmsystem.h>

fn C.timeBeginPeriod(period u32) u32
fn C.timeEndPeriod(period u32) u32

// Raises the system timer resolution to 1 ms; otherwise time.sleep(1ms) rounds up to about 15 ms. The caller must call the matching end.
pub fn begin_timer_period() {
	C.timeBeginPeriod(1)
}

pub fn end_timer_period() {
	C.timeEndPeriod(1)
}
