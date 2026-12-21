module vscript

import ecs
import math
import strconv

// Derleyici: üst düzey @event blokları ve deyimler (compiler.v devamı).

fn (mut c Compiler) decl() {
	at := c.cur
	c.advance()
	if c.lex.text(at) == '@component' {
		c.component_decl()
		return
	}
	if c.lex.text(at) != '@event' {
		c.syntax(at, .e_syntax, fill1(msg_unknown_block, 'ad', c.lex.text(at)))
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
			c.add_err(nt, .e_bad_event, fill1(msg_unknown_event, 'ad', ev_name), nearest(ev_name,
				event_names))
		}
	}

	c.locals.clear()
	for lp in c.loops {
		unsafe {
			lp.breaks.free()
			lp.conts.free()
		}
	}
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
			grow_push(mut c.locals, Local{c.lex.text(pt), 0})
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
		exp, got := nparams.str(), c.locals.len.str()
		c.add_err(nt, .e_bad_event, fill3(msg_event_params, 'olay', ev_name, 'beklenen', exp, 'verilen', got), '')
		unsafe {
			exp.free()
			got.free()
		}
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
					c.add_err(ct, .e_bad_event, fill1(msg_dup_with, 'ad', c.lex.text(ct)), '')
				} else {
					grow_push(mut with, id)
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
	grow_push(mut c.ch.handlers, Handler{
		event: ev
		with:  with
		entry: u32(entry)
		nregs: u16(c.max_reg)
		line:  at.line
	})
}

