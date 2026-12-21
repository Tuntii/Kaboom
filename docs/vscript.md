# VScript

VScript, Kaboom'un betik dilidir. Yazdığınız `@event` blokları motorun tick'lerinde çalışır: bileşen alanlarını okur, komutlarla değiştirir, varlık siler ya da ekler. Sözdizimi V/Go'ya benzer. M6a'da yalnız `@event` blokları vardır; `@component` M6b'de gelir.

## Örnek

```v
// hıza göre renk, durana kadar; durağan olanı sil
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

## Okuma ve yazma

- Okuma tick başındaki durumu görür.
- Yazma bir komuttur: `e.Sprite.g = ...` kuyruğa girer ve bir sonraki tick'in bariyerinde uygulanır.
- Aynı handler içinde bir alanı yazıp sonra okursanız okuma **eski** değeri verir. Yeni değeri görmek için hesabı yerel bir değişkende yapın.

```v
@event on_tick(e) with Sprite {
    e.Sprite.g = 1
    log(e.Sprite.g) // eski değer, 1 değil
}
```

## Filtre (`with`)

- `with C1, C2` handler'ı yalnız bu bileşenlerin hepsini taşıyan varlıklar için çalıştırır. Boş `with` bütün canlı varlıklar için çalışır (indeks sırasıyla).
- `on_collision` çarpışmayı iki yönde teslim eder: `(a, b)` ve `(b, a)`. Filtre her yönde ayrı denetlenir: `with Collider` olan bir handler, `(a, b)` yönünde yalnız `a` Collider taşıdığında, `(b, a)` yönünde yalnız `b` Collider taşıdığında çalışır.

## Olay sırası

Tick içinde betikler yüklenme sırasıyla çalışır. Bir betiğin handler'ları **dosyadaki sırayla** çalışır; olay türüne göre gruplanmaz. Her handler kendi olayının varlıklarını şu sırayla dolaşır:

- `on_spawn`: bu tick bariyerinde doğan varlıklar, kimlik sırasıyla.
- `on_collision`: çarpışma olay tamponu sırasıyla.
- `on_tick`: `with` listesindeki bileşenlerin hepsini taşıyan varlıklar, ilk bileşenin yoğun satır sırasıyla (boş `with`: bütün canlı varlıklar, indeks sırasıyla).

Bir tick'in sırası:

1. Komut kuyruğu uygulanır (flush): önce betik, sonra editör, sonra ajan komutları.
2. `prev_*` alanları yazılır (interpolasyon için).
3. Fizik adımı çalışır ve çarpışma olayları toplanır.
4. Betikler çalışır: okumalar tick başı durumu görür, yazmalar kuyruğa girer.
5. Tick sayacı artar.

Betik yazmaları bu yüzden bir sonraki tick'in 1. adımında uygulanır.

## Hatalar ve atomiklik

- Her handler çağrısının bütçesi 10.000 buyruktur. Bütçe biterse çağrı yarıda kesilir.
- Çalışma zamanı hatası ya da bütçe bitişinde o çağrının kuyruğa yazdığı komutlar geri alınır. Yarım uygulanmış bir kural olmaz.
- Çalışma zamanı hataları hata tamponuna yazılır (`script.errors`); motor çökmez.
- Derleme hataları bir seferde en çok 16 tane toplanır ve her biri dosya, satır, sütun ve bir `hint` ile gösterilir.

## Betik bileşenleri (`@component`)

Betik kendi bileşenini tanımlayabilir; `script.load` bileşeni, handler yüklenmeden önce tanımlar. Dosya yalnız `@component` bloklarından da oluşabilir.

```v
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp', desc: 'can'] armor i32 }

