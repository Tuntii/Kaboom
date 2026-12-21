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
	template string // yalnız çalışma zamanı kodları; derleme kodlarının şablonları errors.v compile_msgs'ten gelir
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
		desc:   '`with` listesindeki bileşenlerin hepsini taşıyan varlıklar için, ilk bileşenin yoğun satır sırasıyla. Boş `with` bütün canlı varlıklar için çalışır (indeks sırasıyla).'
	},
	EventDoc{
		name:   'on_spawn'
		params: 'e'
		desc:   'Bu tick bariyerinde doğan varlıklar için, kimlik sırasıyla.'
	},
	EventDoc{
		name:   'on_collision'
		params: 'a, b'
		desc:   'Temas listesinden gelen çarpışma; her iki yönde (a, b) ve (b, a) teslim edilir. `with` filtresi ilk parametreye uygulanır ve her yönde ayrı denetlenir. Olay tamponu (`event_capacity`) dolarsa temas listesi sırasıyla ilk N temas tutulur; `dropped_events` (sim.physics_stats) tekilleştirmeden önce düşen temasları sayar.'
	},
]

// Sıra derleyicideki builtins ile aynı değildir; eşleşme ada göre yapılır.
pub const builtin_docs = [
	BuiltinDoc{
		name: 'abs'
		args: ['sayı']
		ret:  'sayı'
		desc: 'Mutlak değer; sonuç f64. (min, max, clamp, floor, sqrt de f64 döner; i32 argüman f64\'e çevrilir.)'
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
		desc: 'Aşağı yuvarlama; sonuç f64.'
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
		desc: 'Tick süresi (saniye).'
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
		desc: 'Değeri (ve satırı) VM log tamponuna yazar; ajan için. Tampon doluysa kayıt atılır ve sayılır, hata değildir. Handler çalışma zamanı hatasıyla biterse alan yazmaları geri alınır ama o ana kadar yazılan log kayıtları kalır (tanı için en çok gerektiği an budur).'
	},
	BuiltinDoc{
		name: 'key'
		args: ['tuş adı']
		ret:  'bool'
		desc: 'Girdi varlığının (`Input` taşıyan canlı varlıklardan en küçük indeksli) ilgili alanı; tick başı durumdan, betik aşaması başında kurulan maskeden okunur. Girdi varlığı yoksa `false`. Argüman tek tırnaklı tuş adı literali olmalıdır: `\'left\' \'right\' \'up\' \'down\' \'action\' \'restart\'`; derleme zamanında çözülür (bilinmeyen ad E_UNKNOWN_KEY, literal olmayan E_TYPE). `Input` bileşeni, `key` kullanan betik yüklenirken yoksa tanımlanır.'
	},
	BuiltinDoc{
		name: 'clone'
		args: ['varlık']
		ret:  'nil'
		desc: 'Varlığı çoğaltır (komut; bir sonraki bariyerde uygulanır). Şablonun bütün bileşenleri ve alan değerleri (`prev_*` dahil) yeni varlığa olduğu gibi kopyalanır; `entity` tipli alanlar da olduğu gibi kopyalanır, yani şablona kendini gösteren bir alan kopyada da şablonu gösterir. Yeni varlık için `on_spawn` aynı bariyerden sonraki betik aşamasında çalışır. Şablon ölüyse E_DEAD_ENTITY, dünya doluysa E_CAPACITY hata tamponuna yazılır.'
	},
]

