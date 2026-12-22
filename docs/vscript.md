# VScript

VScript is Kaboom's scripting language. The `@event` blocks you write run on the engine's ticks: they read component fields, change them with commands, and delete or add entities. The syntax is similar to V/Go. `@component` blocks define a script's own components.

## Example

```v
// color by speed until it stops; delete the ones that stand still
@event on_tick(e) with Body, Sprite {
    speed := sqrt(e.Body.vx * e.Body.vx + e.Body.vy * e.Body.vy)
    if speed < 0.01 {
        despawn(e)
        return
    }
    e.Sprite.g = clamp(speed / 10, 0, 1)
}

@event on_collision(a, b) with Sprite {
    a.Sprite.r = 1
}
```

## Reading and writing

- A read sees the state at the start of the tick.
- A write is a command: `e.Sprite.g = ...` goes into the queue and is applied at the barrier of the next tick.
- If you write a field in a handler and then read it, the read returns the **old** value. To see the new value, compute it in a local variable.

```v
@event on_tick(e) with Sprite {
    e.Sprite.g = 1
    log(e.Sprite.g) // old value, not 1
}
```

## Filter (`with`)

- `with C1, C2` runs the handler only for entities that carry all of these components. An empty `with` runs for all live entities (in index order).
- `on_collision` delivers a collision in both directions: `(a, b)` and `(b, a)`. The filter is checked separately in each direction: a handler with `with Collider` runs in the `(a, b)` direction only when `a` carries Collider, and in the `(b, a)` direction only when `b` carries Collider.

## Event order

During a tick, scripts run in load order. A script's handlers run **in file order**; they are not grouped by event type. Each handler walks the entities of its event in this order:

- `on_spawn`: entities born at this tick's barrier, in id order.
- `on_collision`: in the order of the collision event buffer.
- `on_tick`: entities that carry all the components in the `with` list, in dense row order of the first component (empty `with`: all live entities, in index order).

The order of a tick:

1. The command queue is applied (flush): script commands first, then editor commands, then agent commands.
2. `prev_*` fields are written (for interpolation).
3. The physics step runs and collision events are collected.
4. Scripts run: reads see the tick-start state; writes go into the queue.
5. The tick counter increases.

That is why script writes are applied in step 1 of the next tick.

## Errors and atomicity

- The budget of each handler call is 10,000 instructions. If the budget runs out, the call is cut short.
- On a runtime error or budget exhaustion, the commands that the call wrote to the queue are rolled back. A rule is never left half-applied.
- Runtime errors are written to the error buffer (`script.errors`); the engine does not crash.
- Compile errors are collected up to 16 at a time, and each one is shown with its file, line, column and a `hint`.

## Script components (`@component`)

A script can define its own component: `script.load` defines the component before the handlers are loaded. A file may consist only of `@component` blocks.

```v
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp', desc: 'health'] armor i32 }

@event on_collision(a, b) with Health {
    a.Health.hp = a.Health.hp - 10
}
```

- Field types are `f32 i32 bool entity symbol`; 1..16 fields, no separators. Attributes go in `@[...]`, separated by commas: `min` and `max` (only on `f32` and `i32`; may be negative), `unit`, `desc` (a single-quoted string), and `readonly`.
- A single-quoted string is valid only in an attribute list and in a `key(...)` argument; anywhere else it is E_SYNTAX.
- A redefinition with the same name and the same layout does nothing. A different layout, or a core component name, gives E_COMPONENT_CONFLICT. Components are never deleted.
- In a hot reload (a reload or load of the same script) the layout of a script component may change: fields with the same name and type keep their value, new fields take their default value, and removed fields are dropped. A static component cannot be redefined.
- On a compile error or a conflict, no component is defined and the script is not loaded. On the first load, and on a reload without migration (one that adds new components and does not change layouts), if the component budget (1015) or a load error is hit midway through the list, the components before it stay defined; reloading the same script is a no-op for them. In a hot reload that changes a layout (migration), 1015 changes nothing: the old world stays as it is.
- `min` and `max` are applied only to protocol writes (`component.set`, `entity.spawn`, `component.add`); script writes are not clamped. `scene.load` treats them as editing constraints and does not apply them: a value of the right type outside the range (including a non-finite `f32`) is loaded, so a saved scene with values a script wrote can be reopened.
- A single-quoted string has no escapes: `'` and line breaks cannot be written.

