module vscript

pub enum TokKind as u8 {
	eof
	error
	ident
	number
	at_ident // @event, @component
	kw_if
	kw_else
	kw_for
	kw_in
	kw_break
	kw_continue
	kw_return
	kw_true
	kw_false
	kw_nil
	kw_with
	lparen
	rparen
	lbrace
	rbrace
	comma
	dot
	dotdot
	colon_eq
	eq
	plus
	minus
	star
	slash
	percent
	eq_eq
	bang_eq
	lt
	le
	gt
	ge
	and_and
	or_or
	bang
	at_bracket // @[
	rbracket
	colon
	string_lit // 'tek tırnaklı'; yalnız öznitelik listesinde geçerli
}

// Sıfır kopya: token kaynağı kopyalamaz, yalnız (başlangıç, uzunluk) tutar.
// col 1'den başlar ve bayt sayar (tab = 1, UTF-8 çok baytlı karakter = bayt sayısı).
pub struct Token {
pub:
	kind  TokKind
	start u32
	len   u32
	line  u32
	col   u32
}

pub struct Lexer {
	src string
mut:
	pos  u32
	line u32
	col  u32
}

pub fn new_lexer(src string) Lexer {
	return Lexer{
		src:  src
		line: 1
		col:  1
	}
}

// Kaynağa bakan görünüm (kopya yok, sıfır sonlu değil): derleme boyunca geçerlidir. Kalıcı olacak dizeler çağıranda klonlanır.
pub fn (l &Lexer) text(t Token) string {
	return unsafe { tos(l.src.str + t.start, int(t.len)) }
}

// Hata tokenının nedeni; mesaj tokenın ilk baytından türetilir (Token'a alan eklemeden).
pub fn (l &Lexer) error_message(t Token) string {
	if t.len == 0 || t.start >= u32(l.src.len) {
		return msg_bad_token
	}
	c := l.src[t.start]
	return match true {
		c == `"` { msg_string_unsupported }
		c == `'` { msg_unclosed_string }
		c == `/` { msg_unclosed_comment }
		c >= 0x80 { msg_non_ascii }
		else { bad_char_msg(c) }
	}
}

@[inline]
fn (l &Lexer) peek(off u32) u8 {
	i := l.pos + off
	if i >= u32(l.src.len) {
		return 0
	}
	return l.src[i]
}

@[inline]
fn is_digit(c u8) bool {
	return c >= `0` && c <= `9`
}

@[inline]
fn is_ident_start(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || c == `_`
}

@[inline]
fn is_ident_part(c u8) bool {
	return is_ident_start(c) || is_digit(c)
}

// Bayt ilerletir; satır/sütun burada tutulur.
fn (mut l Lexer) advance() {
	if l.src[l.pos] == `\n` {
		l.line++
		l.col = 1
	} else {
		l.col++
	}
	l.pos++
}

// Boşluk ve yorumları atlar. Kapanmamış blok yorumu için hata tokenı döner (yorumun başında).
fn (mut l Lexer) skip_trivia() ?Token {
	for l.pos < u32(l.src.len) {
		c := l.src[l.pos]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			l.advance()
		} else if c == `/` && l.peek(1) == `/` {
			for l.pos < u32(l.src.len) && l.src[l.pos] != `\n` {
				l.advance()
			}
		} else if c == `/` && l.peek(1) == `*` {
			start, line, col := l.pos, l.line, l.col
			l.advance()
			l.advance()
			for {
				if l.pos >= u32(l.src.len) {
					return Token{.error, start, 2, line, col}
				}
				if l.src[l.pos] == `*` && l.peek(1) == `/` {
					l.advance()
					l.advance()
					break
				}
				l.advance()
			}
		} else {
			break
		}
	}
	return none
}

// Çift karakterli operatör: ikinci bayt eşleşirse tüketir.
fn (mut l Lexer) pair(second u8, yes TokKind, no TokKind) TokKind {
	if l.peek(0) == second {
		l.advance()
		return yes
	}
	return no
}

fn keyword_kind(s string) TokKind {
	return match s {
		'if' { .kw_if }
		'else' { .kw_else }
		'for' { .kw_for }
		'in' { .kw_in }
		'break' { .kw_break }
		'continue' { .kw_continue }
		'return' { .kw_return }
		'true' { .kw_true }
		'false' { .kw_false }
		'nil' { .kw_nil }
		'with' { .kw_with }
		else { .ident }
	}
}

fn (mut l Lexer) digits() {
	for is_digit(l.peek(0)) || l.peek(0) == `_` {
		l.advance()
	}
}

pub fn (mut l Lexer) next() Token {
	if t := l.skip_trivia() {
		return t
	}
	start, line, col := l.pos, l.line, l.col
	if l.pos >= u32(l.src.len) {
		return Token{.eof, start, 0, line, col}
	}
	c := l.src[l.pos]
	mut kind := TokKind.error
	if is_ident_start(c) {
		for is_ident_part(l.peek(0)) {
			l.advance()
		}
		kind = keyword_kind(unsafe { tos(l.src.str + start, int(l.pos - start)) })
	} else if is_digit(c) || (c == `.` && is_digit(l.peek(1))) {
		l.digits()
		// '1..5': nokta ancak ardından rakam geliyorsa ondalıktır
		if l.peek(0) == `.` && is_digit(l.peek(1)) {
			l.advance()
			l.digits()
		}
		e := l.peek(0)
		if e == `e` || e == `E` {
			sign := l.peek(1) == `+` || l.peek(1) == `-`
			if is_digit(l.peek(if sign { u32(2) } else { u32(1) })) {
				l.advance()
				if sign {
					l.advance()
				}
				l.digits()
			}
		}
		kind = .number
	} else if c == `'` {
		// tek satırlık, kaçışsız; kapanmazsa hata tokenı satır sonuna kadar gider
		l.advance()
		for l.pos < u32(l.src.len) && l.src[l.pos] != `'` && l.src[l.pos] != `\n` {
			l.advance()
		}
		if l.peek(0) == `'` {
			l.advance()
			kind = .string_lit
		}
	} else if c == `@` && l.peek(1) == `[` {
		l.advance()
		l.advance()
		kind = .at_bracket
	} else if c == `@` && is_ident_start(l.peek(1)) {
		l.advance()
		for is_ident_part(l.peek(0)) {
			l.advance()
		}
		kind = .at_ident
	} else {
		l.advance()
		kind = match c {
			`(` { .lparen }
			`)` { .rparen }
			`{` { .lbrace }
			`}` { .rbrace }
			`,` { .comma }
			`+` { .plus }
			`-` { .minus }
			`*` { .star }
			`/` { .slash }
			`%` { .percent }
			`.` { l.pair(`.`, .dotdot, .dot) }
			`:` { l.pair(`=`, .colon_eq, .colon) }
			`]` { .rbracket }
			`=` { l.pair(`=`, .eq_eq, .eq) }
			`!` { l.pair(`=`, .bang_eq, .bang) }
			`<` { l.pair(`=`, .le, .lt) }
			`>` { l.pair(`=`, .ge, .gt) }
			`&` { l.pair(`&`, .and_and, .error) }
			`|` { l.pair(`|`, .or_or, .error) }
			else { .error }
		}
	}
	return Token{kind, start, l.pos - start, line, col}
}

// Geçici karakter dizesi bırakılır; mesaj yeni bir dizedir.
fn bad_char_msg(c u8) string {
	ch := rune(c).str()
	m := fill1(msg_bad_char, 'karakter', ch)
	unsafe { ch.free() }
	return m
}