pub const error_docs = [
	ErrDoc{
		code:     .e_syntax
		desc:     'Dilbilgisine uymayan yapı. Derleyici deyim sonuna kadar atlar; o aralıktaki ek hatalar bastırılır.'
	},
	ErrDoc{
		code:     .e_bad_token
		desc:     'Sözcük hatası. Çift tırnaklı string yok, `"` reddedilir; tek tırnaklı string yalnız `@component` öznitelik listesinde ve `key(...)` argümanında geçerlidir; satır sonuna kadar kapanmazsa bu hata verilir.'
	},
	ErrDoc{
		code:     .e_unknown_component
		desc:     'Kayıtlı olmayan bileşen adı (`with` listesi ya da `e.Bileşen`). `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_unknown_field
		desc:     'Bileşen şemasında olmayan alan. `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_readonly
		desc:     'Şemada salt okunur işaretli alana atama.'
	},
	ErrDoc{
		code:     .e_unknown_builtin
		desc:     'Yerleşik listesinde olmayan çağrı. `hint` en yakın adı önerir.'
	},
	ErrDoc{
		code:     .e_arity
		desc:     'Yerleşik çağrısının argüman sayısı yanlış.'
	},
	ErrDoc{
		code:     .e_undeclared
		desc:     'Tanımlanmamış yerel. İlk atama `:=` ile yapılır; yazım hatası da olabilir.'
	},
	ErrDoc{
		code:     .e_shadow
		desc:     'Görünür bir yerel ya da parametreyle aynı adda `:=` tanımı (iç bloklarda da gölgeleme yasak). `=` ile atayın ya da başka ad seçin.'
	},
	ErrDoc{
		code:     .e_bad_event
		desc:     'Olay adı yanlış, parametre sayısı olaya uymuyor ya da aynı bileşen `with` listesinde iki kez geçiyor (hata ikinci yazımda görünür).'
	},
	ErrDoc{
		code:     .e_outside_loop
		desc:     '`break` ve `continue` yalnız `for` içinde geçerlidir.'
	},
	ErrDoc{
		code:     .e_too_many_locals
		desc:     'Bir handler içinde yerel ve geçici sayısı 256\'yı aştı. Yerelleri ya da iç içe ifadeleri azaltın.'
	},
	ErrDoc{
		code:     .e_too_many_consts
		desc:     'Bir chunk 65536 sabitten fazla sabit kullanamaz.'
	},
	ErrDoc{
		code:     .e_too_many_fields
		desc:     'Bir chunk 256 farklı (bileşen, alan) çiftinden fazla kullanamaz.'
	},
	ErrDoc{
		code:     .e_jump_too_far
		desc:     'Atlama ofseti 16 bit sBx\'e sığmadı (ileri en çok 32768, geri en çok 32767 buyruk).'
	},
	ErrDoc{
		code:     .e_too_deep
		desc:     'İfade iç içeliği ve blok iç içeliği ayrı sayaçlarla sınırlıdır; her biri 256\'yı aşamaz.'
	},
	ErrDoc{
		code:     .e_bad_component
		desc:     '`@component` tanımı geçersiz: bilinmeyen alan tipi, tekrarlı alan, 16\'dan fazla ya da hiç alan yok, bilinmeyen öznitelik, `f32` ve `i32` dışında alanda `min`/`max`, `min > max` ya da tipin aralığı dışında sınır. Derleme hatasında hiçbir bileşen tanımlanmaz.'
	},
	ErrDoc{
		code:     .e_component_conflict
		desc:     '`@component` adı kayıtta zaten var ve düzeni (alan adı, tip, sıra, aralık, birim, açıklama, salt okunurluk) farklı, bileşen çekirdek bileşenlerden biri ya da aynı dosyada ad iki farklı düzenle tanımlanmış. Çekirdek bileşen ve `Input` hiç değişmez. Betik bileşeninin düzeni yalnız sıcak yeniden yüklemede (`script.reload`, aynı betiğin `script.load`u) değişir; başka bir betik eski düzeni bildiriyorsa yeniden yükleme bu hatayla reddedilir. Bileşenler silinmez. Düzeni eşleyin ya da yeni ad seçin. Aynı düzenli yeniden tanım hiçbir şey yapmaz.'
	},
	ErrDoc{
		code:     .e_redefine_after_use
		desc:     'Yeniden yükleme sırasında bir betik bileşeni yeniden tanımlanıyor ama aynı dosyada `@component` bloğundan önce `e.Ad.alan` ya da `with Ad` ile kullanıldı. Kullanımlar eski düzene göre çözülürdü; bloğu kullanımlardan önceye taşıyın.'
	},
	ErrDoc{
		code:     .e_unknown_key
		desc:     '`key()` argümanı `left right up down action restart` adlarından biri değil; en yakın ad `hint` olarak önerilir.'
	},
	ErrDoc{
		code:     .e_type
		template: msg_rt_type
		desc:     'Derleme zamanında `key()` argümanı tek tırnaklı string literal değilse. Çalışma zamanı: sayı olmayan işlenenle aritmetik ya da karşılaştırma, bool olmayan koşul (`if`, `for`, `!`; `&&` ve `||` için yalnız sol işlenen), varlık olmayan değerle alan erişimi ya da alan tipine dönüşemeyen yazma (ör. `f32` alana `bool`, `i32` alana kesirli sayı).'
	},
	ErrDoc{
		code:     .e_div_zero
		template: msg_rt_div_zero
		desc:     'Çalışma zamanı. Yalnız iki i32 işlenenle `/` ve `%`; f64 bölme IEEE kurallarıyla çalışır.'
	},
	ErrDoc{
		code:     .e_missing_component
		template: msg_rt_missing_component
		desc:     'Çalışma zamanı. Okunan ya da yazılan alanın bileşeni varlıkta yok.'
	},
	ErrDoc{
		code:     .e_dead_entity
		template: msg_rt_dead_entity
		desc:     'Çalışma zamanı. Alan erişimi ya da `despawn`, `add`, `remove` canlı olmayan varlığa yapıldı. `clone` için şablon push sırasında canlı değilse handler geri alınır; bariyere kadar ölürse (aynı tick\'te `despawn` sonrası) komut reddedilir ve hata tamponuna yazılır.'
	},
	ErrDoc{
		code:     .e_fuel
		template: msg_rt_fuel
		desc:     'Çalışma zamanı. Handler çağrısı bütçesindeki buyruk sayısını aştı (her buyruk 1). Sonsuz döngü bu hatayı verir.'
	},
	ErrDoc{
		code:     .e_queue_full
		template: msg_rt_queue_full
		desc:     'Çalışma zamanı. Komut kuyruğu kapasitesi doldu; handler geri alınır.'
	},
	ErrDoc{
		code:     .e_bad_pc
		template: msg_rt_bad_pc
		desc:     'Çalışma zamanı. Buyruk sayacı kodun dışına çıktı (`ret` olmadan biten ya da dışarı atlayan elle yapılmış chunk); derleyici çıktısında görülmez. Handler geri alınır.'
	},
	ErrDoc{
		code:     .e_capacity
		template: msg_rt_capacity
		desc:     'Çalışma zamanı. `clone` bariyerde uygulanırken dünya kapasitesi doluydu; klon oluşmaz, `script_rejected` sayacı artar. Handler geri alınmaz (komut push anında geçerliydi).'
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

pub struct StmtDoc {
pub:
	syntax string
	desc   string
}

pub struct ExprDoc {
pub:
	prec   string // büyük değer = daha sıkı bağlar; '-' = atom
	syntax string
	desc   string
}

pub struct TypeDoc {
pub:
	name string
	desc string
}

// Deyim sözdizimi tablosu (spec §5).
pub const stmt_docs = [
	StmtDoc{'x := ifade', 'Yeni yerel tanımlar.'},
	StmtDoc{'x = ifade', 'Yerele atar.'},
	StmtDoc{'e.Bileşen.alan = ifade', 'Alana yazma komutu; değer alan tipine dönüştürülür.'},
	StmtDoc{'if koşul { } else if koşul { } else { }', 'Koşullu dal.'},
	StmtDoc{'for koşul { }', 'Koşul doğru olduğu sürece tekrarlar.'},
	StmtDoc{'for i in a .. b { }', 'a dahil, b hariç aralık döngüsü.'},
	StmtDoc{'break / continue', 'En içteki döngüden çıkar / sonraki turu başlatır.'},
	StmtDoc{'return', 'Handler\'dan döner.'},
	StmtDoc{'@component Ad { alan tip @[min: 0, max: 100, unit: \'hp\', desc: \'açıklama\', readonly] ... }', 'Betik bileşeni tanımlar; üst düzeyde, `@event` blokları gibi. Tipler `f32 i32 bool entity symbol`, 1..16 alan, alanlar ayraçsız. Öznitelikler isteğe bağlıdır; `min`/`max` yalnız `f32` ve `i32` alanda (negatif sayı olabilir). Bileşen yüklemede tanımlanır ve aynı dosyada sonraki `with` ve `e.Ad.alan` kullanımlarından görünür. Kayıtlı bileşenle aynı düzenli tanım no-op, farklı düzenli ya da çekirdek adlı tanım E_COMPONENT_CONFLICT; sıcak yeniden yüklemede betik bileşeninin düzeni değişebilir (çekirdek bileşen değişmez), bunun için `@component` bloğu bileşenin kullanımlarından önce gelmelidir (E_REDEFINE_AFTER_USE). Dosya yalnız `@component` içerebilir. Tek tırnaklı stringte kaçış yoktur: `\'` ve satır sonu yazılamaz, `desc` ve `unit` bunları içeremez.'},
	StmtDoc{'yerleşik(...)', 'Yerleşik çağrısı deyim olarak yazılabilir; deyim olarak yalnız yerleşik çağrı ve alan ataması geçerlidir, başka ifade E_SYNTAX verir.'},
]

// Öncelik sırası expr.v'deki infix_bp ve unary_bp ile aynıdır (düşük → yüksek).
pub const expr_docs = [
	ExprDoc{'1', 'a || b', 'Mantıksal veya; kısa devre. Yalnız sol işlenen bool olmalıdır (değilse E_TYPE); sağ işlenen denetlenmez ve sonuç, sol yanlışsa sağ işlenenin değeridir.'},
	ExprDoc{'2', 'a && b', 'Mantıksal ve; kısa devre. Yalnız sol işlenen bool olmalıdır (değilse E_TYPE); sağ işlenen denetlenmez ve sonuç, sol doğruysa sağ işlenenin değeridir.'},
	ExprDoc{'3', 'a == b, a != b', 'Eşitlik. f64 ile i32 sayısal karşılaştırılır; farklı tipli diğer değerler eşit değildir (hata yok).'},
	ExprDoc{'4', 'a < b, a <= b, a > b, a >= b', 'Karşılaştırma; sonuç bool. Yalnız sayılar (f64 ile i32 sayısal karşılaştırılır).'},
	ExprDoc{'5', 'a + b, a - b', 'Toplama, çıkarma.'},
	ExprDoc{'6', 'a * b, a / b, a % b', 'Çarpma, bölme, kalan. İki i32 i32 kalır (32 bit sarar; sıfıra bölme hatadır); herhangi bir f64 işlenen sonucu f64 yapar.'},
	ExprDoc{'7', '-a, !a', 'Tekli eksi ve değil; işleneni `*`, `/` ve `%`den sıkı bağlanır.'},
	ExprDoc{'8', 'e.Bileşen.alan', 'Alan erişimi; en sıkı bağlanır.'},
	ExprDoc{'-', 'sayı', 'Sayı literali (f64).'},
	ExprDoc{'-', 'true, false', 'Bool literali.'},
	ExprDoc{'-', 'nil', 'Nil literali.'},
	ExprDoc{'-', '(a + b)', 'Parantez; öncelik sınırı değiştirir.'},
	ExprDoc{'-', 'x', 'Yerel değişken ya da olay parametresi; tanımlı değilse E_UNDECLARED.'},
	ExprDoc{'-', 'yerleşik(...)', 'Yerleşik çağrısı; değer döner.'},
	ExprDoc{'-', 'satır sonu', 'Satır kuralı: ikili işleç (ve `.`) ifadeyi sürdürmek için önceki ifadeyle aynı satırda olmalıdır; satırın başındaki işleç ifadeyi bitirir ve yeni deyim olarak okunur (`+ b` E_SYNTAX, `- b` ifade deyim olamayacağı için E_SYNTAX verir).'},
]

pub const type_docs = [
	TypeDoc{'sayı (f64)', 'Sayı literallerinin ve aritmetik sonuçların tipi. Her f64 sonucu NaN kanonikleştirilir.'},
	TypeDoc{'bool', 'Karşılaştırma ve mantık sonuçları; `true` ve `false` literalleri.'},
	TypeDoc{'i32', 'Tam sayı tipi; bileşen alanı tipi olarak kullanılır.'},
	TypeDoc{'entity', 'Varlık değeri: `e`, `a`, `b` parametreleri ve `despawn`, `add`, `remove`, `has` argümanları.'},
	TypeDoc{'symbol', 'Çalışma zamanı etiketi. M6a betik sözdizimi sembol literali içermez.'},
	TypeDoc{'nil', 'Değer yok; `nil` literali ve komut yerleşiklerinin dönüşü.'},
	TypeDoc{'bileşen alanı', 'Okurken alanın tipine göre kutulanır. Yazarken değer alan tipine dönüştürülür; dönüşemeyen değer (ör. `f32` alana `bool`) çalışma zamanı hatasıdır ve handler atomik olarak geri alınır.'},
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
	for s in stmt_docs {
		sb.write_string('| `${s.syntax}` | ${s.desc} |\n')
	}
	sb.write_string('\n### İfadeler ve öncelik\n\n| Öncelik | Sözdizimi | Açıklama |\n|---|---|---|\n')
	for e in expr_docs {
		// Tablo hücresinde '|' ayırıcıdır; işleci kaçırarak yazarız.
		sb.write_string('| ${e.prec} | `${e.syntax.replace('|', '\\|')}` | ${e.desc} |\n')
	}
	sb.write_string('\n### Tipler\n\n| Tip | Açıklama |\n|---|---|\n')
	for t in type_docs {
		sb.write_string('| ${t.name} | ${t.desc} |\n')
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
