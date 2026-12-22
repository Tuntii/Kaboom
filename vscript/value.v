module vscript

import math
import ecs

// NaN-boxing: if the top 16 bits are 0xFFF9..0xFFFD the value is boxed; otherwise it is a plain f64.
// 0xFFF8 is not assigned to any tag (a -NaN stays here; canon turns it into the canonical NaN).
pub type Value = u64

pub enum Tag as u8 {
	f64_
	nil
	bool_
	i32_
	entity
	symbol
}

const tag_nil = u64(0xFFF9)
const tag_bool = u64(0xFFFA)
const tag_i32 = u64(0xFFFB)
const tag_entity = u64(0xFFFC)
const tag_symbol = u64(0xFFFD)
const payload_mask = u64(0x0000FFFFFFFFFFFF)
const canonical_nan = u64(0x7FF8000000000000)

pub const val_nil = Value(tag_nil << 48)

// Every f64 result passes through here: a NaN payload must not look like a tag, so the result stays deterministic.
@[inline]
pub fn canon(x f64) Value {
	if x != x {
		return Value(canonical_nan)
	}
	return Value(math.f64_bits(x))
}

@[inline]
pub fn val_f64(x f64) Value {
	return canon(x)
}

@[inline]
pub fn as_f64(v Value) f64 {
	return math.f64_from_bits(u64(v))
}

@[inline]
pub fn val_bool(b bool) Value {
	return Value((tag_bool << 48) | u64(if b { 1 } else { 0 }))
}

@[inline]
pub fn as_bool(v Value) bool {
	return u64(v) & 1 != 0
}

@[inline]
pub fn val_i32(n i32) Value {
	return Value((tag_i32 << 48) | u64(u32(n)))
}

@[inline]
pub fn as_i32(v Value) i32 {
	return i32(u32(u64(v)))
}

// Bits 48..63 of EntityID are always 0 (ecs/entity.v), so the payload fits in 48 bits.
@[inline]
pub fn val_entity(e ecs.EntityID) Value {
	return Value((tag_entity << 48) | (u64(e) & payload_mask))
}

@[inline]
pub fn as_entity(v Value) ecs.EntityID {
	return ecs.EntityID(u64(v) & payload_mask)
}

@[inline]
pub fn val_symbol(s u32) Value {
	return Value((tag_symbol << 48) | u64(s))
}

@[inline]
pub fn as_symbol(v Value) u32 {
	return u32(u64(v))
}

@[inline]
pub fn tag(v Value) Tag {
	return match u64(v) >> 48 {
		tag_nil { Tag.nil }
		tag_bool { Tag.bool_ }
		tag_i32 { Tag.i32_ }
		tag_entity { Tag.entity }
		tag_symbol { Tag.symbol }
		else { Tag.f64_ }
	}
}
