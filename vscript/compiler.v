module vscript

import ecs

// Yerleşik: listedeki sıra builtin id'sidir (CALL_BUILTIN B). VM ve dil belgesi aynı listeyi kullanır;
// id kararlıdır, yeni yerleşik yalnız sona eklenir.
pub struct Builtin {
pub:
	name     string
	arity    int
	comp_arg bool // 2. argüman bileşen adı: i32 bileşen id sabitine derlenir
	key_arg  bool // 1. argüman tek tırnaklı tuş adı: i32 input_keys indeksi sabitine derlenir
}

pub const builtins = [
	Builtin{
		name:  'abs'
		arity: 1
	},
	Builtin{
		name:  'min'
		arity: 2
	},
	Builtin{
		name:  'max'
		arity: 2
	},
	Builtin{
		name:  'clamp'
		arity: 3
	},
	Builtin{
		name:  'floor'
		arity: 1
	},
	Builtin{
		name:  'sqrt'
		arity: 1
	},
	Builtin{
		name:  'dt'
		arity: 0
	},
	Builtin{
		name:  'tick'
		arity: 0
	},
	Builtin{
		name:  'despawn'
		arity: 1
	},
	Builtin{
		name:     'add'
		arity:    2
		comp_arg: true
	},
	Builtin{
		name:     'remove'
		arity:    2
		comp_arg: true
	},
	Builtin{
		name:     'has'
		arity:    2
		comp_arg: true
	},
	Builtin{
		name:  'log'
		arity: 1
	},
	Builtin{
		name:    'key'
		arity:   1
		key_arg: true
	},
	Builtin{
		name:  'clone'
		arity: 1
	},
]

// key() tuş adları; bit i (Vm.input_mask) ve Input bileşeninin i. alanı input_keys[i]'dir (ecs.input_fields ile aynı sıra).
pub const input_keys = ['left', 'right', 'up', 'down', 'action', 'restart']

const event_names = ['on_tick', 'on_spawn', 'on_collision']
const max_regs = 256
// İç içe blok ve ifade sınırları (ayrı sayaçlar): derin özyineleme yığını taşırmasın.
const max_block_depth = 256
const max_expr_depth = 256
// Tekli operatörün işleneni: yalnız '.' ondan sıkı bağlar.
const unary_bp = 6

struct Local {
	name  string // '' = gizli (for aralığının üst sınırı), adla bulunmaz
	depth int
}

struct Loop {
mut:
	breaks []int
	conts  []int
}

// Tek geçiş: token akışından doğrudan bytecode. Kayıtçılar yığın gibi: yerel i = kayıtçı i,
// geçiciler yerellerin üstünde; her deyim sonunda free_reg yerel sayısına döner.
struct Compiler {
	reg &ecs.Registry
mut:
	lex        Lexer
	cur        Token
	prev       Token
	ch         Chunk
	errors     []CompileError
	panic_mode bool
	err_pos    u32 // panik başlatan tokenın konumu; sync bunun ötesindeki satır başında durur
	locals     []Local
	scope      int
	free_reg   int
	max_reg    int
	loops      []Loop
	block_depth int
	expr_depth  int
	assigned   bool
	kmap       map[u64]int
	ncomp_decl int // @component blok sayısı (kayıtta zaten olanlar dahil)
	redefine   bool  // CompileOpts.redefine
	seen       []ecs.ComponentSchema // bu dosyada kayıttaki adla bildirilen bloklar (yalnız redefine kipi)
	used       []u16 // kayıttan çözülen bileşen id'leri (yalnız redefine kipinde tutulur)
}

pub struct CompileOpts {
pub:
	// true: düzeni değişen mevcut betik bileşeni E_COMPONENT_CONFLICT yerine Chunk.redefined'a girer (sıcak yeniden yükleme).
	redefine bool
}

fn new_compiler(src string, reg &ecs.Registry) Compiler {
	// Kod, satır ve sütun dizileri buyruk başına birer öğe taşır; tahmin kaynak baytı + pay (aşılırsa dizi büyür).
	mut ch := Chunk{
		code:     []u32{cap: src.len + 32}
		lines:    []u32{cap: src.len + 32}
		cols:     []u32{cap: src.len + 32}
		consts:   []Value{cap: src.len / 2 + 8}
		fields:   []FieldRef{cap: 16}
		handlers: []Handler{cap: 4}
	}
	return Compiler{
		reg:    unsafe { reg } // Compiler yalnız compile süresince yaşar
		lex:    new_lexer(src)
		ch:     ch
		errors: []CompileError{cap: max_errors}
		locals: []Local{cap: 16}
		loops:  []Loop{cap: 4}
		used:   []u16{cap: 8}
		seen:   []ecs.ComponentSchema{cap: 4}
	}
}