## Input (`key`)

`key('left')` reads the matching key field of the input entity and returns a `bool`.

```v
@event on_tick(e) with Body {
    if key('left') {
        e.Body.vx = -5
    }
}
```

- Keys: `left right up down action restart`. The argument must be a single-quoted string literal and is resolved at compile time. An unknown name gives E_UNKNOWN_KEY (with the nearest name as `hint`); a non-literal argument (`key(x)`) gives E_TYPE. A single-quoted string is valid in this builtin's argument and in a `@component` attribute list; anywhere else it is E_SYNTAX.
- `Input` is not a core component (core ids do not shift). Like script components it is defined dynamically, with the layout `left right up down action restart` (all `bool`, default `false`). A script that uses `key` and is loaded with `script.load` defines `Input` if it does not exist yet. `@component Input { ... }` with the same layout is a no-op; with a different layout it is E_COMPONENT_CONFLICT (also on reload). Even if the script is reloaded or unloaded, `Input` and its values remain. A script that uses `key` and has a compile error still leaves `Input` defined, because it was defined before compilation (components are not deleted). If `Input` is already defined with a different layout, a script that uses `key` is rejected with E_COMPONENT_CONFLICT.
- The input entity is the lowest-indexed live entity that carries `Input`; if there is none, all keys are `false`. The key state is read once at the start of the script stage, from the tick-start state; an `Input` value written in a tick is visible in the next tick. Keys are written with `component.set`, so they enter the recording and are replayed.

## Cloning (`clone`)

- `clone(e)` is a command: at the next barrier, all components and field bits (including `prev_*`) of the template are copied to a new entity. `entity`-typed fields are copied as they are; if a field of the template points to the template itself, the copy also points to the template.
- `on_spawn` for the new entity runs in the script stage after the barrier, under the same rules as `spawn`.
- If the template is dead when the command is pushed, the handler is rolled back with E_DEAD_ENTITY. If the template dies before the barrier, or the world is full (E_CAPACITY), the command is rejected at the barrier: `script_rejected` increases and the error is written to the `script.errors` buffer. This error has no script attribution (`script: ''`, line 0): the command queue does not record which script a command came from. The error is visible in `script.errors` but not in the editor's Scripts panel.
- In a recording, the command's `entity` field is the template and the produced id is in the `value` field; if the id differs on replay, replay reports a divergence.

## Hot reload

You can edit the script file and reload it into the running simulation; the scene does not close.

- `script.reload {name}` reads the script again from its stored path. A script loaded from `source` has no path: resend it with `script.load`.
- A reload is atomic. If one of the loaded scripts cannot be compiled against the new layout, nothing changes; the error names the offending script's file.
- Only the layouts of script components can change on a reload. Core components (Transform, Body, Sprite, ...) never change, and components are never deleted.
- Migration (when a layout changes): fields with the same name and type keep their value; new fields start at 0 or null; the values of removed fields are dropped. Entity ids and the tick are preserved.
- Rejected cases:
  - 1008: a layout change or a new component definition is rejected while a recording is running; only a reload that changes code alone is allowed during a recording.
  - 1017: a layout change is rejected while an editor edit is in progress; only a reload that changes code alone is accepted.
  - 1015: rejected if the component budget is not enough; nothing changes.
- The file watcher polls the file every 250 ms and loads a change only after waiting one poll (so a file is not read half-written). On 1008 or 1017 it retries. After a compile error it waits until the file is saved again. If the file was deleted, the state shows "file missing" and the loaded version keeps running. If the file exists but cannot be read, a few polls are tried, and then it waits until the file is saved again. A rejected or waiting reload (1008, 1017, 1015, unreadable file) appears in the editor's Scripts panel as "waiting", together with its reason; `script.list` does not carry this state.
- The file watcher runs only in the editor, in `vcore run` and in `vcore play`; in headless mode, use `script.reload`.
- The Scripts panel in the editor and the Protocol menu are the counterparts of these: the panel shows the scripts' state, errors and reload; the menu makes the same calls.

