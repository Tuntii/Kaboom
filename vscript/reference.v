module vscript

import strings

// Single source of the language reference. The marked section of docs/vscript.md is the render_reference_md() output;
// reference_test.v checks equality and coverage. Names, arity and opcode values come from the compiler and
// opcodes.v; only the missing information (types, templates, descriptions) is written here.

pub struct EventDoc {
pub:
	name   string
	params string
	desc   string
}

pub struct BuiltinDoc {
pub:
	name string
	args []string // argument types; the count must match the arity in the compiler
	ret  string
	desc string
}

pub struct ErrDoc {
pub:
	code     ErrCode
	template string // runtime codes only; the templates of compile codes come from errors.v compile_msgs
	desc     string
}

pub struct OpDoc {
pub:
	op      Opcode
	meaning string
}

pub const event_docs = [
	EventDoc{
		name:   'on_tick'
		params: 'e'
		desc:   'For entities that have all the components in the `with` list, in dense row order of the first component. An empty `with` runs for all live entities (in index order).'
	},
	EventDoc{
		name:   'on_spawn'
		params: 'e'
		desc:   'For entities spawned at this tick\'s barrier, in id order.'
	},
	EventDoc{
		name:   'on_collision'
		params: 'a, b'
		desc:   'Collision from the contact list; delivered in both directions (a, b) and (b, a). The `with` filter applies to the first parameter and is checked separately in each direction. If the event buffer (`event_capacity`) fills up, the first N contacts in contact list order are kept; `dropped_events` (sim.physics_stats) counts the contacts dropped before deduplication.'
	},
]

// The order differs from the builtins in the compiler; matching is by name.
pub const builtin_docs = [
	BuiltinDoc{
		name: 'abs'
		args: ['number']
		ret:  'number'
		desc: 'Absolute value; the result is f64. (min, max, clamp, floor and sqrt also return f64; i32 arguments are converted to f64.)'
	},
	BuiltinDoc{
		name: 'min'
		args: ['number', 'number']
		ret:  'number'
		desc: 'The smaller one.'
	},
	BuiltinDoc{
		name: 'max'
		args: ['number', 'number']
		ret:  'number'
		desc: 'The larger one.'
	},
	BuiltinDoc{
		name: 'clamp'
		args: ['number', 'number', 'number']
		ret:  'number'
		desc: 'clamp(x, low, high): the value x is clamped to the range between low and high.'
	},
	BuiltinDoc{
		name: 'floor'
		args: ['number']
		ret:  'number'
		desc: 'Round down; the result is f64.'
	},
	BuiltinDoc{
		name: 'sqrt'
		args: ['number']
		ret:  'number'
		desc: 'Square root (correctly rounded, IEEE 754).'
	},
	BuiltinDoc{
		name: 'dt'
		args: []
		ret:  'number'
		desc: 'Tick duration (seconds).'
	},
	BuiltinDoc{
		name: 'tick'
		args: []
		ret:  'number'
		desc: 'Current tick number.'
	},
	BuiltinDoc{
		name: 'despawn'
		args: ['entity']
		ret:  'nil'
		desc: 'Deletes the entity (command; applied at the next barrier).'
	},
	BuiltinDoc{
		name: 'add'
		args: ['entity', 'component']
		ret:  'nil'
		desc: 'Adds a component to the entity (command).'
	},
	BuiltinDoc{
		name: 'remove'
		args: ['entity', 'component']
		ret:  'nil'
		desc: 'Removes a component from the entity (command).'
	},
	BuiltinDoc{
		name: 'has'
		args: ['entity', 'component']
		ret:  'bool'
		desc: 'Whether the entity has the component; based on the state at the start of the tick.'
	},
	BuiltinDoc{
		name: 'log'
		args: ['value']
		ret:  'nil'
		desc: 'Writes the value (and its line) to the VM log buffer; for the agent. If the buffer is full, the record is dropped and counted; this is not an error. If a handler ends with a runtime error, its field writes are rolled back, but the log records written up to that point remain (this is when they are most needed for diagnosis).'
	},
	BuiltinDoc{
		name: 'key'
		args: ['key name']
		ret:  'bool'
		desc: 'The relevant field of the input entity (the lowest-indexed live entity that carries `Input`); read from the tick-start state, from the mask built at the start of the script stage. If there is no input entity, `false`. The argument must be a single-quoted key name literal: `\'left\' \'right\' \'up\' \'down\' \'action\' \'restart\'`; it is resolved at compile time (an unknown name is E_UNKNOWN_KEY, a non-literal is E_TYPE). The `Input` component is defined when a script that uses `key` is loaded and it does not exist yet.'
	},
	BuiltinDoc{
		name: 'clone'
		args: ['entity']
		ret:  'nil'
		desc: 'Clones the entity (command; applied at the next barrier). All components and field values of the template (including `prev_*`) are copied to the new entity as they are; `entity`-typed fields are copied as they are too, so if a field of the template points to the template itself, that field in the copy still points to the template, not to the copy. For the new entity, `on_spawn` runs in the script stage that follows the same barrier. If the template is dead, E_DEAD_ENTITY is written to the error buffer; if the world is full, E_CAPACITY is.'
	},
]