// Derleme tick dışında çalışır; chunk dizileri V dizileridir. name şimdilik kullanılmaz
// (hata nesnesine dosya adını çağıran ekler).
pub fn compile(name string, src string, reg &ecs.Registry) CompileResult {
	return compile_with(name, src, reg, CompileOpts{})
}

pub fn compile_with(name string, src string, reg &ecs.Registry, opts CompileOpts) CompileResult {
	mut c := new_compiler(src, reg)
	c.redefine = opts.redefine
	defer {
		c.free_scratch()
	}
	c.advance()
	for c.cur.kind != .eof && c.errors.len < max_errors {
		if c.cur.kind == .at_ident {
			c.decl()
		} else {
			c.syntax(c.cur, .e_syntax, msg_top_level)
		}
		if c.panic_mode {
			for c.cur.kind !in [.at_ident, .eof] {
				c.advance()
			}
			c.panic_mode = false
		}
	}
	if c.errors.len == 0 && c.ch.handlers.len == 0 && c.ncomp_decl == 0 {
		c.syntax(c.cur, .e_syntax, msg_empty_script)
	}
	if c.errors.len > 0 {
		c.free_chunk_parts()
		return CompileResult{
			errors: c.errors
		}
	}
	unsafe { c.errors.free() }
	return CompileResult{
		chunk: c.ch
	}
}

// Derleyicinin geçici dizileri (sonuca girmeyenler). seen yalnız kaynağa bakan dizeler taşır: yalnız diziler bırakılır.
fn (mut c Compiler) free_scratch() {
	unsafe {
		c.locals.free()
		for lp in c.loops {
			lp.breaks.free()
			lp.conts.free()
		}
		c.loops.free()
		c.kmap.free()
		for s in c.seen {
			s.fields.free()
		}
		c.seen.free()
		c.used.free()
	}
}

// Hata yolunda: yarım kalmış chunk'ın tüm V heap'i (sonuç yalnız hata taşır).
fn (mut c Compiler) free_chunk_parts() {
	unsafe {
		for cs in c.ch.components {
			free_owned_schema(cs)
		}
		c.ch.components.free()
		for cs in c.ch.redefined {
			free_owned_schema(cs)
		}
		c.ch.redefined.free()
		for h in c.ch.handlers {
			h.with.free()
		}
		c.ch.handlers.free()
		c.ch.code.free()
		c.ch.consts.free()
		c.ch.fields.free()
		c.ch.lines.free()
		c.ch.cols.free()
	}
}

// Kendi dizelerine sahip bileşen şeması (own_schema çıktısı) tamamen bırakılır.
fn free_owned_schema(cs ecs.ComponentSchema) {
	unsafe {
		cs.name.free()
		for f in cs.fields {
			f.name.free()
			f.unit.free()
			f.desc.free()
		}
		cs.fields.free()
	}
}

// Kaynağa bakan dizeleri V heap kopyalarına çevirir: Chunk'a girecek şemalar kaynaktan ve derleyiciden bağımsız olmalı.
fn own_schema(cs ecs.ComponentSchema) ecs.ComponentSchema {
	mut fields := []ecs.FieldSchema{cap: cs.fields.len}
	for f in cs.fields {
		grow_push(mut fields, ecs.FieldSchema{
			...f
			name: f.name.clone()
			unit: f.unit.clone()
			desc: f.desc.clone()
		})
	}
	return ecs.ComponentSchema{
		...cs
		name:   cs.name.clone()
		fields: fields
	}
}

// -gc none altında dizi büyümesi eski tamponu sızdırır: diziler new_compiler'da kaynak boyutuna göre önceden ayrılır
// ve bu yol yalnız tahmin aşılırsa çalışır.
// shortcut: tahmin aşılınca eski tampon sızar (yalnız olağandışı büyük betik); gerekirse elle büyütüp eskiyi bırak.
fn grow_push[T](mut a []T, v T) {
	a << v
}

// ---- token ve hata ----

fn (mut c Compiler) advance() {
	c.prev = c.cur
	for {
		c.cur = c.lex.next()
		if c.cur.kind != .error {
			return
		}
		c.syntax(c.cur, .e_bad_token, c.lex.error_message(c.cur))
	}
}

fn (c &Compiler) peek_kind() TokKind {
	mut l := c.lex
	return l.next().kind
}

fn (c &Compiler) tok_str(t Token) string {
	return if t.kind == .eof { 'dosya sonu' } else { "'${c.lex.text(t)}'" }
}

