# M6a VScript benchmark sonucu

- Makine: Windows 10, gcc 16.1 (MinGW), V 0.5.2
- Komut: `& C:\Users\tunay\AppData\Local\Programs\v\v.exe -prod -gc none -subsystem console run bench/m6_vscript.v`
- Ham çıktı: `bench/results/2026-12-16-030720-m6_vscript-local.json`
- Ölçüm: 120 ısınma + 600 ölçülen tick, tek koşu. Sayılar medyan ve p99 (µs), ns/varlık medyan üzerinden.

## Sonuçlar

Senaryo A: 100 000 varlık (Transform + Body + Sprite); Collider ve temas yok, ama fizik hattı 100 000 Body'yi yine de entegre eder ("fizik yok" değildir).

| Aşama | medyan (µs) | p99 (µs) | medyan ns/varlık |
|---|---|---|---|
| tick (toplam) | 12 063,3 | 13 430,1 | 120,63 |
| betik (on_tick) | 6 793,3 | 7 859,1 | 67,93 |

Senaryo B: M5 sahnesi (100 000 daire, fizik) + aynı betik.

| Aşama | medyan (µs) | p99 (µs) | medyan ns/varlık |
|---|---|---|---|
| tick (toplam) | 57 271,0 | 106 100,2 | 572,71 |
| betik (on_tick) | 6 634,9 | 7 459,9 | 66,35 |
| fizik (toplam) | 48 690,5 | 97 603,6 | 486,90 |

M5 ile karşılaştırma (aynı sahne; `2026-12-15-163005-m5_physics-local.json`): M5 `tick_avx2_100k` tick medyanı 49,27 ms (scalar 52,49 ms); senaryo B tick medyanı 57,27 ms, yani yaklaşık +8,0 ms (+16 %). Bunun 6,63 ms'i betik aşaması, geri kalanı betik komutlarının bariyerde uygulanmasıdır (kesin dağılım ölçülmedi). Senaryo B fizik medyanı 48,69 ms, M5 tick medyanıyla aynı büyüklükte. İki koşu ayrı süreçlerdir.

Komut/tick: iki senaryoda da medyan 100 000 (betik her varlık için bir `Sprite.g` yazması üretir).

## 5 tekrar (bariyer ölçümüyle)

Bu bölüm bariyer (flush) süresini ayrı ölçmek için 5 koşu içerir. Koşular başka ağır bir uygulama (oyun) açıkken alındı; mutlak sayılar ana tablo ve M5 ile karşılaştırılamaz. Yalnız oranlar anlamlıdır. Temiz bir 5 koşu tekrarı bekliyor.

Ham JSON (son koşu, bu oturumun ham kaydı): `bench/results/2026-12-16-131132-m6_vscript-local.json`. Her metrik için 5 koşunun medyanı; aralık en küçük–en büyük.

| Senaryo / aşama | medyan (µs) | medyan aralığı | p99 medyan (µs) | p99 aralığı |
|---|---|---|---|---|
| A tick (toplam) | 14 740,3 | 14 474,8–17 683,9 | 19 258,8 | 18 862,6–24 492,2 |
| A betik (on_tick) | 8 133,9 | 8 085,4–9 895,0 | 11 518,8 | 11 109,1–14 202,4 |
| A bariyer (flush) | 2 281,4 | 2 213,5–2 917,7 | 3 858,0 | 3 569,4–5 438,3 |
| B tick (toplam) | 76 079,8 | 74 067,0–90 786,2 | 155 593,9 | 136 059,2–171 393,2 |
| B betik (on_tick) | 8 462,7 | 7 898,5–9 705,6 | 12 227,6 | 10 942,0–14 537,2 |
| B bariyer (flush) | 2 439,0 | 2 203,6–2 924,6 | 4 739,8 | 3 909,4–5 470,3 |
| B fizik (toplam) | 65 611,8 | 63 300,7–77 191,0 | 141 864,7 | 124 787,7–158 506,8 |

Koşu başına medyanlar (µs; ham çıktıdan olduğu gibi):

| Koşu | A tick | A betik | A bariyer | B tick | B betik | B bariyer | B fizik |
|---|---|---|---|---|---|---|---|
| 1 | 14 474,8 | 8 085,4 | 2 213,5 | 74 067,0 | 7 898,5 | 2 203,6 | 63 300,7 |
| 2 | 14 714,6 | 8 133,9 | 2 246,5 | 74 919,2 | 8 157,0 | 2 293,0 | 64 242,4 |
| 3 | 17 683,9 | 9 895,0 | 2 917,7 | 83 855,3 | 8 963,8 | 2 843,8 | 71 812,3 |
| 4 | 16 302,7 | 9 001,8 | 2 667,5 | 90 786,2 | 9 705,6 | 2 924,6 | 77 191,0 |
| 5 | 14 740,3 | 8 096,4 | 2 281,4 | 76 079,8 | 8 462,7 | 2 439,0 | 65 611,8 |

Oran (bariyer / betik medyanı): senaryo A ≈ %28, senaryo B ≈ %29. Bariyer, betik aşamasının yaklaşık %28'i kadardır.

## Zamanlayıcı kapsamları

- **tick (toplam):** `sim.step()` çağrısının tamamı; bir önceki tick'in komut uygulaması (bariyer) dahil.
- **bariyer (flush):** `step()` başındaki `flush()`: kuyruktaki komutların uygulanması ve doğan spawn'ların `on_spawn` için kaydı.
- **betik (on_tick):** yalnız `run_scripts`; spawn sıralaması ve çarpışma olayı kurulumu dahil değildir.
- Zamanlayıcılar opt-in'dir (`set_script_timing`, `set_flush_timing`); kapalıyken tek bir dal dışında maliyet yoktur.

## Notlar

- `queue_capacity` 131 072: senaryo A'da bench'in kendi ayarı, senaryo B'de `m5scene` yapılandırmasından gelir (bench `cfg.queue_capacity` değerini çıktıya yazar). Varsayılan 65 536, tick başına 100 000 yazmayı tutamaz.
- Bellek (JSON `memory`): `arena.used()` artı betik bölgesi (`script_region_bytes()`). Eski 131132 JSON'u betik bölgesini içermez (yaklaşık 2,5 MiB eksik); bu çıktı yeniden üretilmedi.
- Tek koşu; ölçüm değişkenliği ayrıca ölçülmedi (yukarıdaki 5 tekrar bölümü dışında).
- eşik yok (M7)
