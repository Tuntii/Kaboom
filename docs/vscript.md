# VScript

VScript, Kaboom'un betik dilidir. Yazdığınız `@event` blokları motorun tick'lerinde çalışır: bileşen alanlarını okur, komutlarla değiştirir, varlık siler ya da ekler. Sözdizimi V/Go'ya benzer. M6a'da yalnız `@event` blokları vardır; `@component` M6b'de gelir.

## Örnek

```v
// cana göre renk, sıfırda sil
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
```

## Okuma ve yazma

- Okuma tick başındaki durumu görür.
- Yazma bir komuttur: `e.Health.hp = ...` kuyruğa girer ve bir sonraki tick'in bariyerinde uygulanır.
- Aynı handler içinde bir alanı yazıp sonra okursanız okuma **eski** değeri verir. Yeni değeri görmek için hesabı yerel bir değişkende yapın.

```v
@event on_tick(e) with Health {
    e.Health.hp = 0
    log(e.Health.hp) // eski değer, 0 değil
}
```

## Filtre (`with`)

- `with C1, C2` handler'ı yalnız bu bileşenlerin hepsini taşıyan varlıklar için çalıştırır.
- `on_collision` çarpışmayı iki yönde teslim eder: `(a, b)` ve `(b, a)`. Filtre her yönde ayrı denetlenir: `with Health` olan bir handler, `(a, b)` yönünde yalnız `a` Health taşıdığında, `(b, a)` yönünde yalnız `b` Health taşıdığında çalışır.

## Olay sırası

Tick içinde betikler yüklenme sırasıyla çalışır. Her betikte olaylar şu sırayla gelir:

1. `on_spawn`: bu tick bariyerinde doğan varlıklar, kimlik sırasıyla.
2. `on_collision`: çarpışma olay tamponu sırasıyla.
3. `on_tick`: `with` listesindeki bileşenlerin hepsini taşıyan varlıklar, ilk bileşenin yoğun satır sırasıyla.

Tick sırasının tamamı için tasarım belgesinin §7 bölümüne bakın (`docs/superpowers/specs/2026-12-16-m6-vscript-design.md`).

## Hatalar ve atomiklik

- Her handler çağrısının bütçesi 10.000 buyruktur. Bütçe biterse çağrı yarıda kesilir.
- Çalışma zamanı hatası ya da bütçe bitişinde o çağrının kuyruğa yazdığı komutlar geri alınır. Yarım uygulanmış bir kural olmaz.
- Çalışma zamanı hataları hata tamponuna yazılır (`script.errors`); motor çökmez.
- Derleme hataları bir seferde en çok 16 tane toplanır ve her biri dosya, satır, sütun ve bir `hint` ile gösterilir.

## M6a kısıtları

- String literal yoktur. `"` bir sözcük hatasıdır.
- Betikler varlık oluşturamaz (`spawn` yoktur). Varlık oluşturma motor tarafındadır.
- Sayı literalleri f64'tür. Bileşen alanı okunurken tipine göre kutulanır, yazılırken alan tipine dönüştürülür. Dönüşemeyen değer (ör. `f32` alana `bool`) çalışma zamanı hatasıdır.

## Başvuru

Aşağıdaki bölüm `vscript/reference.v` tablolarından üretilir. Tabloyu değiştirdikten sonra şu komutla yenileyin:

```
v -d regen_vscript_doc test vscript
```

<!-- vscript-reference:begin -->
## Başvuru

Bu bölüm `vscript/reference.v` tablolarından üretilir; elle düzenlemeyin.

### Olaylar

| Olay | Açıklama |
|---|---|
| `on_tick(e)` | `with` listesindeki bileşenlerin hepsini taşıyan varlıklar için, ilk bileşenin yoğun satır sırasıyla. |
| `on_spawn(e)` | Bu tick bariyerinde doğan varlıklar için, kimlik sırasıyla. |
| `on_collision(a, b)` | Temas listesinden gelen çarpışma; her iki yönde (a, b) ve (b, a) teslim edilir. `with` filtresi ilk parametreye uygulanır ve her yönde ayrı denetlenir. |

### Deyimler

| Sözdizimi | Açıklama |
|---|---|
| `x := ifade` | Yeni yerel tanımlar. |
| `x = ifade` | Yerele atar. |
| `e.Bileşen.alan = ifade` | Alana yazma komutu; değer alan tipine dönüştürülür. |
| `if koşul { } else if koşul { } else { }` | Koşullu dal. |
| `for koşul { }` | Koşul doğru olduğu sürece tekrarlar. |
| `for i in a .. b { }` | a dahil, b hariç aralık döngüsü. |
| `break / continue` | En içteki döngüden çıkar / sonraki turu başlatır. |
| `return` | Handler'dan döner. |
| `yerleşik(...)` | Yerleşik çağrısı; yalnız ifade olarak anlamlıdır (atama ya da çağrı). |