Example: `examples/health/health.vs` and `examples/health/health_demo.vscene` (5000 circles, each with a `Health`). The command `v -gc none run bench/m6c_demo.v examples/health/health_demo.vscene` writes the scene.

## Limits

- There are no string literals. Double-quoted strings do not exist: `"` is a lexical error. Single-quoted strings are valid only in the `@component` attribute list and in `key(...)` arguments.
- There is no `spawn`: a script creates entities only by copying an existing one with `clone`.
- Number literals are f64. A component field is boxed according to its type when read, and converted to the field type when written. A value that cannot be converted (e.g. `bool` into an `f32` field) is a runtime error.

The reference section below is generated from the tables in `vscript/reference.v`. After changing a table, regenerate it with this command:

```
v -gc none -subsystem console -d regen_vscript_doc test vscript
```

<!-- vscript-reference:begin -->
## Reference

This section is generated from the `vscript/reference.v` tables; do not edit it by hand.

### Events

| Event | Description |
|---|---|
| `on_tick(e)` | For entities that have all the components in the `with` list, in dense row order of the first component. An empty `with` runs for all live entities (in index order). |
| `on_spawn(e)` | For entities spawned at this tick's barrier, in id order. |
| `on_collision(a, b)` | Collision from the contact list; delivered in both directions (a, b) and (b, a). The `with` filter applies to the first parameter and is checked separately in each direction. If the event buffer (`event_capacity`) fills up, the first N contacts in contact list order are kept; `dropped_events` (sim.physics_stats) counts the contacts dropped before deduplication. |

### Statements

| Syntax | Description |
|---|---|
| `x := expression` | Declares a new local. |
| `x = expression` | Assigns to a local. |
| `e.Component.field = expression` | Field write command; the value is converted to the field type. |
| `if condition { } else if condition { } else { }` | Conditional branch. |
| `for condition { }` | Repeats as long as the condition is true. |
| `for i in a .. b { }` | Range loop from a (included) to b (excluded). |
| `break / continue` | Leaves the innermost loop / starts the next iteration. |
| `return` | Returns from the handler. |
| `@component Name { field type @[min: 0, max: 100, unit: 'hp', desc: 'description', readonly] ... }` | Defines a script component; at top level, like `@event` blocks. Types are `f32 i32 bool entity symbol`, 1..16 fields, fields without separators. Attributes are optional; `min`/`max` only on `f32` and `i32` fields (they may be negative). The component is defined on load and is visible from later `with` and `e.Name.field` uses in the same file. A redefinition with the same layout is a no-op; a redefinition with a different layout, or with a core name, is E_COMPONENT_CONFLICT. On a hot reload the layout of a script component may change (a core component never changes); for that, the `@component` block must come before the component is used (E_REDEFINE_AFTER_USE). A file may contain only `@component` blocks. Single-quoted strings have no escapes: `'` and line breaks cannot be written, and `desc` and `unit` cannot contain them. |
| `builtin(...)` | A builtin call can be written as a statement; as a statement only builtin calls and field assignments are valid, and any other expression gives E_SYNTAX. |

### Expressions and precedence

| Precedence | Syntax | Description |
|---|---|---|
| 1 | `a \|\| b` | Logical or; short-circuit. Only the left operand must be a bool (otherwise E_TYPE); the right operand is not checked, and the result is the value of the right operand if the left one is false. |
| 2 | `a && b` | Logical and; short-circuit. Only the left operand must be a bool (otherwise E_TYPE); the right operand is not checked, and the result is the value of the right operand if the left one is true. |
| 3 | `a == b, a != b` | Equality. An f64 and an i32 are compared numerically; other values of different types are not equal (no error). |
| 4 | `a < b, a <= b, a > b, a >= b` | Comparison; the result is a bool. Numbers only (an f64 and an i32 are compared numerically). |
| 5 | `a + b, a - b` | Addition, subtraction. |
| 6 | `a * b, a / b, a % b` | Multiplication, division, remainder. Two i32 operands stay i32 (they wrap at 32 bits; division by zero is an error); any f64 operand makes the result f64. |
| 7 | `-a, !a` | Unary minus and not; their operand binds more tightly than `*`, `/` and `%`. |
| 8 | `e.Component.field` | Field access; binds the most tightly. |
| - | `number` | Number literal (f64). |
| - | `true, false` | Bool literals. |
| - | `nil` | Nil literal. |
| - | `(a + b)` | Parentheses; override precedence. |
| - | `x` | Local variable or event parameter; E_UNDECLARED if it is not declared. |
| - | `builtin(...)` | Builtin call; returns a value. |
| - | `end of line` | Line rule: a binary operator (and `.`) must be on the same line as the preceding expression to continue it; an operator at the start of a line ends the expression and is read as a new statement (`+ b` gives E_SYNTAX, and `- b` gives E_SYNTAX because an expression cannot be a statement). |

