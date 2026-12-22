module vscript

import math
import ecs

const canon_nan = u64(0x7FF8000000000000)

fn test_f64_roundtrip() {
	for x in [0.0, 1.5, -3.25, 1e300, math.inf(1), math.inf(-1)] {
		v := val_f64(x)
		assert tag(v) == .f64_
		assert as_f64(v) == x
	}
}

fn test_negative_zero_keeps_sign() {
	v := val_f64(-0.0)
	assert tag(v) == .f64_
	assert math.signbit(as_f64(v))
}

fn test_nan_canonicalized() {
	zero := 0.0
	inf := math.inf(1)
	neg_nan := math.f64_from_bits(u64(0xFFF8000000000000))
	// NaNs whose payload looks like a tag must be canonicalized too
	fake_nil := math.f64_from_bits(u64(0xFFF9000000000000))
	fake_ent := math.f64_from_bits(u64(0xFFFC000000000123))
	for x in [zero / zero, neg_nan, inf - inf, fake_nil, fake_ent] {
		v := val_f64(x)
		assert u64(v) == canon_nan
		assert tag(v) == .f64_
		assert u64(canon(x)) == canon_nan
	}
}

fn test_nil_bool_i32_symbol() {
	assert tag(val_nil) == .nil
	assert tag(val_bool(true)) == .bool_
	assert tag(val_bool(false)) == .bool_
	assert as_bool(val_bool(true))
	assert !as_bool(val_bool(false))
	for n in [i32(0), 1, -1, 2147483647, -2147483648] {
		v := val_i32(n)
		assert tag(v) == .i32_
		assert as_i32(v) == n
	}
	for s in [u32(0), 7, 0xFFFFFFFF] {
		v := val_symbol(s)
		assert tag(v) == .symbol
		assert as_symbol(v) == s
	}
}

fn test_entity_roundtrip() {
	for e in [ecs.make_entity(0, 0), ecs.make_entity(5, 3), ecs.make_entity(0xFFFFFFFF, 0xFFFF)] {
		v := val_entity(e)
		assert tag(v) == .entity
		assert as_entity(v) == e
	}
}

fn test_tag_constants() {
	assert u64(val_nil) >> 48 == 0xFFF9
	assert u64(val_bool(true)) >> 48 == 0xFFFA
	assert u64(val_i32(1)) >> 48 == 0xFFFB
	assert u64(val_entity(ecs.make_entity(1, 1))) >> 48 == 0xFFFC
	assert u64(val_symbol(1)) >> 48 == 0xFFFD
}
