module vscript

import strings

// Dil başvurusunun tek kaynağı. docs/vscript.md içindeki işaretli bölüm render_reference_md() çıktısıdır;
// reference_test.v eşitliği ve kapsamı denetler. Ad, arity ve opcode değerleri derleyiciden ve
// opcodes.v'den gelir; burada yalnız eksik bilgiler (tipler, şablonlar, açıklamalar) yazılır.

pub struct EventDoc {
pub:
	name   string
	params string
	desc   string
}

pub struct BuiltinDoc {
pub:
	name string
	args []string // argüman tipleri; sayısı derleyicideki arity ile aynı olmalı
	ret  string
	desc string
}

pub struct ErrDoc {
pub:
	code     ErrCode
	template string // {ad} gibi yer tutucular; hata mesajının biçimi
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
		desc:   'Her tick, `with` listesinin ilk bileşenini taşıyan varlıklar için, yoğun satır sırasıyla.'
	},
	EventDoc{
		name:   'on_spawn'
		params: 'e'
		desc:   'Bu tick bariyerinde doğan varlıklar için, kimlik sırasıyla.'
	},
	EventDoc{
		name:   'on_collision'
		params: 'a, b'
		desc:   'Temas listesinden gelen çarpışma; her iki yönde (a, b) ve (b, a) teslim edilir, filtre her yönde ayrı denetlenir.'
	},
]

// Sıra derleyicideki builtins ile aynı değildir; eşleşme ada göre yapılır.
pub const builtin_docs = [
	BuiltinDoc{
		name: 'abs'
		args: ['sayı']
		ret:  'sayı'
		desc: 'Mutlak değer.'
	},
	BuiltinDoc{
		name: 'min'
		args: ['sayı', 'sayı']
		ret:  'sayı'
		desc: 'Küçük olan.'
	},
	BuiltinDoc{
		name: 'max'
		args: ['sayı', 'sayı']
		ret:  'sayı'
		desc: 'Büyük olan.'
	},
	BuiltinDoc{
		name: 'clamp'
		args: ['sayı', 'sayı', 'sayı']
		ret:  'sayı'
		desc: 'clamp(x, alt, üst): x değeri alt ile üst arasına sıkıştırılır.'
	},
	BuiltinDoc{
		name: 'floor'
		args: ['sayı']
		ret:  'sayı'
		desc: 'Aşağı yuvarlama.'
	},
	BuiltinDoc{
		name: 'sqrt'
		args: ['sayı']
		ret:  'sayı'
		desc: 'Karekök (IEEE kesin işlem).'
	},
	BuiltinDoc{
		name: 'dt'
		args: []
		ret:  'sayı'
		desc: 'Tick süresi.'
	},
	BuiltinDoc{
		name: 'tick'
		args: []
		ret:  'sayı'
		desc: 'Geçerli tick numarası.'
	},
	BuiltinDoc{
		name: 'despawn'
		args: ['varlık']
		ret:  'nil'
		desc: 'Varlığı siler (komut; bir sonraki bariyerde uygulanır).'
	},
	BuiltinDoc{
		name: 'add'
		args: ['varlık', 'bileşen']
		ret:  'nil'
		desc: 'Varlığa bileşen ekler (komut).'
	},
	BuiltinDoc{
		name: 'remove'
		args: ['varlık', 'bileşen']
		ret:  'nil'
		desc: 'Varlıktan bileşeni çıkarır (komut).'
	},
	BuiltinDoc{
		name: 'has'
		args: ['varlık', 'bileşen']
		ret:  'bool'
		desc: 'Varlığın bileşeni var mı; tick başındaki duruma göre.'
	},
	BuiltinDoc{
		name: 'log'
		args: ['değer']
		ret:  'nil'
		desc: 'Hata tamponuna "info" kaydı yazar (ajan için).'
	},
]