// Anlam hatası: ayrıştırma sağlam kalır, panik moduna girilmez.
fn (mut c Compiler) add_err(t Token, code ErrCode, msg string, hint string) {
	if c.panic_mode || c.errors.len >= max_errors {
		// Atılan ileti ve ipucu çağıranın V heap dizeleridir (sabitler bırakılmaz).
		unsafe {
			msg.free()
			hint.free()
		}
		return
	}
	grow_push(mut c.errors, CompileError{
		line:    t.line
		col:     t.col
		len:     t.len
		code:    code
		message: msg
		hint:    hint
	})
}

// Sözdizimi hatası: deyim sınırına kadar sonraki hatalar susturulur.
fn (mut c Compiler) syntax(t Token, code ErrCode, msg string) {
	if !c.panic_mode {
		c.err_pos = t.start
	}
	c.add_err(t, code, msg, '')
	c.panic_mode = true
}

fn (mut c Compiler) expect(k TokKind, what string) bool {
	if c.cur.kind == k {
		c.advance()
		return true
	}
	ts := c.tok_str(c.cur)
	c.syntax(c.cur, .e_syntax, fill2(msg_expect, 'ne', what, 'bulunan', ts))
	unsafe { ts.free() }
	return false
}

// Panik sonrası: aynı derinlikteki '}'a, yeni satırdaki deyime ya da '@'a kadar atla.
// Hata tokenının kendisi satır başındaysa tüketilir; yoksa aynı deyim sonsuza dek tekrar ederdi.
fn (mut c Compiler) sync() {
	mut depth := 0
	for c.cur.kind != .eof {
		k := c.cur.kind
		if k == .at_ident || (depth == 0 && k == .rbrace) {
			break
		}
		if depth == 0 && c.cur.start > c.err_pos && c.cur.line > c.prev.line {
			break
		}
		if k == .lbrace {
			depth++
		} else if k == .rbrace {
			depth--
		}
		c.advance()
	}
	// dosya sonunda panik açık kalır: kapanmayan her blok için ayrı "'}' bekleniyor" üretilmesin
	if c.cur.kind != .eof {
		c.panic_mode = false
	}
}

// Levenshtein mesafesi, yığın dizisiyle (strings.levenshtein_distance her çağrıda V heap dizisi ayırıp sızdırır).
// 63 bayttan uzun adlar için sınırı aşan büyük bir değer döner (öneri verilmez).
fn edit_distance(a string, b string) int {
	if a.len > 63 || b.len > 63 {
		return 1000
	}
	mut row := [64]int{}
	for j in 0 .. b.len + 1 {
		row[j] = j
	}
	for i in 1 .. a.len + 1 {
		mut prev := row[0]
		row[0] = i
		for j in 1 .. b.len + 1 {
			tmp := row[j]
			cost := if a[i - 1] == b[j - 1] { 0 } else { 1 }
			mut best := prev + cost
			if row[j] + 1 < best {
				best = row[j] + 1
			}
			if row[j - 1] + 1 < best {
				best = row[j - 1] + 1
			}
			row[j] = best
			prev = tmp
		}
	}
	return row[b.len]
}

// En yakın aday: öneriler tek tek sunulur (aday dizisi ayrılmaz); sonuç çağıranın V heap kopyasıdır.
struct Near {
	name string
mut:
	best string
	bd   int = 3
}

fn (mut n Near) offer(s string) {
	d := edit_distance(n.name, s)
	if d < n.bd && d < n.name.len {
		n.bd = d
		n.best = s
	}
}

fn (n &Near) result() string {
	return n.best.clone()
}

fn nearest(name string, cands []string) string {
	mut n := Near{
		name: name
	}
	for s in cands {
		n.offer(s)
	}
	return n.result()
}

// ---- emit, kayıtçı, tablolar ----

fn (mut c Compiler) emit(i u32, t Token) int {
	grow_push(mut c.ch.code, i)
	grow_push(mut c.ch.lines, t.line)
	grow_push(mut c.ch.cols, t.col)
	return c.ch.code.len - 1
}

fn (mut c Compiler) emit_abc(op Opcode, a int, b int, cc int, t Token) {
	c.emit(encode_abc(op, u8(a), u8(b), u8(cc)), t)
}

fn (mut c Compiler) emit_jump(op Opcode, a int, t Token) int {
	return c.emit(encode_abx(op, u8(a), 0), t)
}

// encode_asbx aralık dışında panikler; önce fits_sbx ile hata üretilir.
fn (mut c Compiler) patch(at int, target int, t Token) {
	off := target - (at + 1)
	if !fits_sbx(off) {
		c.add_err(t, .e_jump_too_far, msg_jump_too_far, '')
		return
	}
	i := c.ch.code[at]
	c.ch.code[at] = encode_asbx(decode_op(i), arg_a(i), off)
}