@event on_collision(a, b) with Health {
    a.Health.hp = a.Health.hp - 10
}
```

- Alan tipleri `f32 i32 bool entity symbol`; 1..16 alan, ayraç yok. Öznitelikler `@[...]` içinde virgülle ayrılır: `min`, `max` (yalnız `f32` ve `i32`; negatif olabilir), `unit`, `desc` (tek tırnaklı string), `readonly`.
- Tek tırnaklı string yalnız öznitelik listesinde ve `key(...)` argümanında geçerlidir; başka yerde E_SYNTAX.
- Aynı ad ve aynı düzenle yeniden tanım hiçbir şey yapmaz; farklı düzen ya da çekirdek bileşen adı E_COMPONENT_CONFLICT. Bileşenler silinmez.
- Sıcak yeniden yüklemede (aynı betiğin reload ya da load'u) betik bileşeninin düzeni değişebilir: aynı ad ve tipteki alanlar değerini korur, yeni alanlar varsayılan değer alır, kaldırılan alanlar atılır. Statik bileşen yeniden tanımlanamaz.
- Derleme hatasında ve çakışmada hiçbir bileşen tanımlanmaz ve betik yüklenmez. İlk yüklemede ve göçsüz bir yeniden yüklemede (yeni bileşen ekleyen, düzeni değiştirmeyen) bileşen bütçesi (1015) ya da yükleme hatası listenin ortasında olursa önceki bileşenler tanımlı kalır; aynı betiği yeniden yüklemek bunlar için no-op'tur. Düzen değiştiren sıcak yeniden yüklemede (göç) 1015 hiçbir şeyi değiştirmez: eski dünya olduğu gibi kalır.
- `min` ve `max` yalnız protokol yazmalarında (`component.set`, `entity.spawn`, `component.add`) uygulanır; betik yazmaları sınırlanmaz. `scene.load` da bunları düzenleme kısıtı sayar: tipine uyan aralık dışı değer (sonlu olmayan `f32` dahil) yüklenir, böylece betiğin yazdığı kaydedilen sahne yeniden açılır.
- Tek tırnaklı stringte kaçış yoktur: `'` ve satır sonu yazılamaz.

## Girdi (`key`)

`key('left')` girdi varlığının ilgili tuş alanını okur ve `bool` döner.

```v
@event on_tick(e) with Body {
    if key('left') {
        e.Body.vx = -5
    }
}
```

- Tuşlar: `left right up down action restart`. Argüman tek tırnaklı string literal olmalıdır ve derleme zamanında çözülür. Bilinmeyen ad E_UNKNOWN_KEY (en yakın ad `hint` olarak), literal olmayan argüman (`key(x)`) E_TYPE verir. Tek tırnaklı string bu yerleşiğin argümanında ve `@component` öznitelik listesinde geçerlidir; başka yerde E_SYNTAX.
- `Input` çekirdek bileşen değildir (çekirdek kimlikleri kaymaz); betik bileşenleri gibi dinamik tanımlanır, düzeni `left right up down action restart` (hepsi `bool`, varsayılan `false`). `key` kullanan bir betik `script.load` ile yüklenirken `Input` yoksa tanımlanır; `@component Input { ... }` aynı düzenle no-op, farklı düzenle E_COMPONENT_CONFLICT'tir (yeniden yüklemede de). Betik yeniden yüklense ya da kaldırılsa da `Input` ve değerleri kalır; `key` kullanan betik derleme hatası verse bile, `Input` yoksa derlemeden önce tanımlandığı için tanımlı kalır (bileşenler silinmez). `Input` farklı düzenle zaten tanımlıysa `key` kullanan betik E_COMPONENT_CONFLICT ile reddedilir.
- Girdi varlığı, `Input` taşıyan canlı varlıklardan en küçük indeksli olandır; yoksa bütün tuşlar `false`. Tuş durumu betik aşamasının başında bir kez, tick başı durumdan okunur; aynı tick'te yazılan `Input` değeri sonraki tick'te görünür. Tuşlar `component.set` ile yazıldığı için kayda girer ve tekrar oynatılır.

## Çoğaltma (`clone`)

