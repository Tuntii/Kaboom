module vscript

// Derleyici: üst düzey @event blokları ve deyimler (compiler.v devamı).

fn (mut c Compiler) decl() {
	at := c.cur
	c.advance()
	if c.lex.text(at) != '@event' {
		c.syntax(at, .e_syntax, fill(msg_unknown_block, 'ad', c.lex.text(at)))
		return
	}
	nt := c.cur
	if !c.expect(.ident, 'olay adı') {
		return
	}
	ev_name := c.lex.text(nt)
	mut ev := Event.on_tick
	mut nparams := 1
	match ev_name {
		'on_tick' {}
		'on_spawn' {
			ev = .on_spawn
		}
		'on_collision' {
			ev = .on_collision
			nparams = 2
		}
		else {
			nparams = -1
			c.add_err(nt, .e_bad_event, fill(msg_unknown_event, 'ad', ev_name), nearest(ev_name,
				event_names))
		}
	}

	c.locals.clear()
	c.loops.clear()
	c.free_reg, c.max_reg, c.scope = 0, 0, 0
	if !c.expect(.lparen, "'('") {
		return
	}
	if c.cur.kind != .rparen {
		for {
			pt := c.cur
			if !c.expect(.ident, 'parametre adı') {
				return
			}
			c.check_shadow(pt)
			c.alloc()
			c.locals << Local{c.lex.text(pt), 0}
			if c.cur.kind != .comma {
				break
			}
			c.advance()
		}
	}
	if !c.expect(.rparen, "')'") {
		return
	}
	if nparams >= 0 && c.locals.len != nparams {
		c.add_err(nt, .e_bad_event, fill(msg_event_params, 'olay', ev_name, 'beklenen', nparams.str(),
			'verilen', c.locals.len.str()), '')
	}
	mut with := []u16{}
	if c.cur.kind == .kw_with {
		c.advance()
		for {
			ct := c.cur
			if !c.expect(.ident, 'bileşen adı') {
				return
			}
			if id := c.find_comp(ct) {
				if id in with {
					c.add_err(ct, .e_bad_event, fill(msg_dup_with, 'ad', c.lex.text(ct)), '')
				} else {
					with << id
				}
			}
			if c.cur.kind != .comma {
				break
			}
			c.advance()
		}
	}
	if !c.expect(.lbrace, "'{'") {
		return
	}
	entry := c.ch.code.len
	c.block()
	c.emit_abc(.ret, 0, 0, 0, c.prev)
	c.ch.handlers << Handler{
		event: ev
		with:  with
		entry: u32(entry)
		nregs: u16(c.max_reg)
		line:  at.line
	}
}

// '{' tüketilmiş olarak çağrılır, '}' ile biter.
fn (mut c Compiler) block() {
	c.block_depth++
	defer {
		c.block_depth--
	}
	if c.block_depth > max_block_depth {
		c.syntax(c.cur, .e_too_deep, fill(msg_block_too_deep, 'sinir', max_block_depth.str()))
		return
	}
	c.scope++
	for c.cur.kind !in [.rbrace, .eof, .at_ident] {
		before := c.cur.start
		c.statement()
		if c.panic_mode {
			c.sync()
		}
		// sigorta: hiçbir yol ilerlemeden dönmemeli, dönerse sonsuz döngü yerine token atla
		if c.cur.start == before && c.cur.kind !in [.rbrace, .eof, .at_ident] {
			c.advance()
		}
	}
	c.expect(.rbrace, "'}'")
	c.end_scope()
}

fn (mut c Compiler) statement() {
	t := c.cur
	match t.kind {
		.kw_if {
			c.advance()
			c.if_stmt(t)
		}
		.kw_for {
			c.advance()
			c.for_stmt(t)
		}
		.kw_break, .kw_continue {
			c.advance()
			if c.loops.len == 0 {
				c.add_err(t, .e_outside_loop, fill(msg_outside_loop, 'anahtar', c.lex.text(t)), '')
			} else {
				j := c.emit_jump(.jmp, 0, t)
				if t.kind == .kw_break {
					c.loops[c.loops.len - 1].breaks << j
				} else {
					c.loops[c.loops.len - 1].conts << j
				}
			}
		}
		.kw_return {
			c.advance()
			c.emit_abc(.ret, 0, 0, 0, t)
		}
		else {
			nk := if t.kind == .ident { c.peek_kind() } else { TokKind.eof }
			if nk == .colon_eq {
				c.decl_local()
			} else if nk == .eq {
				c.assign_local()
			} else {
				c.expr_stmt()
			}
		}
	}

	c.free_reg = c.locals.len
	if !c.panic_mode && c.cur.kind !in [.rbrace, .eof] && c.cur.line == c.prev.line {
		c.syntax(c.cur, .e_syntax, fill(msg_stmt_end, 'bulunan', c.tok_str(c.cur)))
	}
}

