module vscript

// Sabit liste: dil belgesinde ve schema.script'te aynen yer alır. Sıra değişmez, yalnız sona eklenir.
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
	// Çalışma zamanı (M6a Görev 6)
	e_type
	e_div_zero
	e_missing_component
	e_dead_entity
	e_fuel
	e_queue_full
}

// Ajana giden ad: E_SYNTAX gibi.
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
	hint    string // varsa en yakın geçerli ad
}

pub struct CompileResult {
pub:
	chunk  ?Chunk
	errors []CompileError
}
