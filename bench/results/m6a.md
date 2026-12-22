# M6a VScript benchmark result

- Machine: Windows 10, gcc 16.1 (MinGW), V 0.5.2
- Command: `v -prod -gc none -subsystem console run bench/m6_vscript.v`
- Raw output: `bench/results/2026-12-16-030720-m6_vscript-local.json`
- Measurement: 120 warmup + 600 measured ticks, single run. Numbers are median and p99 (µs); ns/entity is based on the median.

## Results

Scenario A: 100,000 entities (Transform + Body + Sprite); there are no colliders or contacts, but the physics pipeline still integrates the 100,000 bodies (this is not a "no physics" run).

| Stage | median (µs) | p99 (µs) | median ns/entity |
|---|---|---|---|
| tick (total) | 12,063.3 | 13,430.1 | 120.63 |
| script (on_tick) | 6,793.3 | 7,859.1 | 67.93 |

Scenario B: M5 scene (100,000 discs, physics) + the same script.

| Stage | median (µs) | p99 (µs) | median ns/entity |
|---|---|---|---|
| tick (total) | 57,271.0 | 106,100.2 | 572.71 |
| script (on_tick) | 6,634.9 | 7,459.9 | 66.35 |
| physics (total) | 48,690.5 | 97,603.6 | 486.90 |

Comparison with M5 (same scene; `2026-12-15-163005-m5_physics-local.json`): the M5 `tick_avx2_100k` tick median is 49.27 ms (scalar 52.49 ms); the scenario B tick median is 57.27 ms, i.e. about +8.0 ms (+16%). Of this, 6.63 ms is the script stage; the rest is applying the script commands at the barrier (the exact breakdown was not measured). The scenario B physics median is 48.69 ms, the same order of magnitude as the M5 tick median. The two runs are separate processes.

Commands/tick: the median is 100,000 in both scenarios (the script produces one `Sprite.g` write per entity).

## 5 repeats (with barrier measurement)

This section contains 5 runs to measure the barrier (flush) time separately. The runs were taken while another heavy application (a game) was open; the absolute numbers cannot be compared with the main table or with M5. Only the ratios are meaningful. A clean set of 5 repeat runs is still pending.

Raw JSON (last run, the raw record of this session): `bench/results/2026-12-16-131132-m6_vscript-local.json`. Each metric shows the median of the 5 runs; the range is smallest to largest.

| Scenario / stage | median (µs) | median range | p99 median (µs) | p99 range |
| --- | --- | --- | --- | --- |
| A tick (total) | 14,740.3 | 14,474.8–17,683.9 | 19,258.8 | 18,862.6–24,492.2 |
| A script (on_tick) | 8,133.9 | 8,085.4–9,895.0 | 11,518.8 | 11,109.1–14,202.4 |
| A barrier (flush) | 2,281.4 | 2,213.5–2,917.7 | 3,858.0 | 3,569.4–5,438.3 |
| B tick (total) | 76,079.8 | 74,067.0–90,786.2 | 155,593.9 | 136,059.2–171,393.2 |
| B script (on_tick) | 8,462.7 | 7,898.5–9,705.6 | 12,227.6 | 10,942.0–14,537.2 |
| B barrier (flush) | 2,439.0 | 2,203.6–2,924.6 | 4,739.8 | 3,909.4–5,470.3 |
| B physics (total) | 65,611.8 | 63,300.7–77,191.0 | 141,864.7 | 124,787.7–158,506.8 |

Per-run medians (µs; as they appear in the raw output):

| Run | A tick | A script | A barrier | B tick | B script | B barrier | B physics |
|---|---|---|---|---|---|---|---|
| 1 | 14,474.8 | 8,085.4 | 2,213.5 | 74,067.0 | 7,898.5 | 2,203.6 | 63,300.7 |
| 2 | 14,714.6 | 8,133.9 | 2,246.5 | 74,919.2 | 8,157.0 | 2,293.0 | 64,242.4 |
| 3 | 17,683.9 | 9,895.0 | 2,917.7 | 83,855.3 | 8,963.8 | 2,843.8 | 71,812.3 |
| 4 | 16,302.7 | 9,001.8 | 2,667.5 | 90,786.2 | 9,705.6 | 2,924.6 | 77,191.0 |
| 5 | 14,740.3 | 8,096.4 | 2,281.4 | 76,079.8 | 8,462.7 | 2,439.0 | 65,611.8 |

Ratio (barrier / script median): scenario A ≈ 28%, scenario B ≈ 29%. The barrier is about 28% of the script stage.

## Timer scopes

- **tick (total):** the entire `sim.step()` call, including the command application (barrier) of the previous tick.
- **barrier (flush):** the `flush()` at the start of `step()`: applying the commands in the queue and registering the spawns that were created, for `on_spawn`.
- **script (on_tick):** only `run_scripts`; spawn ordering and collision-event setup are not included.
- The timers are opt-in (`set_script_timing`, `set_flush_timing`); when they are off, the only cost is a single branch.

## Notes

- `queue_capacity` 131,072: in scenario A it is the bench's own setting; in scenario B it comes from the `m5scene` configuration (the bench writes the `cfg.queue_capacity` value to the output). The default of 65,536 cannot hold 100,000 writes per tick.
- Memory (JSON `memory`): `arena.used()` plus the script region (`script_region_bytes()`). The older 131132 JSON does not include the script region (about 2.5 MiB missing); this output was not regenerated.
- Single run; measurement variability was not measured separately (apart from the 5-repeat section above).
- No threshold (M7)
