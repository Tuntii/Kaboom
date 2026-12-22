module vscript

// Compiler: Pratt expression parser, field access and builtin calls.

import strconv

fn infix_bp(k TokKind) int {
	return match k {
		.or_or { 1 }
		.and_and { 2 }
		.eq_eq, .bang_eq { 3 }
		.lt, .le, .gt, .ge { 4 }
		.plus, .minus { 5 }
		.star, .slash, .percent { 6 }
		else { 0 }
	}
}

fn (mut c Compiler) expr(min_bp int) int {
	return c.expr_bp(min_bp, false)
}

// Returns the result register: the local's own register (no copy) if it is a local, otherwise the temporary on top.
// can_assign is only at statement level: in `x.C.f = ...` it becomes SET_FIELD there.
fn (mut c Compiler) expr_bp(min_bp int, can_assign bool) int {
	c.expr_depth++
	defer {
		c.expr_depth--
	}
	if c.expr_depth > max_expr_depth {
		lim := max_expr_depth.str()
		c.syntax(c.cur, .e_too_deep, fill1(msg_expr_too_deep, 'limit', lim))
		unsafe { lim.free() }
		return c.alloc()
	}
	mut left := c.prefix()
	// a line break ends the expression: a binary operator must be at the end of the previous line
	for c.cur.line == c.prev.line {
		k := c.cur.kind
		if k == .dot {
			left = c.field(left, can_assign)
			if can_assign && c.assigned {
				return left
			}
			continue
		}
		bp := infix_bp(k)
		if bp <= min_bp {
			break
		}
		op := c.cur
		c.advance()
		if k in [.and_and, .or_or] {
			left = c.logical(left, k, bp, op)
			continue
		}
		right := c.expr(bp)
		c.release(right)
		c.release(left)
		dst := c.alloc()
		match k {
			.plus {
				c.emit_abc(.add, dst, left, right, op)
			}
			.minus {
				c.emit_abc(.sub, dst, left, right, op)
			}
			.star {
				c.emit_abc(.mul, dst, left, right, op)
			}
			.slash {
				c.emit_abc(.div, dst, left, right, op)
			}
			.percent {
				c.emit_abc(.mod, dst, left, right, op)
			}
			.eq_eq {
				c.emit_abc(.eq, dst, left, right, op)
			}
			.lt {
				c.emit_abc(.lt, dst, left, right, op)
			}
			.le {
				c.emit_abc(.le, dst, left, right, op)
			}
			// no GT/GE: the operands are swapped
			.gt {
				c.emit_abc(.lt, dst, right, left, op)
			}
			.ge {
				c.emit_abc(.le, dst, right, left, op)
			}
			else {
				c.emit_abc(.eq, dst, left, right, op)
				c.emit_abc(.not, dst, dst, 0, op)
			}
		}

		left = dst
	}
	return left
}

// Number text (may contain '_' separators); the temporary copy is freed.
fn parse_num(s string) !f64 {
	if !s.contains('_') {
		return strconv.atof64(s)
	}
	t := s.replace('_', '')
	defer {
		unsafe { t.free() }
	}
	return strconv.atof64(t)
}

fn (mut c Compiler) prefix() int {
	t := c.cur
	match t.kind {
		.number {
			c.advance()
			x := parse_num(c.lex.text(t)) or {
				ts := c.tok_str(t)
				c.syntax(t, .e_syntax, fill1(msg_bad_number, 'found', ts))
				unsafe { ts.free() }
				0.0
			}
			return c.load_const(val_f64(x), t)
		}
		.kw_true, .kw_false, .kw_nil {
			c.advance()
			dst := c.alloc()
			if t.kind == .kw_nil {
				c.emit_abc(.loadnil, dst, 1, 0, t)
			} else {
				c.emit_abc(.loadbool, dst, if t.kind == .kw_true { 1 } else { 0 }, 0, t)
			}
			return dst
		}
		.lparen {
			c.advance()
			r := c.expr(0)
			c.expect(.rparen, "')'")
			return r
		}
		.minus, .bang {
			c.advance()
			r := c.expr(unary_bp)
			c.release(r)
			dst := c.alloc()
			c.emit_abc(if t.kind == .minus { Opcode.neg } else { Opcode.not }, dst, r, 0, t)
			return dst
		}
		.ident {
			c.advance()
			if c.cur.kind == .lparen {
				return c.call(t)
			}
			name := c.lex.text(t)
			slot := c.find_local(name)
			if slot >= 0 {
				return slot
			}
			mut nr := Near{
				name: name
			}
			for l in c.locals {
				nr.offer(l.name)
			}
			c.add_err(t, .e_undeclared, fill1(msg_undeclared, 'name', name), nr.result())
			return c.alloc()
		}
		else {
			ts := c.tok_str(t)
			c.syntax(t, .e_syntax, fill1(msg_expr_expected, 'found', ts))
			unsafe { ts.free() }
			return c.alloc()
		}
	}
}

