module sim

// Fixed step: 1/120 s, exact ns (the same ratio as the f32 dt).
pub const step_ns = u64(8_333_333)

// Returns the number of steps to run from the accumulated time and the remaining time (the
// numerator of the interpolation alpha).
// Accumulation beyond max_steps is dropped, so after a pause the steps do not pile up and lock the loop.
pub fn steps_for(acc_ns u64, step_ns u64, max_steps u32) (u32, u64) {
	n := acc_ns / step_ns
	if n > u64(max_steps) {
		return max_steps, acc_ns % step_ns
	}
	return u32(n), acc_ns - n * step_ns
}