- `clone(e)` bir komuttur: bir sonraki bariyerde şablonun bütün bileşenleri ve alan bitleri (`prev_*` dahil) yeni bir varlığa kopyalanır. `entity` tipli alanlar olduğu gibi kopyalanır; şablona kendini gösteren bir alan kopyada da şablonu gösterir.
- Yeni varlık için `on_spawn` bariyerden sonraki betik aşamasında çalışır, `spawn` ile aynı kurallarla.
- Şablon push sırasında ölüyse handler E_DEAD_ENTITY ile geri alınır. Şablon bariyere kadar ölürse ya da dünya doluysa (E_CAPACITY) komut bariyerde reddedilir: `script_rejected` artar ve hata `script.errors` tamponuna yazılır. Bu hatanın betik atfı yoktur (`script: ''`, satır 0): komut kuyruğu hangi betikten geldiğini tutmaz. Hata `script.errors` içinde görünür ama editörün Script panelinde görünmez.
- Kayıtta komutun `entity` alanı şablondur, üretilen kimlik `value` alanındadır; replay kimlik farklıysa ayrışma bildirir.

## Hot-reload

Betiği dosyada düzenleyip çalışan simülasyona yeniden yükleyebilirsiniz; sahne kapanmaz.

- `script.reload {name}` betiği kayıtlı yolundan yeniden okur. Kaynaktan (`source`) yüklenmiş bir betikte yol yoktur: onu `script.load` ile yeniden göndermeniz gerekir.
- Yeniden yükleme atomiktir. Yüklü betiklerden biri yeni düzene göre derlenemezse hiçbir şey değişmez; hata, sorunlu betiğin dosyasını adıyla gösterir.
- Yalnız betik bileşenlerinin düzeni yeniden yüklemede değişebilir. Çekirdek bileşenler (Transform, Body, Sprite...) hiç değişmez ve bileşenler asla silinmez.
- Göç (düzen değişince): aynı ad ve tipteki alanlar değerini korur, yeni alanlar 0 ya da null ile başlar, kaldırılan alanların değeri atılır. Varlık kimlikleri ve tick korunur.
- Reddedilen durumlar:
  - 1008: kayıt sürerken düzen değişikliği ya da yeni bileşen tanımı reddedilir; yalnız kodu değiştiren yeniden yükleme kayıtta serbesttir.
  - 1017: bir editör düzenlemesi sürerken düzen değişikliği reddedilir; yalnız kodu değiştiren yeniden yükleme kabul edilir.
  - 1015: bileşen bütçesi yetmiyorsa reddedilir; hiçbir şey değişmez.
- Dosya izleyici dosyayı her 250 ms'de yoklar ve değişikliği bir yoklama bekleyerek (dosya yazılırken yarım okunmasın diye) yükler. 1008 ya da 1017 gelirse yeniden dener. Derleme hatasında dosya yeniden kaydedilene kadar bekler. Dosya silinmişse durum "dosya yok" görünür ve yüklü sürüm çalışmaya devam eder. Dosya var ama okunamıyorsa birkaç yoklama denenir, sonra dosya yeniden kaydedilene dek beklenir. Reddedilen ya da bekleyen yeniden yükleme (1008, 1017, 1015, okunamayan dosya) editörde Betikler panelinde "bekliyor" olarak, nedeniyle birlikte görünür; `script.list` bu durumu taşımaz.
- Dosya izleyici yalnız editörde ve `vcore run`da çalışır; başsız (headless) kipte `script.reload` kullanın.
- Editörde Betikler paneli ve Protokol menüsü bunların karşılığıdır: panel betiklerin durumunu, hatalarını ve yeniden yüklemeyi gösterir; menüden aynı çağrılar yapılır.

Örnek: `examples/health/health.vs` ve `examples/health/health_demo.vscene` (5000 daire, her birinde `Health`). Sahneyi `v -gc none run bench/m6c_demo.v examples/health/health_demo.vscene` yazar.

## M6a kısıtları

- String literal yoktur. Çift tırnaklı string yoktur, `"` bir sözcük hatasıdır; tek tırnaklı string yalnız `@component` öznitelik listesinde ve `key(...)` argümanında geçer.
- Betikler varlık oluşturamaz (`spawn` yoktur). Varlık oluşturma motor tarafındadır.
- Sayı literalleri f64'tür. Bileşen alanı okunurken tipine göre kutulanır, yazılırken alan tipine dönüştürülür. Dönüşemeyen değer (ör. `f32` alana `bool`) çalışma zamanı hatasıdır.