fn (mut c Compiler) emit_loop(start int, t Token) {
	off := start - (c.ch.code.len + 1)
	if !fits_sbx(off) {
		c.add_err(t, .e_jump_too_far, msg_loop_too_long, '')
		return
	}
	c.emit(encode_asbx(.jmp, 0, off), t)
}

fn (mut c Compiler) alloc() int {
	if c.free_reg >= max_regs {
		c.syntax(c.prev, .e_too_many_locals, msg_too_many_locals)
		return max_regs - 1
	}
	r := c.free_reg
	c.free_reg++
	if c.free_reg > c.max_reg {
		c.max_reg = c.free_reg
	}
	return r
}

// Yalnız tepedeki geçici serbest kalır; yereller kendi kayıtçısında yaşar.
fn (mut c Compiler) release(r int) {
	if r >= c.locals.len && r == c.free_reg - 1 {
		c.free_reg--
	}
}

// Değeri bir sonraki kayıtçıya getirir: tepedeki geçiciyse yerinde bırakır, değilse kopyalar.
fn (mut c Compiler) to_next(r int, t Token) int {
	if r >= c.locals.len && r == c.free_reg - 1 {
		return r
	}
	dst := c.alloc()
	c.emit_abc(.move, dst, r, 0, t)
	return dst
}

fn (mut c Compiler) const_idx(v Value, t Token) int {
	if i := c.kmap[u64(v)] {
		return i
	}
	if c.ch.consts.len > 0xFFFF {
		c.syntax(t, .e_too_many_consts, msg_too_many_consts)
		return 0
	}
	c.kmap[u64(v)] = c.ch.consts.len
	grow_push(mut c.ch.consts, v)
	return c.ch.consts.len - 1
}

fn (mut c Compiler) load_const(v Value, t Token) int {
	k := c.const_idx(v, t)
	dst := c.alloc()
	c.emit(encode_abx(.loadk, u8(dst), u16(k)), t)
	return dst
}

// GET/SET_FIELD alan indeksini 8 bitte taşır: 256'dan fazla farklı alan sarmaz, hatadır.
fn (mut c Compiler) field_ref(comp u16, field u16, typ ecs.FieldType, t Token) int {
	for i, f in c.ch.fields {
		if f.comp == comp && f.field == field {
			return i
		}
	}
	if c.ch.fields.len >= 256 {
		c.add_err(t, .e_too_many_fields, msg_too_many_fields, '')
		return 0
	}
	grow_push(mut c.ch.fields, FieldRef{
		comp:  comp
		field: field
		typ:   typ
	})
	return c.ch.fields.len - 1
}

// Kayıt, sonra dosyanın önceki @component blokları (geçici id = reg.count() + sıra).
fn (mut c Compiler) find_comp(t Token) ?u16 {
	name := c.lex.text(t)
	if id := c.reg.find(name) {
		if c.redefine && id !in c.used {
			grow_push(mut c.used, id)
		}
		return id
	}
	for i, s in c.ch.components {
		if s.name == name {
			return c.reg.count() + u16(i)
		}
	}
	mut nr := Near{
		name: name
	}
	for i in 0 .. int(c.reg.count()) {
		if s := c.reg.component(u16(i)) {
			nr.offer(s.name)
		}
	}
	for s in c.ch.components {
		nr.offer(s.name)
	}
	c.add_err(t, .e_unknown_component, fill1(msg_unknown_component, 'ad', name), nr.result())
	return none
}

fn (c &Compiler) comp_schema(id u16) ecs.ComponentSchema {
	if id < c.reg.count() {
		for s in c.ch.redefined {
			if s.id == id {
				return s
			}
		}
		return c.reg.component(id) or { ecs.ComponentSchema{} }
	}
	k := int(id - c.reg.count())
	return if k < c.ch.components.len { c.ch.components[k] } else { ecs.ComponentSchema{} }
}

fn (c &Compiler) find_local(name string) int {
	for i := c.locals.len - 1; i >= 0; i-- {
		if c.locals[i].name == name {
			return i
		}
	}
	return -1
}

fn (mut c Compiler) check_shadow(t Token) {
	name := c.lex.text(t)
	if c.find_local(name) >= 0 {
		c.add_err(t, .e_shadow, fill1(msg_shadow, 'ad', name), '')
	}
}

fn (mut c Compiler) end_scope() {
	c.scope--
	for c.locals.len > 0 && c.locals.last().depth > c.scope {
		c.locals.pop()
	}
	c.free_reg = c.locals.len
}