### Types

| Type | Description |
|---|---|
| number (f64) | Type of number literals and arithmetic results. NaN is canonicalized in every f64 result. |
| bool | Results of comparisons and logic; the `true` and `false` literals. |
| i32 | Integer type; used as the type of a component field. |
| entity | Entity value: the `e`, `a` and `b` parameters, and the arguments of `despawn`, `add`, `remove` and `has`. |
| symbol | Runtime label. The M6a script syntax has no symbol literal. |
| nil | No value; the `nil` literal and the return value of command builtins. |
| component field | When read, the value is boxed according to the field type. When written, the value is converted to the field type; a value that cannot be converted (e.g. `bool` into an `f32` field) is a runtime error, and the handler is rolled back atomically. |

### Builtins

| Id | Name | Arguments | Returns | Description |
|---|---|---|---|---|
| 0 | `abs` | number | number | Absolute value; the result is f64. (min, max, clamp, floor and sqrt also return f64; i32 arguments are converted to f64.) |
| 1 | `min` | number, number | number | The smaller one. |
| 2 | `max` | number, number | number | The larger one. |
| 3 | `clamp` | number, number, number | number | clamp(x, low, high): the value x is clamped to the range between low and high. |
| 4 | `floor` | number | number | Round down; the result is f64. |
| 5 | `sqrt` | number | number | Square root (correctly rounded, IEEE 754). |
| 6 | `dt` | - | number | Tick duration (seconds). |
| 7 | `tick` | - | number | Current tick number. |
| 8 | `despawn` | entity | nil | Deletes the entity (command; applied at the next barrier). |
| 9 | `add` | entity, component | nil | Adds a component to the entity (command). |
| 10 | `remove` | entity, component | nil | Removes a component from the entity (command). |
| 11 | `has` | entity, component | bool | Whether the entity has the component; based on the state at the start of the tick. |
| 12 | `log` | value | nil | Writes the value (and its line) to the VM log buffer; for the agent. If the buffer is full, the record is dropped and counted; this is not an error. If a handler ends with a runtime error, its field writes are rolled back, but the log records written up to that point remain (this is when they are most needed for diagnosis). |
| 13 | `key` | key name | bool | The relevant field of the input entity (the lowest-indexed live entity that carries `Input`); read from the tick-start state, from the mask built at the start of the script stage. If there is no input entity, `false`. The argument must be a single-quoted key name literal: `'left' 'right' 'up' 'down' 'action' 'restart'`; it is resolved at compile time (an unknown name is E_UNKNOWN_KEY, a non-literal is E_TYPE). The `Input` component is defined when a script that uses `key` is loaded and it does not exist yet. |
| 14 | `clone` | entity | nil | Clones the entity (command; applied at the next barrier). All components and field values of the template (including `prev_*`) are copied to the new entity as they are; `entity`-typed fields are copied as they are too, so if a field of the template points to the template itself, that field in the copy still points to the template, not to the copy. For the new entity, `on_spawn` runs in the script stage that follows the same barrier. If the template is dead, E_DEAD_ENTITY is written to the error buffer; if the world is full, E_CAPACITY is. |

### Error codes