pub const error_docs = [
	ErrDoc{
		code:     .e_syntax
		desc:     'Structure that does not fit the grammar. The compiler skips to the end of the statement; extra errors in that range are suppressed.'
	},
	ErrDoc{
		code:     .e_bad_token
		desc:     'Lexical error. Double-quoted strings do not exist: `"` is rejected; single-quoted strings are valid only in the `@component` attribute list and in the `key(...)` argument; if one is not closed before the end of the line, this error is reported.'
	},
	ErrDoc{
		code:     .e_unknown_component
		desc:     'Unregistered component name (in a `with` list or `e.Component`). `hint` suggests the nearest name.'
	},
	ErrDoc{
		code:     .e_unknown_field
		desc:     'Field that is not in the component schema. `hint` suggests the nearest name.'
	},
	ErrDoc{
		code:     .e_readonly
		desc:     'Assignment to a field marked read-only in the schema.'
	},
	ErrDoc{
		code:     .e_unknown_builtin
		desc:     'Call to a name that is not in the builtin list. `hint` suggests the nearest name.'
	},
	ErrDoc{
		code:     .e_arity
		desc:     'Wrong number of arguments in a builtin call.'
	},
	ErrDoc{
		code:     .e_undeclared
		desc:     'Undeclared local. The first assignment is made with `:=`; it can also be a typo.'
	},
	ErrDoc{
		code:     .e_shadow
		desc:     'A `:=` definition with the same name as a visible local or parameter (shadowing is forbidden in inner blocks too). Assign with `=` or pick another name.'
	},
	ErrDoc{
		code:     .e_bad_event
		desc:     'Wrong event name, a parameter count that does not match the event, or the same component appearing twice in the `with` list (the error shows at the second occurrence).'
	},
	ErrDoc{
		code:     .e_outside_loop
		desc:     '`break` and `continue` are valid only inside `for`.'
	},
	ErrDoc{
		code:     .e_too_many_locals
		desc:     'Within a handler, the number of locals and temporaries exceeded 256. Reduce the locals or the nested expressions.'
	},
	ErrDoc{
		code:     .e_too_many_consts
		desc:     'A chunk cannot use more than 65536 constants.'
	},
	ErrDoc{
		code:     .e_too_many_fields
		desc:     'A chunk cannot use more than 256 distinct (component, field) pairs.'
	},
	ErrDoc{
		code:     .e_jump_too_far
		desc:     'The jump offset did not fit in the 16-bit sBx (forward at most 32768, backward at most 32767 instructions).'
	},
	ErrDoc{
		code:     .e_too_deep
		desc:     'Expression nesting and block nesting are limited by separate counters; neither can exceed 256.'
	},
	ErrDoc{
		code:     .e_bad_component
		desc:     '`@component` definition is invalid: unknown field type, duplicate field, more than 16 fields or no fields at all, unknown attribute, `min`/`max` on a field other than `f32` or `i32`, `min > max`, or a bound outside the type range. If compilation fails, no component is defined.'
	},
	ErrDoc{
		code:     .e_component_conflict
		desc:     '`@component` name already exists in the registry with a different layout (field name, type, order, range, unit, description or read-only flag); or the component is one of the core components; or within the same file the name is defined with two different layouts. Core components and `Input` never change. The layout of a script component changes only on a hot reload (`script.reload`, or `script.load` of an already loaded script); if another script declares the old layout, the reload is rejected with this error. Components are never deleted. Match the layout or pick a new name. A redefinition with the same layout does nothing.'
	},
	ErrDoc{
		code:     .e_redefine_after_use
		desc:     'During a reload a script component is being redefined, but it was already used with `e.Name.field` or `with Name` before its `@component` block in the same file. Those uses would be resolved against the old layout; move the block above them.'
	},
	ErrDoc{
		code:     .e_unknown_key
		desc:     'The `key()` argument is not one of `left right up down action restart`; the nearest name is suggested as `hint`.'
	},
	ErrDoc{
		code:     .e_type
		template: msg_rt_type
		desc:     'At compile time: the `key()` argument is not a single-quoted string literal. At run time: arithmetic or comparison with a non-number operand; a non-bool condition (`if`, `for`, `!`; for `&&` and `||` only the left operand); field access on a value that is not an entity; or writing a value that cannot be converted to the field type (e.g. `bool` into an `f32` field, a fractional number into an `i32` field).'
	},
	ErrDoc{
		code:     .e_div_zero
		template: msg_rt_div_zero
		desc:     'Run time. Raised only by `/` and `%` with two i32 operands; f64 division follows the IEEE rules.'
	},
	ErrDoc{
		code:     .e_missing_component
		template: msg_rt_missing_component
		desc:     'Run time. The component of the field being read or written is not on the entity.'
	},
	ErrDoc{
		code:     .e_dead_entity
		template: msg_rt_dead_entity
		desc:     'Run time. A field access, or `despawn`, `add` or `remove`, targeted an entity that is not alive. For `clone`, if the template is not alive when the command is pushed, the handler is rolled back; if it dies before the barrier (for example after a `despawn` in the same tick), the command is rejected and written to the error buffer.'
	},
	ErrDoc{
		code:     .e_fuel
		template: msg_rt_fuel
		desc:     'Run time. The handler call exceeded its instruction budget (each instruction counts as 1). An infinite loop produces this error.'
	},
	ErrDoc{
		code:     .e_queue_full
		template: msg_rt_queue_full
		desc:     'Run time. The command queue is full; the handler is rolled back.'
	},
	ErrDoc{
		code:     .e_bad_pc
		template: msg_rt_bad_pc
		desc:     'Run time. The program counter left the code (a hand-built chunk that ends without `ret` or jumps out); it never appears in compiler output. The handler is rolled back.'
	},
	ErrDoc{
		code:     .e_capacity
		template: msg_rt_capacity
		desc:     'Run time. The world was at capacity when `clone` was applied at the barrier; no clone is created and the `script_rejected` counter increases. The handler is not rolled back (the command was valid when it was pushed).'
	},
]

