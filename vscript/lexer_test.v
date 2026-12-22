module vscript

fn lex_all(src string) []Token {
	mut l := new_lexer(src)
	mut out := []Token{}
	for {
		t := l.next()
		out << t
		if t.kind == .eof {
			break
		}
	}
	return out
}

// For the golden comparison: ident/number/at_ident with their text; the others by kind name only.
fn render(src string) string {
	mut parts := []string{}
	for t in lex_all(src) {
		if t.kind in [.ident, .number, .at_ident] {
			parts << '${t.kind}(${src[t.start..t.start + t.len]})'
		} else {
			parts << '${t.kind}'
		}
	}
	return parts.join(' ')
}

const spec_example = '// color by health, delete at zero
@event on_tick(e) with Health, Sprite {
    hp := e.Health.hp
    if hp <= 0 {
        despawn(e)
        return
    }
    e.Sprite.g = hp / 100
    e.Sprite.b = hp / 100
}

@event on_collision(a, b) with Health {
    a.Health.hp = a.Health.hp - 10
}
'

fn test_spec_example_golden() {
	want := 'at_ident(@event) ident(on_tick) lparen ident(e) rparen kw_with ident(Health) comma ident(Sprite) lbrace ' +
		'ident(hp) colon_eq ident(e) dot ident(Health) dot ident(hp) ' +
		'kw_if ident(hp) le number(0) lbrace ident(despawn) lparen ident(e) rparen kw_return rbrace ' +
		'ident(e) dot ident(Sprite) dot ident(g) eq ident(hp) slash number(100) ' +
		'ident(e) dot ident(Sprite) dot ident(b) eq ident(hp) slash number(100) rbrace ' +
		'at_ident(@event) ident(on_collision) lparen ident(a) comma ident(b) rparen kw_with ident(Health) lbrace ' +
		'ident(a) dot ident(Health) dot ident(hp) eq ident(a) dot ident(Health) dot ident(hp) minus number(10) rbrace eof'
	assert render(spec_example) == want
}

fn test_line_col_crlf_tab() {
	toks := lex_all('a\r\n\tb  c\r\nd')
	// the column counts bytes and starts at 1; tab = 1 byte
	assert toks[0].line == 1 && toks[0].col == 1
	assert toks[1].line == 2 && toks[1].col == 2
	assert toks[2].line == 2 && toks[2].col == 5
	assert toks[3].line == 3 && toks[3].col == 1
	assert toks[4].kind == .eof && toks[4].line == 3
}

fn test_unterminated_block_comment() {
	toks := lex_all('a /* unclosed\nnever ends')
	assert toks[0].kind == .ident
	assert toks[1].kind == .error
	assert toks[1].start == 2 && toks[1].line == 1 && toks[1].col == 3
	assert toks[2].kind == .eof
}

fn test_block_comment_ok_and_non_ascii_in_comment() {
	assert render('a /* ğ */ b // ü\nc') == 'ident(a) ident(b) ident(c) eof'
}

fn test_non_ascii_outside_comment_is_error() {
	toks := lex_all('a ğ b')
	assert toks[1].kind == .error
	assert toks[1].start == 2
	// the error advances one byte; the stream continues
	assert render('a ğ') == 'ident(a) error error eof'
}

fn test_range_after_number() {
	assert render('1..5') == 'number(1) dotdot number(5) eof'
}

fn test_numbers() {
	assert render('1_000 .5 1e-3 2.5 3E+2 7e') == 'number(1_000) number(.5) number(1e-3) number(2.5) number(3E+2) number(7) ident(e) eof'
}

fn test_operators_and_keywords() {
	assert render(':= = == != < <= > >= && || ! + - * / % ( ) { } , . ..') == 'colon_eq eq eq_eq bang_eq lt le gt ge and_and or_or bang plus minus star slash percent lparen rparen lbrace rbrace comma dot dotdot eof'
	assert render('if else for in break continue return true false nil with iff') == 'kw_if kw_else kw_for kw_in kw_break kw_continue kw_return kw_true kw_false kw_nil kw_with ident(iff) eof'
}

fn test_string_is_error() {
	mut l := new_lexer('"x"')
	t := l.next()
	assert t.kind == .error
	assert l.error_message(t).contains('string')
}

fn test_stray_chars_are_errors() {
	assert render('& | @ $') == 'error error error error eof'
}

fn test_empty_source() {
	assert render('') == 'eof'
}

fn test_attribute_tokens() {
	toks := lex_all("@[min: -1, unit: 'hp']\n]")
	kinds := toks.map(it.kind)
	assert kinds == [.at_bracket, .ident, .colon, .minus, .number, .comma, .ident, .colon, .string_lit, .rbracket, .rbracket, .eof]
	assert toks[0].line == 1 && toks[0].col == 1 && toks[0].len == 2
	assert toks[2].col == 6
	assert toks[8].col == 18 && toks[8].len == 4
	assert toks[10].line == 2 && toks[10].col == 1
	mut l := new_lexer("'hp'")
	assert l.text(l.next()) == "'hp'"
}

fn test_colon_eq_still_pairs() {
	assert render('a := b : c') == 'ident(a) colon_eq ident(b) colon ident(c) eof'
}

fn test_unclosed_single_quote_is_error() {
	mut l := new_lexer("'abc\nx")
	t := l.next()
	assert t.kind == .error && t.len == 4
	assert l.error_message(t).contains('string')
	assert l.next().kind == .ident
}
