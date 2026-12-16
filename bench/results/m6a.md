# M6a VScript benchmark sonucu

- Makine: Windows 10, gcc 16.1 (MinGW), V 0.5.2
- Komut: `& C:\Users\tunay\AppData\Local\Programs\v\v.exe -prod -gc none -subsystem console run bench/m6_vscript.v`
- Ham çıktı: `bench/results/2026-12-16-030720-m6_vscript-local.json`
- Ölçüm: 120 ısınma + 600 ölçülen tick, tek koşu. Sayılar medyan ve p99 (µs), ns/varlık medyan üzerinden.

## Sonuçlar

Senaryo A: 100 000 varlık (Transform + Body + Sprite), fizik yok.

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

Komut/tick: iki senaryoda da medyan 100 000 (betik her varlık için bir `Sprite.g` yazması üretir).

## Notlar

- Betik süresi `sim.script_phase_ns()` ile ölçülür; `set_script_timing` kapalıyken tek bir dal dışında maliyeti yoktur.
- Tick toplamı, bir önceki tick'in 100 000 betik komutunun uygulanmasını (flush) da içerir.
- `queue_capacity` 131 072 olarak açıkça ayarlandı: varsayılan 65 536, tick başına 100 000 yazmayı tutamaz.
- Tek koşu; ölçüm değişkenliği ayrıca ölçülmedi.
- eşik yok (M7)