pub const opcode_docs = [
	OpDoc{
		op:      .move
		meaning: 'R[A] = R[B]'
	},
	OpDoc{
		op:      .loadk
		meaning: 'R[A] = K[Bx]'
	},
	OpDoc{
		op:      .loadnil
		meaning: 'R[A .. A+B) = nil'
	},
	OpDoc{
		op:      .loadbool
		meaning: 'R[A] = (B != 0)'
	},
	OpDoc{
		op:      .add
		meaning: 'R[A] = R[B] + R[C]'
	},
	OpDoc{
		op:      .sub
		meaning: 'R[A] = R[B] - R[C]'
	},
	OpDoc{
		op:      .mul
		meaning: 'R[A] = R[B] * R[C]'
	},
	OpDoc{
		op:      .div
		meaning: 'R[A] = R[B] / R[C]'
	},
	OpDoc{
		op:      .mod
		meaning: 'R[A] = R[B] % R[C]'
	},
	OpDoc{
		op:      .neg
		meaning: 'R[A] = -R[B]'
	},
	OpDoc{
		op:      .not
		meaning: 'R[A] = !R[B]'
	},
	OpDoc{
		op:      .eq
		meaning: 'R[A] = (R[B] == R[C])'
	},
	OpDoc{
		op:      .lt
		meaning: 'R[A] = (R[B] < R[C])'
	},
	OpDoc{
		op:      .le
		meaning: 'R[A] = (R[B] <= R[C])'
	},
	OpDoc{
		op:      .jmp
		meaning: 'pc += sBx'
	},
	OpDoc{
		op:      .test
		meaning: 'if R[A] is false, pc += sBx (A must be a bool)'
	},
	OpDoc{
		op:      .get_field
		meaning: 'R[A] = fields[C](R[B])'
	},
	OpDoc{
		op:      .set_field
		meaning: 'entity R[A], fields[B], value R[C]; writes to the command queue'
	},
	OpDoc{
		op:      .call_builtin
		meaning: 'R[A] = builtin[B](R[A+1 ..= A+C])'
	},
	OpDoc{
		op:      .ret
		meaning: 'end of handler'
	},
]