pub const error_docs = [
	ErrDoc{
		code:     .e_syntax
		template: '... bekleniyor, {bulunan} bulundu'
		desc:     'Dilbilgisine uymayan yapı. Derleyici deyim sonuna kadar atlar; o aralıktaki ek hatalar bastırılır.'
	},
	ErrDoc{
		code:     .e_bad_token
		template: "beklenmeyen karakter '{karakter}'"
		desc:     'Sözcük hatası. M6a\'da string literal yok; `"` burada reddedilir.'
	},
	ErrDoc{
		code:     .e_unknown_component
		template: "bilinmeyen bileşen '{ad}'"
		desc:     'Kayıtlı olmayan bileşen adı (`with` listesi ya da `e.Bileşen`). `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_unknown_field
		template: "'{bileşen}' bileşeninde '{alan}' alanı yok"
		desc:     'Bileşen şemasında olmayan alan. `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_readonly
		template: "'{bileşen}.{alan}' salt okunur"
		desc:     'Şemada salt okunur işaretli alana atama.'
	},
	ErrDoc{
		code:     .e_unknown_builtin
		template: "bilinmeyen yerleşik '{ad}'"
		desc:     'Yerleşik listesinde olmayan çağrı. `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_arity
		template: '{ad} {beklenen} argüman alır, {verilen} verildi'
		desc:     'Yerleşik çağrısının argüman sayısı yanlış.'
	},
	ErrDoc{
		code:     .e_undeclared
		template: "'{ad}' tanımlı değil"
		desc:     'Tanımlanmamış yerel. İlk atama `:=` ile yapılır; yazım hatası da olabilir.'
	},
	ErrDoc{
		code:     .e_shadow
		template: "'{ad}' zaten tanımlı"
		desc:     'Aynı kapsamda yeniden `:=` tanımı. `=` ile atayın ya da başka ad seçin.'
	},
	ErrDoc{
		code:     .e_bad_event
		template: "bilinmeyen olay '{ad}' ya da '{olay} {beklenen} parametre alır, {verilen} verildi'"
		desc:     'Olay adı yanlış ya da parametre sayısı olaya uymuyor.'
	},
	ErrDoc{
		code:     .e_outside_loop
		template: '{anahtar} döngü dışında'
		desc:     '`break` ve `continue` yalnız `for` içinde geçerlidir.'
	},
	ErrDoc{
		code:     .e_too_many_locals
		template: 'kayıtçı sınırı aşıldı (256)'
		desc:     'Bir handler içinde yerel ve geçici sayısı 256\'yı aştı. Yerelleri ya da iç içe ifadeleri azaltın.'
	},
	ErrDoc{
		code:     .e_too_many_consts
		template: 'sabit tablosu sınırı aşıldı (65536)'
		desc:     'Bir chunk 65536 sabitten fazla sabit kullanamaz.'
	},
	ErrDoc{
		code:     .e_too_many_fields
		template: 'alan tablosu sınırı aşıldı (256 farklı alan)'
		desc:     'Bir chunk 256 farklı (bileşen, alan) çiftinden fazla kullanamaz.'
	},
	ErrDoc{
		code:     .e_jump_too_far
		template: 'atlama çok uzun; bloğu küçültün'
		desc:     'Atlama ofseti 16 bit sBx\'e sığmadı (ileri en çok 32768, geri en çok 32767 buyruk).'
	},
	ErrDoc{
		code:     .e_too_deep
		template: 'iç içe derinlik sınırı aşıldı (256)'
		desc:     'İfade ya da blok iç içeliği 256\'yı aştı.'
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
		meaning: 'R[A] yanlışsa pc += sBx (A bool olmalı)'
	},
	OpDoc{
		op:      .get_field
		meaning: 'R[A] = fields[C](R[B])'
	},
	OpDoc{
		op:      .set_field
		meaning: 'varlık R[A], fields[B], değer R[C]; komut kuyruğuna yazar'
	},
	OpDoc{
		op:      .call_builtin
		meaning: 'R[A] = builtin[B](R[A+1 ..= A+C])'
	},
	OpDoc{
		op:      .ret
		meaning: 'handler sonu'
	},
]

// Deyim sözdizimi tablosu (spec §5).
const stmt_rows = [
	['x := ifade', 'Yeni yerel tanımlar.'],
	['x = ifade', 'Yerele atar.'],
	['e.Bileşen.alan = ifade', 'Alana yazma komutu; değer alan tipine dönüştürülür.'],
	['if koşul { } else if koşul { } else { }', 'Koşullu dal.'],
	['for koşul { }', 'Koşul doğru olduğu sürece tekrarlar.'],
	['for i in a .. b { }', 'a dahil, b hariç aralık döngüsü.'],
	['break / continue', 'En içteki döngüden çıkar / sonraki turu başlatır.'],
	['return', 'Handler\'dan döner.'],
	['yerleşik(...)', 'Yerleşik çağrısı; yalnız ifade olarak anlamlıdır (atama ya da çağrı).'],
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
	return '| `${d.code.name()}` | `${d.template}` | ${d.desc} |\n'
}

// docs/vscript.md içindeki işaretli bölümün tam içeriği (başta ve sonda yeni satır dahil).
pub fn render_reference_md() string {
	mut sb := strings.new_builder(8192)
	sb.write_string('## Başvuru\n\n')
	sb.write_string('Bu bölüm `vscript/reference.v` tablolarından üretilir; elle düzenlemeyin.\n\n')

	sb.write_string('### Olaylar\n\n| Olay | Açıklama |\n|---|---|\n')
	for e in event_docs {
		sb.write_string('| `${e.name}(${e.params})` | ${e.desc} |\n')
	}
	sb.write_string('\n### Deyimler\n\n| Sözdizimi | Açıklama |\n|---|---|\n')
	for s in stmt_rows {
		sb.write_string('| `${s[0]}` | ${s[1]} |\n')
	}
	sb.write_string('\n### Yerleşikler\n\n| Id | Ad | Argümanlar | Dönüş | Açıklama |\n|---|---|---|---|---|\n')
	for i, b in builtins {
		d := builtin_doc(b.name) or { BuiltinDoc{} }
		args := if d.args.len == 0 { '-' } else { d.args.join(', ') }
		sb.write_string('| ${i} | `${b.name}` | ${args} | ${d.ret} | ${d.desc} |\n')
	}
	sb.write_string('\n### Hata kodları\n\n| Kod | Mesaj şablonu | Açıklama |\n|---|---|---|\n')
	for d in error_docs {
		sb.write_string(err_doc_line(d))
	}
	sb.write_string('\n### Bayt kodu\n\n| Ad | Hex | Biçim | Anlam |\n|---|---|---|---|\n')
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