| Code | Message template | Description |
|---|---|---|
| `E_SYNTAX` | `{what} expected, found {found}`<br>`expression expected, found {found}`<br>`end of statement expected, found {found}`<br>`invalid number {found}`<br>`unknown block {name}; only @event and @component exist`<br>`only @event and @component blocks are allowed at top level`<br>`empty script: at least one @event or @component expected`<br>`expression cannot be used as a statement; assignment or builtin call expected` | Structure that does not fit the grammar. The compiler skips to the end of the statement; extra errors in that range are suppressed. |
| `E_BAD_TOKEN` | `unexpected character '{char}'`<br>`strings are not supported`<br>`unclosed block comment`<br>`non-ASCII character`<br>`invalid token`<br>`unclosed string` | Lexical error. Double-quoted strings do not exist: `"` is rejected; single-quoted strings are valid only in the `@component` attribute list and in the `key(...)` argument; if one is not closed before the end of the line, this error is reported. |
| `E_UNKNOWN_COMPONENT` | `unknown component '{name}'` | Unregistered component name (in a `with` list or `e.Component`). `hint` suggests the nearest name. |
| `E_UNKNOWN_FIELD` | `component '{component}' has no field '{field}'` | Field that is not in the component schema. `hint` suggests the nearest name. |
| `E_READONLY` | `'{component}.{field}' is read-only` | Assignment to a field marked read-only in the schema. |
| `E_UNKNOWN_BUILTIN` | `unknown builtin '{name}'` | Call to a name that is not in the builtin list. `hint` suggests the nearest name. |
| `E_ARITY` | `{name} takes {expected} arguments, {given} given` | Wrong number of arguments in a builtin call. |
| `E_UNDECLARED` | `'{name}' is not defined`<br>`'{name}' is not defined; use ':=' for the first assignment` | Undeclared local. The first assignment is made with `:=`; it can also be a typo. |
| `E_SHADOW` | `'{name}' is already defined; pick another name or use '='` | A `:=` definition with the same name as a visible local or parameter (shadowing is forbidden in inner blocks too). Assign with `=` or pick another name. |
| `E_BAD_EVENT` | `unknown event '{name}'`<br>`{event} takes {expected} parameters, {given} given`<br>`component '{name}' is already in the 'with' list` | Wrong event name, a parameter count that does not match the event, or the same component appearing twice in the `with` list (the error shows at the second occurrence). |
| `E_OUTSIDE_LOOP` | `{keyword} outside a loop` | `break` and `continue` are valid only inside `for`. |
| `E_TOO_MANY_LOCALS` | `register limit exceeded (256); use fewer locals or less nesting in expressions` | Within a handler, the number of locals and temporaries exceeded 256. Reduce the locals or the nested expressions. |
| `E_TOO_MANY_CONSTS` | `constant table limit exceeded (65536)` | A chunk cannot use more than 65536 constants. |
| `E_TOO_MANY_FIELDS` | `field table limit exceeded (256 distinct fields)` | A chunk cannot use more than 256 distinct (component, field) pairs. |
| `E_JUMP_TOO_FAR` | `jump too long (at most 32768 instructions); shrink the block`<br>`loop body too long (at most 32767 instructions)` | The jump offset did not fit in the 16-bit sBx (forward at most 32768, backward at most 32767 instructions). |
| `E_TOO_DEEP` | `block nesting limit exceeded ({limit})`<br>`expression nesting limit exceeded ({limit})` | Expression nesting and block nesting are limited by separate counters; neither can exceed 256. |
| `E_BAD_COMPONENT` | `unknown field type '{name}'; valid types: f32, i32, bool, entity, symbol`<br>`field '{component}.{field}' is already defined`<br>`component '{component}' can have at most 16 fields`<br>`component '{component}' must have at least one field`<br>`unknown attribute '{name}'; valid: min, max, unit, desc, readonly`<br>`a range is only allowed on f32 and i32 fields: '{field}'`<br>`min is greater than max on field '{field}'`<br>`invalid component definition: {reason}` | `@component` definition is invalid: unknown field type, duplicate field, more than 16 fields or no fields at all, unknown attribute, `min`/`max` on a field other than `f32` or `i32`, `min > max`, or a bound outside the type range. If compilation fails, no component is defined. |
| `E_COMPONENT_CONFLICT` | `component '{name}' is already defined with a different layout; core components never change, and a script component's layout only changes when its script is reloaded; match the layout or pick a new name` | `@component` name already exists in the registry with a different layout (field name, type, order, range, unit, description or read-only flag); or the component is one of the core components; or within the same file the name is defined with two different layouts. Core components and `Input` never change. The layout of a script component changes only on a hot reload (`script.reload`, or `script.load` of an already loaded script); if another script declares the old layout, the reload is rejected with this error. Components are never deleted. Match the layout or pick a new name. A redefinition with the same layout does nothing. |
| `E_REDEFINE_AFTER_USE` | `component used before it is redefined; move the @component block above its uses` | During a reload a script component is being redefined, but it was already used with `e.Name.field` or `with Name` before its `@component` block in the same file. Those uses would be resolved against the old layout; move the block above them. |
| `E_UNKNOWN_KEY` | `unknown key '{name}'; valid: left, right, up, down, action, restart` | The `key()` argument is not one of `left right up down action restart`; the nearest name is suggested as `hint`. |
| `E_TYPE` | `the key() argument must be a single-quoted key name, for example key('left')`<br>`operand type mismatch` | At compile time: the `key()` argument is not a single-quoted string literal. At run time: arithmetic or comparison with a non-number operand; a non-bool condition (`if`, `for`, `!`; for `&&` and `||` only the left operand); field access on a value that is not an entity; or writing a value that cannot be converted to the field type (e.g. `bool` into an `f32` field, a fractional number into an `i32` field). |
| `E_DIV_ZERO` | `division by zero` | Run time. Raised only by `/` and `%` with two i32 operands; f64 division follows the IEEE rules. |
| `E_MISSING_COMPONENT` | `entity lacks the component` | Run time. The component of the field being read or written is not on the entity. |
| `E_DEAD_ENTITY` | `entity is not alive` | Run time. A field access, or `despawn`, `add` or `remove`, targeted an entity that is not alive. For `clone`, if the template is not alive when the command is pushed, the handler is rolled back; if it dies before the barrier (for example after a `despawn` in the same tick), the command is rejected and written to the error buffer. |
| `E_FUEL` | `instruction budget exhausted` | Run time. The handler call exceeded its instruction budget (each instruction counts as 1). An infinite loop produces this error. |
| `E_QUEUE_FULL` | `command queue is full` | Run time. The command queue is full; the handler is rolled back. |
| `E_BAD_PC` | `program counter outside the code (corrupt chunk)` | Run time. The program counter left the code (a hand-built chunk that ends without `ret` or jumps out); it never appears in compiler output. The handler is rolled back. |
| `E_CAPACITY` | `world capacity is full` | Run time. The world was at capacity when `clone` was applied at the barrier; no clone is created and the `script_rejected` counter increases. The handler is not rolled back (the command was valid when it was pushed). |