### İfadeler ve öncelik

| Öncelik | Sözdizimi | Açıklama |
|---|---|---|
| 1 | `a \|\| b` | Mantıksal veya; kısa devre. İşlenenler bool olmalıdır. |
| 2 | `a && b` | Mantıksal ve; kısa devre. İşlenenler bool olmalıdır. |
| 3 | `a == b, a != b` | Eşitlik. f64 ile i32 sayısal karşılaştırılır; farklı tipli diğer değerler eşit değildir (hata yok). |
| 4 | `a < b, a <= b, a > b, a >= b` | Karşılaştırma; sonuç bool. Yalnız sayılar (f64 ile i32 sayısal karşılaştırılır). |
| 5 | `a + b, a - b` | Toplama, çıkarma. |
| 6 | `a * b, a / b, a % b` | Çarpma, bölme, kalan. İki i32 i32 kalır (32 bit sarar; sıfıra bölme hatadır); herhangi bir f64 işlenen sonucu f64 yapar. |
| 7 | `-a, !a` | Tekli eksi ve değil; işleneni `*` ve `/`ten sıkı bağlanır. |
| 8 | `e.Bileşen.alan` | Alan erişimi; en sıkı bağlanır. |
| - | `sayı` | Sayı literali (f64). |
| - | `true, false` | Bool literali. |
| - | `nil` | Nil literali. |
| - | `(a + b)` | Parantez; öncelik sınırı değiştirir. |
| - | `yerleşik(...)` | Yerleşik çağrısı; değer döner. |

### Tipler

| Tip | Açıklama |
|---|---|
| sayı (f64) | Sayı literallerinin ve aritmetik sonuçların tipi. Her f64 sonucu NaN kanonikleştirilir. |
| bool | Karşılaştırma ve mantık sonuçları; `true` ve `false` literalleri. |
| i32 | Tam sayı tipi; bileşen alanı tipi olarak kullanılır. |
| entity | Varlık değeri: `e`, `a`, `b` parametreleri ve `despawn`, `add`, `remove`, `has` argümanları. |
| symbol | Çalışma zamanı etiketi. M6a betik sözdizimi sembol literali içermez. |
| nil | Değer yok; `nil` literali ve komut yerleşiklerinin dönüşü. |
| bileşen alanı | Okurken alanın tipine göre kutulanır. Yazarken değer alan tipine dönüştürülür; dönüşemeyen değer (ör. `f32` alana `bool`) çalışma zamanı hatasıdır ve handler atomik olarak geri alınır. |

### Yerleşikler