Aşağıdaki başvuru bölümü `vscript/reference.v` tablolarından üretilir. Tabloyu değiştirdikten sonra şu komutla yenileyin:

```
v -gc none -subsystem console -d regen_vscript_doc test vscript
```

<!-- vscript-reference:begin -->
## Başvuru

Bu bölüm `vscript/reference.v` tablolarından üretilir; elle düzenlemeyin.

### Olaylar

| Olay | Açıklama |
|---|---|
| `on_tick(e)` | `with` listesindeki bileşenlerin hepsini taşıyan varlıklar için, ilk bileşenin yoğun satır sırasıyla. Boş `with` bütün canlı varlıklar için çalışır (indeks sırasıyla). |
| `on_spawn(e)` | Bu tick bariyerinde doğan varlıklar için, kimlik sırasıyla. |
| `on_collision(a, b)` | Temas listesinden gelen çarpışma; her iki yönde (a, b) ve (b, a) teslim edilir. `with` filtresi ilk parametreye uygulanır ve her yönde ayrı denetlenir. Olay tamponu (`event_capacity`) dolarsa temas listesi sırasıyla ilk N temas tutulur; `dropped_events` (sim.physics_stats) tekilleştirmeden önce düşen temasları sayar. |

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
| `@component Ad { alan tip @[min: 0, max: 100, unit: 'hp', desc: 'açıklama', readonly] ... }` | Betik bileşeni tanımlar; üst düzeyde, `@event` blokları gibi. Tipler `f32 i32 bool entity symbol`, 1..16 alan, alanlar ayraçsız. Öznitelikler isteğe bağlıdır; `min`/`max` yalnız `f32` ve `i32` alanda (negatif sayı olabilir). Bileşen yüklemede tanımlanır ve aynı dosyada sonraki `with` ve `e.Ad.alan` kullanımlarından görünür. Kayıtlı bileşenle aynı düzenli tanım no-op, farklı düzenli ya da çekirdek adlı tanım E_COMPONENT_CONFLICT; sıcak yeniden yüklemede betik bileşeninin düzeni değişebilir (çekirdek bileşen değişmez), bunun için `@component` bloğu bileşenin kullanımlarından önce gelmelidir (E_REDEFINE_AFTER_USE). Dosya yalnız `@component` içerebilir. Tek tırnaklı stringte kaçış yoktur: `'` ve satır sonu yazılamaz, `desc` ve `unit` bunları içeremez. |
| `yerleşik(...)` | Yerleşik çağrısı deyim olarak yazılabilir; deyim olarak yalnız yerleşik çağrı ve alan ataması geçerlidir, başka ifade E_SYNTAX verir. |

### İfadeler ve öncelik