pub struct StmtDoc {
pub:
	syntax string
	desc   string
}

pub struct ExprDoc {
pub:
	prec   string // larger value = binds tighter; '-' = atom
	syntax string
	desc   string
}

pub struct TypeDoc {
pub:
	name string
	desc string
}

// Statement syntax table (spec §5).
pub const stmt_docs = [
	StmtDoc{'x := expression', 'Declares a new local.'},
	StmtDoc{'x = expression', 'Assigns to a local.'},
	StmtDoc{'e.Component.field = expression', 'Field write command; the value is converted to the field type.'},
	StmtDoc{'if condition { } else if condition { } else { }', 'Conditional branch.'},
	StmtDoc{'for condition { }', 'Repeats as long as the condition is true.'},
	StmtDoc{'for i in a .. b { }', 'Range loop from a (included) to b (excluded).'},
	StmtDoc{'break / continue', 'Leaves the innermost loop / starts the next iteration.'},
	StmtDoc{'return', 'Returns from the handler.'},
	StmtDoc{'@component Name { field type @[min: 0, max: 100, unit: \'hp\', desc: \'description\', readonly] ... }', 'Defines a script component; at top level, like `@event` blocks. Types are `f32 i32 bool entity symbol`, 1..16 fields, fields without separators. Attributes are optional; `min`/`max` only on `f32` and `i32` fields (they may be negative). The component is defined on load and is visible from later `with` and `e.Name.field` uses in the same file. A redefinition with the same layout is a no-op; a redefinition with a different layout, or with a core name, is E_COMPONENT_CONFLICT. On a hot reload the layout of a script component may change (a core component never changes); for that, the `@component` block must come before the component is used (E_REDEFINE_AFTER_USE). A file may contain only `@component` blocks. Single-quoted strings have no escapes: `\'` and line breaks cannot be written, and `desc` and `unit` cannot contain them.'},
	StmtDoc{'builtin(...)', 'A builtin call can be written as a statement; as a statement only builtin calls and field assignments are valid, and any other expression gives E_SYNTAX.'},
]

// Precedence order is the same as infix_bp and unary_bp in expr.v (low to high).
pub const expr_docs = [
	ExprDoc{'1', 'a || b', 'Logical or; short-circuit. Only the left operand must be a bool (otherwise E_TYPE); the right operand is not checked, and the result is the value of the right operand if the left one is false.'},
	ExprDoc{'2', 'a && b', 'Logical and; short-circuit. Only the left operand must be a bool (otherwise E_TYPE); the right operand is not checked, and the result is the value of the right operand if the left one is true.'},
	ExprDoc{'3', 'a == b, a != b', 'Equality. An f64 and an i32 are compared numerically; other values of different types are not equal (no error).'},
	ExprDoc{'4', 'a < b, a <= b, a > b, a >= b', 'Comparison; the result is a bool. Numbers only (an f64 and an i32 are compared numerically).'},
	ExprDoc{'5', 'a + b, a - b', 'Addition, subtraction.'},
	ExprDoc{'6', 'a * b, a / b, a % b', 'Multiplication, division, remainder. Two i32 operands stay i32 (they wrap at 32 bits; division by zero is an error); any f64 operand makes the result f64.'},
	ExprDoc{'7', '-a, !a', 'Unary minus and not; their operand binds more tightly than `*`, `/` and `%`.'},
	ExprDoc{'8', 'e.Component.field', 'Field access; binds the most tightly.'},
	ExprDoc{'-', 'number', 'Number literal (f64).'},
	ExprDoc{'-', 'true, false', 'Bool literals.'},
	ExprDoc{'-', 'nil', 'Nil literal.'},
	ExprDoc{'-', '(a + b)', 'Parentheses; override precedence.'},
	ExprDoc{'-', 'x', 'Local variable or event parameter; E_UNDECLARED if it is not declared.'},
	ExprDoc{'-', 'builtin(...)', 'Builtin call; returns a value.'},
	ExprDoc{'-', 'end of line', 'Line rule: a binary operator (and `.`) must be on the same line as the preceding expression to continue it; an operator at the start of a line ends the expression and is read as a new statement (`+ b` gives E_SYNTAX, and `- b` gives E_SYNTAX because an expression cannot be a statement).'},
]