// a && b: if a is false, b is skipped; a || b: with NOT + TEST, b is skipped when a is true.
fn (mut c Compiler) logical(left int, k TokKind, bp int, op Token) int {
	dst := c.to_next(left, op)
	mut j := 0
	if k == .or_or {
		t := c.alloc()
		c.emit_abc(.not, t, dst, 0, op)
		j = c.emit_jump(.test, t, op)
		c.release(t)
	} else {
		j = c.emit_jump(.test, dst, op)
	}
	r := c.expr(bp)
	if r != dst {
		c.emit_abc(.move, dst, r, 0, op)
	}
	c.release(r)
	c.patch(j, c.ch.code.len, op)
	return dst
}

// obj.Component.field: the name is resolved from the registry at compile time and enters the field table.
fn (mut c Compiler) field(obj int, can_assign bool) int {
	c.advance()
	ct := c.cur
	if !c.expect(.ident, 'component name') {
		return obj
	}
	if !c.expect(.dot, "'.'") {
		return obj
	}
	ft := c.cur
	if !c.expect(.ident, 'field name') {
		return obj
	}
	mut fidx := 0
	mut readonly := false
	if cid := c.find_comp(ct) {
		s := c.comp_schema(cid)
		fname := c.lex.text(ft)
		if fi := s.field_index(fname) {
			readonly = s.fields[fi].readonly
			fidx = c.field_ref(cid, fi, s.fields[fi].typ, ft)
		} else {
			mut nr := Near{
				name: fname
			}
			for f in s.fields {
				nr.offer(f.name)
			}
			c.add_err(ft, .e_unknown_field, fill2(msg_unknown_field, 'component', s.name, 'field', fname), nr.result())
		}
	}
	if can_assign && c.cur.kind == .eq {
		if readonly {
			c.add_err(ft, .e_readonly, fill2(msg_readonly, 'component', c.lex.text(ct), 'field', c.lex.text(ft)), '')
		}
		c.advance()
		v := c.expr(0)
		c.emit_abc(.set_field, obj, fidx, v, ft)
		c.assigned = true
		return obj
	}
	c.release(obj)
	dst := c.alloc()
	c.emit_abc(.get_field, dst, obj, fidx, ft)
	return dst
}

// Arguments go to consecutive registers from base+1; the result is in base.
fn (mut c Compiler) call(nt Token) int {
	name := c.lex.text(nt)
	mut id := -1
	for i, b in builtins {
		if b.name == name {
			id = i
			break
		}
	}
	if id < 0 {
		mut nr := Near{
			name: name
		}
		for b in builtins {
			nr.offer(b.name)
		}
		c.add_err(nt, .e_unknown_builtin, fill1(msg_unknown_builtin, 'name', name), nr.result())
	}
	c.advance()
	base := c.alloc()
	mut argc := 0
	if c.cur.kind != .rparen {
		for {
			if id >= 0 && builtins[id].key_arg && argc == 0 {
				kt := c.cur
				if kt.kind == .string_lit {
					// Source slice (no copy; the source lives for the whole compile); the closing quote was checked by the lexer.
					kname := c.lex.src.substr_unsafe(int(kt.start) + 1, int(kt.start + kt.len) - 1)
					c.advance()
					kidx := input_keys.index(kname)
					if kidx < 0 {
						mut nr := Near{
							name: kname
						}
						for k in input_keys {
							nr.offer(k)
						}
						c.add_err(kt, .e_unknown_key, fill1(msg_unknown_key, 'name', kname), nr.result())
					}
					c.load_const(val_i32(i32(if kidx < 0 { 0 } else { kidx })), kt)
				} else {
					c.to_next(c.expr(0), nt)
					c.add_err(kt, .e_type, msg_key_literal, '')
				}
			} else if id >= 0 && builtins[id].comp_arg && argc == 1 {
				ct := c.cur
				if !c.expect(.ident, 'component name') {
					return base
				}
				cid := c.find_comp(ct) or { 0 }
				c.load_const(val_i32(i32(cid)), ct)
			} else {
				c.to_next(c.expr(0), nt)
			}
			argc++
			if c.cur.kind != .comma {
				break
			}
			c.advance()
		}
	}
	if !c.expect(.rparen, "')'") {
		return base
	}
	if id >= 0 && argc != builtins[id].arity {
		exp, got := builtins[id].arity.str(), argc.str()
		c.add_err(nt, .e_arity, fill3(msg_arity, 'name', name, 'expected', exp, 'given', got), '')
		unsafe {
			exp.free()
			got.free()
		}
	}
	c.free_reg = base + 1
	c.emit_abc(.call_builtin, base, if id < 0 { 0 } else { id }, argc, nt)
	return base
}