### Bytecode

| Name | Hex | Format | Meaning |
|---|---|---|---|
| `MOVE` | `0x01` | iABC | R[A] = R[B] |
| `LOADK` | `0x02` | iABx | R[A] = K[Bx] |
| `LOADNIL` | `0x03` | iABC | R[A .. A+B) = nil |
| `LOADBOOL` | `0x04` | iABC | R[A] = (B != 0) |
| `ADD` | `0x05` | iABC | R[A] = R[B] + R[C] |
| `SUB` | `0x06` | iABC | R[A] = R[B] - R[C] |
| `MUL` | `0x07` | iABC | R[A] = R[B] * R[C] |
| `DIV` | `0x08` | iABC | R[A] = R[B] / R[C] |
| `MOD` | `0x09` | iABC | R[A] = R[B] % R[C] |
| `NEG` | `0x0A` | iABC | R[A] = -R[B] |
| `NOT` | `0x0B` | iABC | R[A] = !R[B] |
| `EQ` | `0x0C` | iABC | R[A] = (R[B] == R[C]) |
| `LT` | `0x0D` | iABC | R[A] = (R[B] < R[C]) |
| `LE` | `0x0E` | iABC | R[A] = (R[B] <= R[C]) |
| `JMP` | `0x0F` | iAsBx | pc += sBx |
| `TEST` | `0x10` | iAsBx | if R[A] is false, pc += sBx (A must be a bool) |
| `GET_FIELD` | `0x11` | iABC | R[A] = fields[C](R[B]) |
| `SET_FIELD` | `0x12` | iABC | entity R[A], fields[B], value R[C]; writes to the command queue |
| `CALL_BUILTIN` | `0x13` | iABC | R[A] = builtin[B](R[A+1 ..= A+C]) |
| `RET` | `0xFF` | iABC | end of handler |
<!-- vscript-reference:end -->