pub const type_docs = [
	TypeDoc{'number (f64)', 'Type of number literals and arithmetic results. NaN is canonicalized in every f64 result.'},
	TypeDoc{'bool', 'Results of comparisons and logic; the `true` and `false` literals.'},
	TypeDoc{'i32', 'Integer type; used as the type of a component field.'},
	TypeDoc{'entity', 'Entity value: the `e`, `a` and `b` parameters, and the arguments of `despawn`, `add`, `remove` and `has`.'},
	TypeDoc{'symbol', 'Runtime label. The M6a script syntax has no symbol literal.'},
	TypeDoc{'nil', 'No value; the `nil` literal and the return value of command builtins.'},
	TypeDoc{'component field', 'When read, the value is boxed according to the field type. When written, the value is converted to the field type; a value that cannot be converted (e.g. `bool` into an `f32` field) is a runtime error, and the handler is rolled back atomically.'},
]

fn builtin_doc(name string) ?BuiltinDoc {
	for d in builtin_docs {
		if d.name == name {
			return d
		}
	}
	return none
}

fn err_doc_line(d ErrDoc) string {
	mut ts := compile_msgs.filter(it.code == d.code).map('`${it.tmpl}`')
	if d.template != '' {
		ts << '`${d.template}`'
	}
	return '| `${d.code.name()}` | ${ts.join('<br>')} | ${d.desc} |\n'
}

// Full content of the marked section of docs/vscript.md (including the newlines at the start and end).
pub fn render_reference_md() string {
	mut sb := strings.new_builder(8192)
	sb.write_string('## Reference\n\n')
	sb.write_string('This section is generated from the `vscript/reference.v` tables; do not edit it by hand.\n\n')

	sb.write_string('### Events\n\n| Event | Description |\n|---|---|\n')
	for e in event_docs {
		sb.write_string('| `${e.name}(${e.params})` | ${e.desc} |\n')
	}
	sb.write_string('\n### Statements\n\n| Syntax | Description |\n|---|---|\n')
	for s in stmt_docs {
		sb.write_string('| `${s.syntax}` | ${s.desc} |\n')
	}
	sb.write_string('\n### Expressions and precedence\n\n| Precedence | Syntax | Description |\n|---|---|---|\n')
	for e in expr_docs {
		// In a table cell '|' is a separator, so the operator is escaped when it is written.
		sb.write_string('| ${e.prec} | `${e.syntax.replace('|', '\\|')}` | ${e.desc} |\n')
	}
	sb.write_string('\n### Types\n\n| Type | Description |\n|---|---|\n')
	for t in type_docs {
		sb.write_string('| ${t.name} | ${t.desc} |\n')
	}
	sb.write_string('\n### Builtins\n\n| Id | Name | Arguments | Returns | Description |\n|---|---|---|---|---|\n')
	for i, b in builtins {
		d := builtin_doc(b.name) or { BuiltinDoc{} }
		args := if d.args.len == 0 { '-' } else { d.args.join(', ') }
		sb.write_string('| ${i} | `${b.name}` | ${args} | ${d.ret} | ${d.desc} |\n')
	}
	sb.write_string('\n### Error codes\n\n| Code | Message template | Description |\n|---|---|---|\n')
	for d in error_docs {
		sb.write_string(err_doc_line(d))
	}
	sb.write_string('\n### Bytecode\n\n| Name | Hex | Format | Meaning |\n|---|---|---|---|\n')
	for d in opcode_docs {
		form := match d.op.format() {
			.abc { 'iABC' }
			.abx { 'iABx' }
			.asbx { 'iAsBx' }
		}
		sb.write_string('| `${d.op.name()}` | `0x${u8(d.op):02X}` | ${form} | ${d.meaning} |\n')
	}
	return sb.str()
}
