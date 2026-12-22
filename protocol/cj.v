module protocol

// A thin value layer over cJSON 1.7.17 (MIT). Nodes and buffers come from the request arena;
// the arena is reset on every request, so returned strings stay valid until the next request call.
#flag -I @VMODROOT/third_party/cJSON
#include "@VMODROOT/third_party/cJSON/cJSON.c"
#include "@VMODROOT/protocol/cj_bool.h"
#include "@VMODROOT/protocol/cj_arena.h"

@[typedef]
pub struct C.cJSON {}

fn C.cJSON_ParseWithLengthOpts(value &char, buffer_length u64, return_parse_end voidptr, require_null_terminated int) &C.cJSON
fn C.cJSON_PrintUnformatted(item &C.cJSON) &char
fn C.cJSON_CreateObject() &C.cJSON
fn C.cJSON_CreateArray() &C.cJSON
fn C.cJSON_CreateNull() &C.cJSON
fn C.cJSON_CreateBool(b int) &C.cJSON
fn C.cJSON_CreateNumber(num f64) &C.cJSON
fn C.cJSON_CreateString(s &char) &C.cJSON
fn C.cJSON_Duplicate(item &C.cJSON, recurse int) &C.cJSON
fn C.cJSON_AddItemToObject(object &C.cJSON, name &char, item &C.cJSON) int
fn C.cJSON_AddItemToArray(array &C.cJSON, item &C.cJSON) int
fn C.cJSON_GetArraySize(array &C.cJSON) int
fn C.cJSON_GetArrayItem(array &C.cJSON, index int) &C.cJSON
fn C.cJSON_IsObject(item &C.cJSON) int
fn C.cJSON_IsArray(item &C.cJSON) int
fn C.cJSON_IsString(item &C.cJSON) int
fn C.cJSON_IsNumber(item &C.cJSON) int
fn C.cJSON_IsBool(item &C.cJSON) int
fn C.cJSON_IsNull(item &C.cJSON) int
fn C.cJSON_IsTrue(item &C.cJSON) int
fn C.cJSON_GetNumberValue(item &C.cJSON) f64
fn C.cJSON_GetStringValue(item &C.cJSON) &char
fn C.vcore_cj_set(base &u8, cap u64)
fn C.vcore_cj_reset()
fn C.vcore_cj_exhausted() int
fn C.vcore_cj_used() u64
fn C.vcore_cj_install()
fn C.vcore_cj_child(item &C.cJSON) &C.cJSON
fn C.vcore_cj_next(item &C.cJSON) &C.cJSON
fn C.vcore_cj_key(item &C.cJSON) &char
fn C.vcore_cj_switch(base &u8, cap u64, off u64) u64
fn C.vcore_cj_set_num(item &C.cJSON, x f64)
fn C.strlen(s &char) u64

// A view of C text that lives in the arena. cstring_to_vstring copies (allocates for every key and value);
// here there is no copy, the text stays valid for the lifetime of the request arena.
fn view(p &char) string {
	if p == unsafe { nil } {
		return ''
	}
	return unsafe { tos(&u8(p), int(C.strlen(p))) }
}

// Node wrapper. A nil n means "absent"; readers return safely on nil.
pub struct Val {
pub:
	n &C.cJSON = unsafe { nil }
}

pub fn (v Val) is_nil() bool {
	return v.n == unsafe { nil }
}

pub fn (v Val) is_object() bool {
	return !v.is_nil() && C.cJSON_IsObject(v.n) != 0
}

pub fn (v Val) is_array() bool {
	return !v.is_nil() && C.cJSON_IsArray(v.n) != 0
}

pub fn (v Val) is_string() bool {
	return !v.is_nil() && C.cJSON_IsString(v.n) != 0
}

pub fn (v Val) is_number() bool {
	return !v.is_nil() && C.cJSON_IsNumber(v.n) != 0
}

pub fn (v Val) is_bool() bool {
	return !v.is_nil() && C.cJSON_IsBool(v.n) != 0
}

pub fn (v Val) is_null() bool {
	return !v.is_nil() && C.cJSON_IsNull(v.n) != 0
}

// Returns 0 if it is not a number; the caller checks with is_number first.
pub fn (v Val) f64() f64 {
	if !v.is_number() {
		return 0
	}
	return C.cJSON_GetNumberValue(v.n)
}

// Returns an empty string if it is not text.
pub fn (v Val) str() string {
	if !v.is_string() {
		return ''
	}
	return view(C.cJSON_GetStringValue(v.n))
}

pub fn (v Val) as_bool() bool {
	return v.is_bool() && C.cJSON_IsTrue(v.n) != 0
}

// First child node of an object or array; nil if there is none.
pub fn (v Val) first() Val {
	return Val{
		n: C.vcore_cj_child(v.n)
	}
}

