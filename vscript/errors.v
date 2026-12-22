module vscript

// Fixed list: it appears verbatim in the language reference and in schema.script. The order never changes; new
// entries are only appended.
pub enum ErrCode as u8 {
	e_syntax
	e_bad_token
	e_unknown_component
	e_unknown_field
	e_readonly
	e_unknown_builtin
	e_arity
	e_undeclared
	e_shadow
	e_bad_event
	e_outside_loop
	e_too_many_locals
	e_too_many_consts
	e_too_many_fields
	e_jump_too_far
	e_too_deep
	// Runtime (M6a Task 6)
	e_type
	e_div_zero
	e_missing_component
	e_dead_entity
	e_fuel
	e_queue_full
	e_bad_pc
	// M6b Task 5
	e_bad_component
	e_component_conflict
	// M6c Task 2
	e_redefine_after_use
	// Arena Task 1
	e_unknown_key
	// Arena Task 2
	e_capacity
}

// Name sent to the agent, like E_SYNTAX.
pub fn (c ErrCode) name() string {
	return c.str().to_upper()
}

pub const max_errors = 16

pub struct CompileError {
pub:
	line    u32
	col     u32
	len     u32
	code    ErrCode
	message string
	hint    string // nearest valid name, if any
}

pub struct CompileResult {
pub:
	chunk  ?Chunk
	errors []CompileError
}

// ---- Compiler message templates (B7) ----
// Every message the compiler produces is one of these templates; placeholders such as {name} are filled in by fill().
// reference.v builds the error lines from compile_msgs, and reference_test.v checks that every call site
// uses only these constants.

// E_SYNTAX
const msg_expect = '{what} expected, found {found}'
const msg_expr_expected = 'expression expected, found {found}'
const msg_stmt_end = 'end of statement expected, found {found}'
const msg_bad_number = 'invalid number {found}'
const msg_unknown_block = 'unknown block {name}; only @event and @component exist'
const msg_top_level = 'only @event and @component blocks are allowed at top level'
const msg_empty_script = 'empty script: at least one @event or @component expected'
const msg_expr_stmt = 'expression cannot be used as a statement; assignment or builtin call expected'
// E_BAD_TOKEN
const msg_bad_char = "unexpected character '{char}'"
const msg_string_unsupported = 'strings are not supported'
const msg_unclosed_comment = 'unclosed block comment'
const msg_non_ascii = 'non-ASCII character'
const msg_bad_token = 'invalid token'
const msg_unclosed_string = 'unclosed string'
// E_BAD_COMPONENT
const msg_bad_field_type = "unknown field type '{name}'; valid types: f32, i32, bool, entity, symbol"
const msg_dup_field = "field '{component}.{field}' is already defined"
const msg_too_many_comp_fields = "component '{component}' can have at most 16 fields"
const msg_no_fields = "component '{component}' must have at least one field"
const msg_unknown_attr = "unknown attribute '{name}'; valid: min, max, unit, desc, readonly"
const msg_range_type = "a range is only allowed on f32 and i32 fields: '{field}'"
const msg_range_order = "min is greater than max on field '{field}'"
const msg_bad_component = 'invalid component definition: {reason}'
// E_COMPONENT_CONFLICT
const msg_component_conflict = "component '{name}' is already defined with a different layout; core components never change, and a script component's layout only changes when its script is reloaded; match the layout or pick a new name"
// E_REDEFINE_AFTER_USE
const msg_redefine_after_use = 'component used before it is redefined; move the @component block above its uses'
// E_UNKNOWN_KEY
const msg_unknown_key = "unknown key '{name}'; valid: left, right, up, down, action, restart"
// E_TYPE (compile time)
const msg_key_literal = "the key() argument must be a single-quoted key name, for example key('left')"
// semantic errors
const msg_unknown_component = "unknown component '{name}'"
const msg_unknown_field = "component '{component}' has no field '{field}'"
const msg_readonly = "'{component}.{field}' is read-only"
const msg_unknown_builtin = "unknown builtin '{name}'"
const msg_arity = '{name} takes {expected} arguments, {given} given'
const msg_undeclared = "'{name}' is not defined"
const msg_undeclared_assign = "'{name}' is not defined; use ':=' for the first assignment"
const msg_shadow = "'{name}' is already defined; pick another name or use '='"
const msg_unknown_event = "unknown event '{name}'"
const msg_event_params = '{event} takes {expected} parameters, {given} given'
const msg_dup_with = "component '{name}' is already in the 'with' list"
const msg_outside_loop = '{keyword} outside a loop'
const msg_too_many_locals = 'register limit exceeded (256); use fewer locals or less nesting in expressions'
const msg_too_many_consts = 'constant table limit exceeded (65536)'
const msg_too_many_fields = 'field table limit exceeded (256 distinct fields)'
const msg_jump_too_far = 'jump too long (at most 32768 instructions); shrink the block'
const msg_loop_too_long = 'loop body too long (at most 32767 instructions)'
const msg_block_too_deep = 'block nesting limit exceeded ({limit})'
const msg_expr_too_deep = 'expression nesting limit exceeded ({limit})'