fn (mut c Compiler) decl_local() {
	nt := c.cur
	c.advance()
	c.advance()
	c.check_shadow(nt)
	// yeni yerelin kayıtçısı yoksa hata değişken adında görünür, başlatıcıda değil
	if c.locals.len >= max_regs {
		c.syntax(nt, .e_too_many_locals, msg_too_many_locals)
	}
	c.to_next(c.expr(0), nt)
	c.locals << Local{c.lex.text(nt), c.scope}
}

fn (mut c Compiler) assign_local() {
	nt := c.cur
	c.advance()
	c.advance()
	name := c.lex.text(nt)
	slot := c.find_local(name)
	if slot < 0 {
		c.add_err(nt, .e_undeclared, fill(msg_undeclared_assign, 'ad', name), nearest(name,
			c.locals.map(it.name)))
	}
	r := c.expr(0)
	if slot >= 0 && slot != r {
		c.emit_abc(.move, slot, r, 0, nt)
	}
}

// Deyim olarak yalnız alan ataması ya da yerleşik çağrı anlamlıdır.
fn (mut c Compiler) expr_stmt() {
	t := c.cur
	c.assigned = false
	n, nerr := c.ch.code.len, c.errors.len
	r := c.expr_bp(0, true)
	// ifadede zaten hata varsa ikinci bir hata eklenmez
	if c.assigned || c.panic_mode || c.errors.len > nerr {
		return
	}
	if c.ch.code.len > n {
		last := c.ch.code[c.ch.code.len - 1]
		if decode_op(last) == .call_builtin && int(arg_a(last)) == r {
			return
		}
	}
	c.syntax(t, .e_syntax, msg_expr_stmt)
}

// else-if zinciri döngüyle: uzun zincir özyineleme derinliği yaratmasın.
fn (mut c Compiler) if_stmt(t Token) {
	mut ends := []int{}
	for {
		ct := c.cur
		r := c.expr(0)
		j := c.emit_jump(.test, r, ct)
		c.release(r)
		if !c.expect(.lbrace, "'{'") {
			return
		}
		c.block()
		if c.cur.kind != .kw_else {
			c.patch(j, c.ch.code.len, t)
			break
		}
		c.advance()
		ends << c.emit_jump(.jmp, 0, t)
		c.patch(j, c.ch.code.len, t)
		if c.cur.kind == .kw_if {
			c.advance()
			continue
		}
		if c.expect(.lbrace, "'{'") {
			c.block()
		}
		break
	}
	for e in ends {
		c.patch(e, c.ch.code.len, t)
	}
}

fn (mut c Compiler) for_stmt(t Token) {
	if c.cur.kind == .ident && c.peek_kind() == .kw_in {
		c.for_range(t)
		return
	}
	start := c.ch.code.len
	ct := c.cur
	r := c.expr(0)
	j := c.emit_jump(.test, r, ct)
	c.release(r)
	if !c.expect(.lbrace, "'{'") {
		return
	}
	c.loops << Loop{}
	c.block()
	lp := c.loops.pop()
	for k in lp.conts {
		c.patch(k, start, t)
	}
	c.emit_loop(start, t)
	c.patch(j, c.ch.code.len, t)
	for k in lp.breaks {
		c.patch(k, c.ch.code.len, t)
	}
}

// for i in a .. b: [a, b) aralığı, adım 1. i ve gizli üst sınır döngü kapsamında yereldir;
// continue artırmaya atlar.
fn (mut c Compiler) for_range(t Token) {
	nt := c.cur
	c.advance()
	c.advance()
	c.check_shadow(nt)
	// döngü değişkeni, gizli üst sınır ve koşul geçicisi için 3 kayıtçı gerekir (decl_local ile aynı konum)
	if c.locals.len + 3 > max_regs {
		c.syntax(nt, .e_too_many_locals, msg_too_many_locals)
	}
	i := c.to_next(c.expr(0), nt)
	if !c.expect(.dotdot, "'..'") {
		return
	}
	lim := c.to_next(c.expr(0), nt)
	c.scope++
	c.locals << Local{c.lex.text(nt), c.scope}
	c.locals << Local{'', c.scope}
	start := c.ch.code.len
	cond := c.alloc()
	c.emit_abc(.lt, cond, i, lim, t)
	j := c.emit_jump(.test, cond, t)
	c.release(cond)
	if c.expect(.lbrace, "'{'") {
		c.loops << Loop{}
		c.block()
		lp := c.loops.pop()
		for k in lp.conts {
			c.patch(k, c.ch.code.len, t)
		}
		one := c.load_const(val_f64(1), t)
		c.emit_abc(.add, i, i, one, t)
		c.release(one)
		c.emit_loop(start, t)
		c.patch(j, c.ch.code.len, t)
		for k in lp.breaks {
			c.patch(k, c.ch.code.len, t)
		}
	}
	c.end_scope()
}