// '{' tüketilmiş olarak çağrılır, '}' ile biter.
fn (mut c Compiler) block() {
	c.block_depth++
	defer {
		c.block_depth--
	}
	if c.block_depth > max_block_depth {
		lim := max_block_depth.str()
		c.syntax(c.cur, .e_too_deep, fill1(msg_block_too_deep, 'sinir', lim))
		unsafe { lim.free() }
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
				c.add_err(t, .e_outside_loop, fill1(msg_outside_loop, 'anahtar', c.lex.text(t)), '')
			} else {
				j := c.emit_jump(.jmp, 0, t)
				if t.kind == .kw_break {
					grow_push(mut c.loops[c.loops.len - 1].breaks, j)
				} else {
					grow_push(mut c.loops[c.loops.len - 1].conts, j)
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
		ts := c.tok_str(c.cur)
		c.syntax(c.cur, .e_syntax, fill1(msg_stmt_end, 'bulunan', ts))
		unsafe { ts.free() }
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
	grow_push(mut c.locals, Local{c.lex.text(nt), c.scope})
}

fn (mut c Compiler) assign_local() {
	nt := c.cur
	c.advance()
	c.advance()
	name := c.lex.text(nt)
	slot := c.find_local(name)
	if slot < 0 {
		mut nr := Near{
			name: name
		}
		for l in c.locals {
			nr.offer(l.name)
		}
		c.add_err(nt, .e_undeclared, fill1(msg_undeclared_assign, 'ad', name), nr.result())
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
		grow_push(mut ends, c.emit_jump(.jmp, 0, t))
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
	grow_push(mut c.loops, Loop{})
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
	unsafe {
		lp.conts.free()
		lp.breaks.free()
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
	grow_push(mut c.locals, Local{c.lex.text(nt), c.scope})
	grow_push(mut c.locals, Local{'', c.scope})
	start := c.ch.code.len
	cond := c.alloc()
	c.emit_abc(.lt, cond, i, lim, t)
	j := c.emit_jump(.test, cond, t)
	c.release(cond)
	if c.expect(.lbrace, "'{'") {
		grow_push(mut c.loops, Loop{})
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
		unsafe {
			lp.conts.free()
			lp.breaks.free()
		}
	}
	c.end_scope()
}

// ---- @component ----

fn field_type_of(name string) ?ecs.FieldType {
	return match name {
		'f32' { ecs.FieldType.f32_ }
		'i32' { ecs.FieldType.i32_ }
		'bool' { ecs.FieldType.bool_ }
		'entity' { ecs.FieldType.entity }
		'symbol' { ecs.FieldType.symbol }
		else { none }
	}
}

// '@component' tüketilmiş olarak çağrılır: Ad { alan tip [@[öznitelik, ...]] ... }
fn (mut c Compiler) component_decl() {
	c.ncomp_decl++
	nt := c.cur
	if !c.expect(.ident, 'bileşen adı') || !c.expect(.lbrace, "'{'") {
		return
	}
	cname := c.lex.text(nt)
	nerr := c.errors.len
	// cname, alan adları ve öznitelik dizeleri kaynağa bakar; Chunk'a girerken own_schema kopyalar. fields yalnız geçicidir.
	mut fields := []ecs.FieldSchema{}
	defer {
		unsafe { fields.free() }
	}
	for c.cur.kind !in [.rbrace, .eof, .at_ident] {
		ft := c.cur
		if !c.expect(.ident, 'alan adı') {
			return
		}
		tt := c.cur
		if !c.expect(.ident, 'alan tipi') {
			return
		}
		fname := c.lex.text(ft)
		typ := field_type_of(c.lex.text(tt)) or {
			c.add_err(tt, .e_bad_component, fill1(msg_bad_field_type, 'ad', c.lex.text(tt)), '')
			ecs.FieldType.f32_
		}
		mut f := ecs.default_field(fname, typ)
		if c.cur.kind == .at_bracket {
			c.advance()
			if !c.attributes(mut f) {
				return
			}
			if f.min > f.max {
				c.add_err(ft, .e_bad_component, fill1(msg_range_order, 'alan', fname), '')
			}
		}
		if fields.any(it.name == fname) {
			c.add_err(ft, .e_bad_component, fill2(msg_dup_field, 'bileşen', cname, 'alan', fname), '')
		} else if fields.len >= ecs.max_fields {
			if fields.len == ecs.max_fields {
				c.add_err(ft, .e_bad_component, fill1(msg_too_many_comp_fields, 'bileşen', cname),
					'')
				grow_push(mut fields, f) // tek rapor için sınırın bir üstünde tutulur; aşağıda atılır
			}
		} else {
			grow_push(mut fields, f)
		}
	}
	if !c.expect(.rbrace, "'}'") {
		return
	}
	if fields.len == 0 {
		c.add_err(nt, .e_bad_component, fill1(msg_no_fields, 'bileşen', cname), '')
		return
	}
	// hata varsa kayıt denemesi çift hata üretmesin
	if c.errors.len > nerr {
		return
	}
	// Kalan geçerlilik denetimleri (tip aralıkları, sonluluk) kayıtla aynı kuraldır: boş bir kayıtta deneme tanımı.
	mut scratch := ecs.Registry{}
	defer {
		scratch.free()
	}
	scratch.define(cname, fields) or {
		c.add_err(nt, .e_bad_component, fill1(msg_bad_component, 'neden', err.msg()), '')
		return
	}
	cand := ecs.ComponentSchema{
		id:     c.reg.count() + u16(c.ch.components.len)
		name:   cname
		fields: fields
		script: true
	}
	if id := c.reg.find(cname) {
		old := c.reg.component(id) or { ecs.ComponentSchema{} }
		for p in c.seen {
			if p.name == cname {
				if !ecs.same_layout(p, cand) {
					c.add_err(nt, .e_component_conflict, fill1(msg_component_conflict, 'ad', cname), '')
				}
				return
			}
		}
		if c.redefine {
			grow_push(mut c.seen, ecs.ComponentSchema{
				...cand
				fields: fields.clone()
			})
		}
		if old.script && ecs.same_layout(old, cand) {
			return
		}
		// Input çekirdek değil ama düzeni sabittir: key() alan sırasına dayanır, yeniden yükleme de değiştiremez.
		if !old.script || !c.redefine || cname == ecs.input_name {
			c.add_err(nt, .e_component_conflict, fill1(msg_component_conflict, 'ad', cname), '')
		} else if id in c.used {
			c.add_err(nt, .e_redefine_after_use, msg_redefine_after_use, '')
		} else {
			grow_push(mut c.ch.redefined, ecs.ComponentSchema{
				...own_schema(cand)
				id: id
			})
		}
		return
	}
	for p in c.ch.components {
		if p.name == cname {
			if !ecs.same_layout(p, cand) {
				c.add_err(nt, .e_component_conflict, fill1(msg_component_conflict, 'ad', cname), '')
			}
			return
		}
	}
	if int(c.reg.count()) + c.ch.components.len >= ecs.max_components {
		why := 'bileşen üst sınırı aşıldı: ${ecs.max_components}'
		c.add_err(nt, .e_bad_component, fill1(msg_bad_component, 'neden', why), '')
		unsafe { why.free() }
		return
	}
	grow_push(mut c.ch.components, own_schema(cand))
}

// '@[' tüketilmiş olarak çağrılır, ']' ile biter. false: sözdizimi hatası (panik modunda).
fn (mut c Compiler) attributes(mut f ecs.FieldSchema) bool {
	for {
		kt := c.cur
		if !c.expect(.ident, 'öznitelik adı') {
			return false
		}
		key := c.lex.text(kt)
		match key {
			'readonly' {
				f.readonly = true
			}
			'min', 'max' {
				if !c.expect(.colon, "':'") {
					return false
				}
				neg := c.cur.kind == .minus
				if neg {
					c.advance()
				}
				vt := c.cur
				if !c.expect(.number, 'sayı') {
					return false
				}
				mut v := parse_num(c.lex.text(vt)) or { math.inf(1) }
				if math.is_inf(v, 0) || math.is_nan(v) {
					ts := c.tok_str(vt)
					c.add_err(vt, .e_syntax, fill1(msg_bad_number, 'bulunan', ts), '')
					unsafe { ts.free() }
					v = 0
				}
				if neg {
					v = -v
				}
				if f.typ != .f32_ && f.typ != .i32_ {
					c.add_err(kt, .e_bad_component, fill1(msg_range_type, 'alan', f.name), '')
				} else if key == 'min' {
					f.min = v
					f.ranged = true
				} else {
					f.max = v
					f.ranged = true
				}
			}
			'unit', 'desc' {
				if !c.expect(.colon, "':'") {
					return false
				}
				st := c.cur
				if !c.expect(.string_lit, 'string') {
					return false
				}
				text := c.lex.text(st)
				if key == 'unit' {
					// Kaynağa bakan görünüm; component_decl sonunda own_schema kopyalar.
						f.unit = unsafe { tos(text.str + 1, text.len - 2) }
				} else {
					f.desc = unsafe { tos(text.str + 1, text.len - 2) }
				}
			}
			else {
				c.add_err(kt, .e_bad_component, fill1(msg_unknown_attr, 'ad', key), nearest(key, attr_keys))
				// bilinmeyen anahtarın ': değer' kısmını atla; ayrıştırma sağlam kalsın
				if c.cur.kind == .colon {
					c.advance()
					if c.cur.kind == .minus {
						c.advance()
					}
					if c.cur.kind in [.number, .string_lit, .ident] {
						c.advance()
					}
				}
			}
		}
		if c.cur.kind != .comma {
			break
		}
		c.advance()
	}
	return c.expect(.rbracket, "']'")
}

// nearest için sabit aday listesi (satır içi dizi her hatada V heap'te ayrılırdı).
const attr_keys = ['min', 'max', 'unit', 'desc', 'readonly']