| Öncelik | Sözdizimi | Açıklama |
|---|---|---|
| 1 | `a \|\| b` | Mantıksal veya; kısa devre. Yalnız sol işlenen bool olmalıdır (değilse E_TYPE); sağ işlenen denetlenmez ve sonuç, sol yanlışsa sağ işlenenin değeridir. |
| 2 | `a && b` | Mantıksal ve; kısa devre. Yalnız sol işlenen bool olmalıdır (değilse E_TYPE); sağ işlenen denetlenmez ve sonuç, sol doğruysa sağ işlenenin değeridir. |
| 3 | `a == b, a != b` | Eşitlik. f64 ile i32 sayısal karşılaştırılır; farklı tipli diğer değerler eşit değildir (hata yok). |
| 4 | `a < b, a <= b, a > b, a >= b` | Karşılaştırma; sonuç bool. Yalnız sayılar (f64 ile i32 sayısal karşılaştırılır). |
| 5 | `a + b, a - b` | Toplama, çıkarma. |
| 6 | `a * b, a / b, a % b` | Çarpma, bölme, kalan. İki i32 i32 kalır (32 bit sarar; sıfıra bölme hatadır); herhangi bir f64 işlenen sonucu f64 yapar. |
| 7 | `-a, !a` | Tekli eksi ve değil; işleneni `*`, `/` ve `%`den sıkı bağlanır. |
| 8 | `e.Bileşen.alan` | Alan erişimi; en sıkı bağlanır. |
| - | `sayı` | Sayı literali (f64). |
| - | `true, false` | Bool literali. |
| - | `nil` | Nil literali. |
| - | `(a + b)` | Parantez; öncelik sınırı değiştirir. |
| - | `x` | Yerel değişken ya da olay parametresi; tanımlı değilse E_UNDECLARED. |
| - | `yerleşik(...)` | Yerleşik çağrısı; değer döner. |
| - | `satır sonu` | Satır kuralı: ikili işleç (ve `.`) ifadeyi sürdürmek için önceki ifadeyle aynı satırda olmalıdır; satırın başındaki işleç ifadeyi bitirir ve yeni deyim olarak okunur (`+ b` E_SYNTAX, `- b` ifade deyim olamayacağı için E_SYNTAX verir). |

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
| 12 | `log` | değer | nil | Değeri (ve satırı) VM log tamponuna yazar; ajan için. Tampon doluysa kayıt atılır ve sayılır, hata değildir. Handler çalışma zamanı hatasıyla biterse alan yazmaları geri alınır ama o ana kadar yazılan log kayıtları kalır (tanı için en çok gerektiği an budur). |
| 13 | `key` | tuş adı | bool | Girdi varlığının (`Input` taşıyan canlı varlıklardan en küçük indeksli) ilgili alanı; tick başı durumdan, betik aşaması başında kurulan maskeden okunur. Girdi varlığı yoksa `false`. Argüman tek tırnaklı tuş adı literali olmalıdır: `'left' 'right' 'up' 'down' 'action' 'restart'`; derleme zamanında çözülür (bilinmeyen ad E_UNKNOWN_KEY, literal olmayan E_TYPE). `Input` bileşeni, `key` kullanan betik yüklenirken yoksa tanımlanır. |
| 14 | `clone` | varlık | nil | Varlığı çoğaltır (komut; bir sonraki bariyerde uygulanır). Şablonun bütün bileşenleri ve alan değerleri (`prev_*` dahil) yeni varlığa olduğu gibi kopyalanır; `entity` tipli alanlar da olduğu gibi kopyalanır, yani şablona kendini gösteren bir alan kopyada da şablonu gösterir. Yeni varlık için `on_spawn` aynı bariyerden sonraki betik aşamasında çalışır. Şablon ölüyse E_DEAD_ENTITY, dünya doluysa E_CAPACITY hata tamponuna yazılır. |

### Hata kodları