| Id | Ad | Argümanlar | Dönüş | Açıklama |
|---|---|---|---|---|
| 0 | `abs` | sayı | sayı | Mutlak değer; sonuç f64. (min, max, clamp, floor, sqrt de f64 döner; i32 argüman f64'e çevrilir.) |
| 1 | `min` | sayı, sayı | sayı | Küçük olan. |
| 2 | `max` | sayı, sayı | sayı | Büyük olan. |
| 3 | `clamp` | sayı, sayı, sayı | sayı | clamp(x, alt, üst): x değeri alt ile üst arasına sıkıştırılır. |
| 4 | `floor` | sayı | sayı | Aşağı yuvarlama; sonuç f64. |
| 5 | `sqrt` | sayı | sayı | Karekök (IEEE kesin işlem). |
| 6 | `dt` | - | sayı | Tick süresi (saniye). |
| 7 | `tick` | - | sayı | Geçerli tick numarası. |
| 8 | `despawn` | varlık | nil | Varlığı siler (komut; bir sonraki bariyerde uygulanır). |
| 9 | `add` | varlık, bileşen | nil | Varlığa bileşen ekler (komut). |
| 10 | `remove` | varlık, bileşen | nil | Varlıktan bileşeni çıkarır (komut). |
| 11 | `has` | varlık, bileşen | bool | Varlığın bileşeni var mı; tick başındaki duruma göre. |
| 12 | `log` | değer | nil | Değeri (ve satırı) VM log tamponuna yazar; ajan için. Tampon doluysa kayıt atılır ve sayılır, hata değildir. |

### Hata kodları

| Kod | Mesaj şablonu | Açıklama |
|---|---|---|
| `E_SYNTAX` | `... bekleniyor, {bulunan} bulundu` | Dilbilgisine uymayan yapı. Derleyici deyim sonuna kadar atlar; o aralıktaki ek hatalar bastırılır. |
| `E_BAD_TOKEN` | `beklenmeyen karakter '{karakter}'` | Sözcük hatası. M6a'da string literal yok; `"` burada reddedilir. |
| `E_UNKNOWN_COMPONENT` | `bilinmeyen bileşen '{ad}'` | Kayıtlı olmayan bileşen adı (`with` listesi ya da `e.Bileşen`). `hint` en yakın adı önerir. |
| `E_UNKNOWN_FIELD` | `'{bileşen}' bileşeninde '{alan}' alanı yok` | Bileşen şemasında olmayan alan. `hint` en yakın adı önerir. |
| `E_READONLY` | `'{bileşen}.{alan}' salt okunur` | Şemada salt okunur işaretli alana atama. |
| `E_UNKNOWN_BUILTIN` | `bilinmeyen yerleşik '{ad}'` | Yerleşik listesinde olmayan çağrı. `hint` en yakın adı önerir. |
| `E_ARITY` | `{ad} {beklenen} argüman alır, {verilen} verildi` | Yerleşik çağrısının argüman sayısı yanlış. |
| `E_UNDECLARED` | `'{ad}' tanımlı değil` | Tanımlanmamış yerel. İlk atama `:=` ile yapılır; yazım hatası da olabilir. |
| `E_SHADOW` | `'{ad}' zaten tanımlı` | Görünür bir yerel ya da parametreyle aynı adda `:=` tanımı (iç bloklarda da gölgeleme yasak). `=` ile atayın ya da başka ad seçin. |
| `E_BAD_EVENT` | `bilinmeyen olay '{ad}' ya da '{olay} {beklenen} parametre alır, {verilen} verildi'` | Olay adı yanlış ya da parametre sayısı olaya uymuyor. |
| `E_OUTSIDE_LOOP` | `{anahtar} döngü dışında` | `break` ve `continue` yalnız `for` içinde geçerlidir. |
| `E_TOO_MANY_LOCALS` | `kayıtçı sınırı aşıldı (256)` | Bir handler içinde yerel ve geçici sayısı 256'yı aştı. Yerelleri ya da iç içe ifadeleri azaltın. |
| `E_TOO_MANY_CONSTS` | `sabit tablosu sınırı aşıldı (65536)` | Bir chunk 65536 sabitten fazla sabit kullanamaz. |
| `E_TOO_MANY_FIELDS` | `alan tablosu sınırı aşıldı (256 farklı alan)` | Bir chunk 256 farklı (bileşen, alan) çiftinden fazla kullanamaz. |
| `E_JUMP_TOO_FAR` | `atlama çok uzun; bloğu küçültün` | Atlama ofseti 16 bit sBx'e sığmadı (ileri en çok 32768, geri en çok 32767 buyruk). |
| `E_TOO_DEEP` | `iç içe derinlik sınırı aşıldı (256)` | İfade ya da blok iç içeliği 256'yı aştı. |
| `E_TYPE` | `işlenen tipi uygun değil` | Çalışma zamanı. Sayı olmayan işlenenle aritmetik ya da karşılaştırma, bool olmayan koşul (`if`, `for`, `!`, `&&`, `||`), varlık olmayan değerle alan erişimi ya da alan tipine dönüşemeyen yazma (ör. `f32` alana `bool`, `i32` alana kesirli sayı). |
| `E_DIV_ZERO` | `sıfıra bölme` | Çalışma zamanı. Yalnız iki i32 işlenenle `/` ve `%`; f64 bölme IEEE kurallarıyla çalışır. |
| `E_MISSING_COMPONENT` | `varlıkta bileşen yok` | Çalışma zamanı. Okunan ya da yazılan alanın bileşeni varlıkta yok. |
| `E_DEAD_ENTITY` | `varlık canlı değil` | Çalışma zamanı. Alan erişimi ya da `despawn`, `add`, `remove` canlı olmayan varlığa yapıldı. |
| `E_FUEL` | `buyruk bütçesi bitti` | Çalışma zamanı. Handler çağrısı bütçesindeki buyruk sayısını aştı (her buyruk 1). Sonsuz döngü bu hatayı verir. |
| `E_QUEUE_FULL` | `komut kuyruğu dolu` | Çalışma zamanı. Komut kuyruğu kapasitesi doldu; handler geri alınır. |

### Bayt kodu

| Ad | Hex | Biçim | Anlam |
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
| `TEST` | `0x10` | iAsBx | R[A] yanlışsa pc += sBx (A bool olmalı) |
| `GET_FIELD` | `0x11` | iABC | R[A] = fields[C](R[B]) |
| `SET_FIELD` | `0x12` | iABC | varlık R[A], fields[B], değer R[C]; komut kuyruğuna yazar |
| `CALL_BUILTIN` | `0x13` | iABC | R[A] = builtin[B](R[A+1 ..= A+C]) |
| `RET` | `0xFF` | iABC | handler sonu |
<!-- vscript-reference:end -->