// ---- Runtime messages ----
// Constants without placeholders (the tick path does not allocate); vm.v err_message and reference.v ErrDoc.template
// use them.
const msg_rt_type = 'operand type mismatch'
const msg_rt_div_zero = 'division by zero'
const msg_rt_missing_component = 'entity lacks the component'
const msg_rt_dead_entity = 'entity is not alive'
const msg_rt_fuel = 'instruction budget exhausted'
const msg_rt_queue_full = 'command queue is full'
const msg_rt_bad_pc = 'program counter outside the code (corrupt chunk)'
const msg_rt_capacity = 'world capacity is full'

struct MsgTmpl {
	code ErrCode
	tmpl string
}

const compile_msgs = [
	MsgTmpl{.e_syntax, msg_expect},
	MsgTmpl{.e_syntax, msg_expr_expected},
	MsgTmpl{.e_syntax, msg_stmt_end},
	MsgTmpl{.e_syntax, msg_bad_number},
	MsgTmpl{.e_syntax, msg_unknown_block},
	MsgTmpl{.e_syntax, msg_top_level},
	MsgTmpl{.e_syntax, msg_empty_script},
	MsgTmpl{.e_syntax, msg_expr_stmt},
	MsgTmpl{.e_bad_token, msg_bad_char},
	MsgTmpl{.e_bad_token, msg_string_unsupported},
	MsgTmpl{.e_bad_token, msg_unclosed_comment},
	MsgTmpl{.e_bad_token, msg_non_ascii},
	MsgTmpl{.e_bad_token, msg_bad_token},
	MsgTmpl{.e_bad_token, msg_unclosed_string},
	MsgTmpl{.e_bad_component, msg_bad_field_type},
	MsgTmpl{.e_bad_component, msg_dup_field},
	MsgTmpl{.e_bad_component, msg_too_many_comp_fields},
	MsgTmpl{.e_bad_component, msg_no_fields},
	MsgTmpl{.e_bad_component, msg_unknown_attr},
	MsgTmpl{.e_bad_component, msg_range_type},
	MsgTmpl{.e_bad_component, msg_range_order},
	MsgTmpl{.e_bad_component, msg_bad_component},
	MsgTmpl{.e_component_conflict, msg_component_conflict},
	MsgTmpl{.e_redefine_after_use, msg_redefine_after_use},
	MsgTmpl{.e_unknown_key, msg_unknown_key},
	MsgTmpl{.e_type, msg_key_literal},
	MsgTmpl{.e_unknown_component, msg_unknown_component},
	MsgTmpl{.e_unknown_field, msg_unknown_field},
	MsgTmpl{.e_readonly, msg_readonly},
	MsgTmpl{.e_unknown_builtin, msg_unknown_builtin},
	MsgTmpl{.e_arity, msg_arity},
	MsgTmpl{.e_undeclared, msg_undeclared},
	MsgTmpl{.e_undeclared, msg_undeclared_assign},
	MsgTmpl{.e_shadow, msg_shadow},
	MsgTmpl{.e_bad_event, msg_unknown_event},
	MsgTmpl{.e_bad_event, msg_event_params},
	MsgTmpl{.e_bad_event, msg_dup_with},
	MsgTmpl{.e_outside_loop, msg_outside_loop},
	MsgTmpl{.e_too_many_locals, msg_too_many_locals},
	MsgTmpl{.e_too_many_consts, msg_too_many_consts},
	MsgTmpl{.e_too_many_fields, msg_too_many_fields},
	MsgTmpl{.e_jump_too_far, msg_jump_too_far},
	MsgTmpl{.e_jump_too_far, msg_loop_too_long},
	MsgTmpl{.e_too_deep, msg_block_too_deep},
	MsgTmpl{.e_too_deep, msg_expr_too_deep},
]

// fill('{a} and {b}', 'a', '1', 'b', '2') = '1 and 2'; the kv arguments are key/value pairs. Replaces a single
// placeholder; cur is freed if it is an intermediate result (not the template itself). The result is always
// a new V heap string.
fn subst(tmpl string, cur string, k string, v string) string {
	key := '{${k}}'
	n := cur.replace(key, v)
	unsafe { key.free() }
	if cur.str != tmpl.str {
		unsafe { cur.free() }
	}
	return n
}

// The compiler uses the fixed-parameter versions: a variadic fill would allocate and leak an argument
// array on every call.
fn fill1(tmpl string, k1 string, v1 string) string {
	return subst(tmpl, tmpl, k1, v1)
}

fn fill2(tmpl string, k1 string, v1 string, k2 string, v2 string) string {
	return subst(tmpl, subst(tmpl, tmpl, k1, v1), k2, v2)
}

fn fill3(tmpl string, k1 string, v1 string, k2 string, v2 string, k3 string, v3 string) string {
	return subst(tmpl, subst(tmpl, subst(tmpl, tmpl, k1, v1), k2, v2), k3, v3)
}

fn fill(tmpl string, kv ...string) string {
	mut s := tmpl
	for i := 0; i + 1 < kv.len; i += 2 {
		s = subst(tmpl, s, kv[i], kv[i + 1])
	}
	// If there is no placeholder at all, the template itself would be returned: it is copied so the caller can free
	// the returned string.
	return if s.str == tmpl.str { s.clone() } else { s }
}