// Sibling node; nil if there is none.
pub fn (v Val) next() Val {
	return Val{
		n: C.vcore_cj_next(v.n)
	}
}

// Key of an object child node; empty string for an array element.
pub fn (v Val) key() string {
	p := C.vcore_cj_key(v.n)
	if p == unsafe { nil } {
		return ''
	}
	return view(p)
}

// Value of the key. For a duplicated key the last value applies (old parser behavior).
pub fn (v Val) get(key string) ?Val {
	if !v.is_object() {
		return none
	}
	mut found := Val{}
	mut c := v.first()
	for !c.is_nil() {
		if c.key() == key {
			found = c
		}
		c = c.next()
	}
	if found.is_nil() {
		return none
	}
	return found
}

// Is c the valid (last) node of its own key in this object? Used so that duplicates are processed once.
pub fn (v Val) is_last(c Val) bool {
	last := v.get(c.key()) or { return false }
	return last.n == c.n
}

// Array element; none if out of bounds or not an array.
pub fn (v Val) at(i int) ?Val {
	if !v.is_array() || i < 0 || i >= v.len() {
		return none
	}
	return Val{
		n: C.cJSON_GetArrayItem(v.n, i)
	}
}

// Child count of an object or array (len is non-zero only for arrays; objects return 0).
pub fn (v Val) child_count() int {
	return C.cJSON_GetArraySize(v.n)
}

pub fn (v Val) len() int {
	if !v.is_array() {
		return 0
	}
	return C.cJSON_GetArraySize(v.n)
}

pub fn obj() Val {
	return Val{
		n: C.cJSON_CreateObject()
	}
}

pub fn arr() Val {
	return Val{
		n: C.cJSON_CreateArray()
	}
}

pub fn num(x f64) Val {
	return Val{
		n: C.cJSON_CreateNumber(x)
	}
}

// The text is copied into the arena; it stays independent of the request tree.
pub fn str_val(s string) Val {
	return Val{
		n: C.cJSON_CreateString(&char(s.str))
	}
}

pub fn bool_val(b bool) Val {
	return Val{
		n: C.cJSON_CreateBool(int(b))
	}
}

pub fn null_val() Val {
	return Val{
		n: C.cJSON_CreateNull()
	}
}

// Deep copy: when carrying a node of the request tree into the response, its sibling links are cut.
pub fn dup(v Val) Val {
	return Val{
		n: C.cJSON_Duplicate(v.n, 1)
	}
}

// Adds a key to an object; cJSON copies the key. If the arena is full the call is silently dropped;
// the caller checks with exhausted().
pub fn (v Val) set(key string, x Val) {
	if v.is_nil() || x.is_nil() {
		return
	}
	C.cJSON_AddItemToObject(v.n, &char(key.str), x.n)
}

pub fn (v Val) push(x Val) {
	if v.is_nil() || x.is_nil() {
		return
	}
	C.cJSON_AddItemToArray(v.n, x.n)
}

// Parses JSON text. The length is given explicitly (no NUL needed); only whitespace may follow.
pub fn parse(text string) ?Val {
	mut end := &char(unsafe { nil })
	root := C.cJSON_ParseWithLengthOpts(&char(text.str), u64(text.len), voidptr(&end), 0)
	if root == unsafe { nil } {
		return none
	}
	off := u64(voidptr(end)) - u64(voidptr(text.str))
	for i in off .. u64(text.len) {
		c := text[i]
		if c != ` ` && c != `\t` && c != `\n` && c != `\r` {
			return none
		}
	}
	return Val{
		n: root
	}
}

// Compact JSON text. If the arena is full, returns an empty string; the caller checks with exhausted().
pub fn print(v Val) string {
	if v.is_nil() {
		return ''
	}
	p := C.cJSON_PrintUnformatted(v.n)
	if p == unsafe { nil } {
		return ''
	}
	return view(p)
}

// Bytes the last request used in the arena (including alignment).
pub fn arena_used() u64 {
	return C.vcore_cj_used()
}

// true if the request arena was too small for this request.
pub fn exhausted() bool {
	return C.vcore_cj_exhausted() != 0
}

// Binds the hooks to the given region. If nil is passed as the region, every allocation fails.
pub fn arena_set(base &u8, cap u64) {
	C.vcore_cj_set(base, cap)
	C.vcore_cj_install()
}

// Switches to the parse region or switches back: the new region continues from off, and the old region's counter is
// returned.
pub fn arena_switch(base &u8, cap u64, off u64) u64 {
	return C.vcore_cj_switch(base, cap, off)
}

// Changes the value of a number node; allocates no memory.
pub fn (v Val) set_num(x f64) {
	C.vcore_cj_set_num(v.n, x)
}

// At the start of every handle call: the previous response and its nodes are reclaimed.
pub fn arena_reset() {
	C.vcore_cj_reset()
}