| Kod | Mesaj şablonu | Açıklama |
|---|---|---|
| `E_SYNTAX` | `{ne} bekleniyor, {bulunan} bulundu`<br>`ifade bekleniyor, {bulunan} bulundu`<br>`deyim sonu bekleniyor, {bulunan} bulundu`<br>`geçersiz sayı {bulunan}`<br>`bilinmeyen blok {ad}; yalnız @event ve @component var`<br>`üst düzeyde yalnız @event ve @component bloğu olabilir`<br>`betik boş: en az bir @event ya da @component bekleniyor`<br>`ifade deyim olarak kullanılamaz; atama ya da yerleşik çağrı bekleniyor` | Dilbilgisine uymayan yapı. Derleyici deyim sonuna kadar atlar; o aralıktaki ek hatalar bastırılır. |
| `E_BAD_TOKEN` | `beklenmeyen karakter '{karakter}'`<br>`string desteklenmiyor`<br>`kapanmamış blok yorumu`<br>`ASCII olmayan karakter`<br>`geçersiz token`<br>`kapanmamış string` | Sözcük hatası. Çift tırnaklı string yok, `"` reddedilir; tek tırnaklı string yalnız `@component` öznitelik listesinde ve `key(...)` argümanında geçerlidir; satır sonuna kadar kapanmazsa bu hata verilir. |
| `E_UNKNOWN_COMPONENT` | `bilinmeyen bileşen '{ad}'` | Kayıtlı olmayan bileşen adı (`with` listesi ya da `e.Bileşen`). `hint` en yakın adı önerir. |
| `E_UNKNOWN_FIELD` | `'{bileşen}' bileşeninde '{alan}' alanı yok` | Bileşen şemasında olmayan alan. `hint` en yakın adı önerir. |
| `E_READONLY` | `'{bileşen}.{alan}' salt okunur` | Şemada salt okunur işaretli alana atama. |
| `E_UNKNOWN_BUILTIN` | `bilinmeyen yerleşik '{ad}'` | Yerleşik listesinde olmayan çağrı. `hint` en yakın adı önerir. |
| `E_ARITY` | `{ad} {beklenen} argüman alır, {verilen} verildi` | Yerleşik çağrısının argüman sayısı yanlış. |
| `E_UNDECLARED` | `'{ad}' tanımlı değil`<br>`'{ad}' tanımlı değil; ilk atama için ':=' kullanın` | Tanımlanmamış yerel. İlk atama `:=` ile yapılır; yazım hatası da olabilir. |
| `E_SHADOW` | `'{ad}' zaten tanımlı; başka ad seçin ya da '=' kullanın` | Görünür bir yerel ya da parametreyle aynı adda `:=` tanımı (iç bloklarda da gölgeleme yasak). `=` ile atayın ya da başka ad seçin. |
| `E_BAD_EVENT` | `bilinmeyen olay '{ad}'`<br>`{olay} {beklenen} parametre alır, {verilen} verildi`<br>`'{ad}' bileşeni 'with' listesinde zaten var` | Olay adı yanlış, parametre sayısı olaya uymuyor ya da aynı bileşen `with` listesinde iki kez geçiyor (hata ikinci yazımda görünür). |
| `E_OUTSIDE_LOOP` | `{anahtar} döngü dışında` | `break` ve `continue` yalnız `for` içinde geçerlidir. |
| `E_TOO_MANY_LOCALS` | `kayıtçı sınırı aşıldı (256); yerelleri ya da iç içe ifadeleri azaltın` | Bir handler içinde yerel ve geçici sayısı 256'yı aştı. Yerelleri ya da iç içe ifadeleri azaltın. |
| `E_TOO_MANY_CONSTS` | `sabit tablosu sınırı aşıldı (65536)` | Bir chunk 65536 sabitten fazla sabit kullanamaz. |
| `E_TOO_MANY_FIELDS` | `alan tablosu sınırı aşıldı (256 farklı alan)` | Bir chunk 256 farklı (bileşen, alan) çiftinden fazla kullanamaz. |
| `E_JUMP_TOO_FAR` | `atlama çok uzun (en çok 32768 buyruk); bloğu küçültün`<br>`döngü gövdesi çok uzun (en çok 32767 buyruk)` | Atlama ofseti 16 bit sBx'e sığmadı (ileri en çok 32768, geri en çok 32767 buyruk). |
| `E_TOO_DEEP` | `blok iç içeliği sınırı aşıldı ({sinir})`<br>`ifade iç içeliği sınırı aşıldı ({sinir})` | İfade iç içeliği ve blok iç içeliği ayrı sayaçlarla sınırlıdır; her biri 256'yı aşamaz. |
| `E_BAD_COMPONENT` | `bilinmeyen alan tipi '{ad}'; geçerli tipler: f32, i32, bool, entity, symbol`<br>`'{bileşen}.{alan}' alanı zaten tanımlı`<br>`'{bileşen}' bileşeni en çok 16 alan taşıyabilir`<br>`'{bileşen}' bileşeni en az bir alan içermeli`<br>`bilinmeyen öznitelik '{ad}'; geçerliler: min, max, unit, desc, readonly`<br>`aralık yalnız f32 ve i32 alanda olabilir: '{alan}'`<br>`'{alan}' alanında min, max değerinden büyük`<br>`geçersiz bileşen tanımı: {neden}` | `@component` tanımı geçersiz: bilinmeyen alan tipi, tekrarlı alan, 16'dan fazla ya da hiç alan yok, bilinmeyen öznitelik, `f32` ve `i32` dışında alanda `min`/`max`, `min > max` ya da tipin aralığı dışında sınır. Derleme hatasında hiçbir bileşen tanımlanmaz. |
| `E_COMPONENT_CONFLICT` | `'{ad}' bileşeni zaten tanımlı ve düzeni farklı; çekirdek bileşen değişmez, betik bileşeninin düzeni yalnız betik yeniden yüklenirken değişir; düzeni eşleyin ya da yeni ad seçin` | `@component` adı kayıtta zaten var ve düzeni (alan adı, tip, sıra, aralık, birim, açıklama, salt okunurluk) farklı, bileşen çekirdek bileşenlerden biri ya da aynı dosyada ad iki farklı düzenle tanımlanmış. Çekirdek bileşen ve `Input` hiç değişmez. Betik bileşeninin düzeni yalnız sıcak yeniden yüklemede (`script.reload`, aynı betiğin `script.load`u) değişir; başka bir betik eski düzeni bildiriyorsa yeniden yükleme bu hatayla reddedilir. Bileşenler silinmez. Düzeni eşleyin ya da yeni ad seçin. Aynı düzenli yeniden tanım hiçbir şey yapmaz. |
| `E_REDEFINE_AFTER_USE` | `bileşen yeniden tanımlanmadan önce kullanıldı; @component bloğunu kullanımlardan önceye taşı` | Yeniden yükleme sırasında bir betik bileşeni yeniden tanımlanıyor ama aynı dosyada `@component` bloğundan önce `e.Ad.alan` ya da `with Ad` ile kullanıldı. Kullanımlar eski düzene göre çözülürdü; bloğu kullanımlardan önceye taşıyın. |
| `E_UNKNOWN_KEY` | `bilinmeyen tuş '{ad}'; geçerliler: left, right, up, down, action, restart` | `key()` argümanı `left right up down action restart` adlarından biri değil; en yakın ad `hint` olarak önerilir. |
| `E_TYPE` | `key() argümanı tek tırnaklı tuş adı olmalı, örneğin key('left')`<br>`işlenen tipi uygun değil` | Derleme zamanında `key()` argümanı tek tırnaklı string literal değilse. Çalışma zamanı: sayı olmayan işlenenle aritmetik ya da karşılaştırma, bool olmayan koşul (`if`, `for`, `!`; `&&` ve `||` için yalnız sol işlenen), varlık olmayan değerle alan erişimi ya da alan tipine dönüşemeyen yazma (ör. `f32` alana `bool`, `i32` alana kesirli sayı). |
| `E_DIV_ZERO` | `sıfıra bölme` | Çalışma zamanı. Yalnız iki i32 işlenenle `/` ve `%`; f64 bölme IEEE kurallarıyla çalışır. |
| `E_MISSING_COMPONENT` | `varlıkta bileşen yok` | Çalışma zamanı. Okunan ya da yazılan alanın bileşeni varlıkta yok. |
| `E_DEAD_ENTITY` | `varlık canlı değil` | Çalışma zamanı. Alan erişimi ya da `despawn`, `add`, `remove` canlı olmayan varlığa yapıldı. `clone` için şablon push sırasında canlı değilse handler geri alınır; bariyere kadar ölürse (aynı tick'te `despawn` sonrası) komut reddedilir ve hata tamponuna yazılır. |
| `E_FUEL` | `buyruk bütçesi bitti` | Çalışma zamanı. Handler çağrısı bütçesindeki buyruk sayısını aştı (her buyruk 1). Sonsuz döngü bu hatayı verir. |
| `E_QUEUE_FULL` | `komut kuyruğu dolu` | Çalışma zamanı. Komut kuyruğu kapasitesi doldu; handler geri alınır. |
| `E_BAD_PC` | `buyruk sayacı kodun dışında (bozuk chunk)` | Çalışma zamanı. Buyruk sayacı kodun dışına çıktı (`ret` olmadan biten ya da dışarı atlayan elle yapılmış chunk); derleyici çıktısında görülmez. Handler geri alınır. |
| `E_CAPACITY` | `dünya kapasitesi dolu` | Çalışma zamanı. `clone` bariyerde uygulanırken dünya kapasitesi doluydu; klon oluşmaz, `script_rejected` sayacı artar. Handler geri alınmaz (komut push anında geçerliydi). |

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
