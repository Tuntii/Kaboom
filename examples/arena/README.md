# Arena

Dodge the chasers for as long as you can. All the rules are in `arena.vs`.

```
bin\vcore.exe play examples/arena
```

**Controls:** WASD or the arrow keys to move, R to start again after a game over.

**Goal:** stay alive. Enemies come in from the edges, more and more often, up to 50. Every touch costs 10 of your 100 hp,
followed by a quarter second of safety; you turn red as you lose hp. The green bar on the top wall is your time, and
the seconds you survived are printed to the terminal when the game is over.

## Tuning while you play

Edit `arena.vs` and save: the game reloads it without restarting. The numbers are at the top of the handlers.

| Handler (`with`) | Name | Start | Meaning |
|---|---|---|---|
| `Player` | `accel` | 32 | player acceleration, m/s²; top speed is `accel / damping` = 8 m/s |
| `Player` collision | `damage` | 10 | hp lost per hit |
| `Player` collision | `invuln_ticks` | 30 | safety after a hit (120 ticks are one second) |
| `Chase` | `speed` | 4 | enemy top speed, m/s |
| `on_spawn` | `size` | 0.9 | enemy diameter drawn, m (the collider radius is in the scene) |
| `on_spawn` | `edge` | 14 | distance of the 8 spawn points from the middle, m |
| `Game` | `first_interval` | 90 | ticks until the first enemy, and the first gap |
| `Game` | `interval_step` | 2 | the gap shrinks by this after every spawn |
| `Game` | `min_interval` | 20 | shortest gap |
| `Game` | `max_enemies` | 50 | most enemies at once |
| `Game` | `bar_start`, `bar_per_second`, `bar_max` | 0.3, 0.5, 30 | score bar width, m |

Damping and collider sizes are scene values (player damping 4, enemy damping 2: the lower it is, the wider an enemy
turns). Change them in `bench/arena_scene.v` and generate the scene again.

## Scene

`scene.vscene` is generated; do not edit it by hand. From the repository root:

```
v -gc none run bench/arena_scene.v examples/arena/scene.vscene
```

`v -prod -gc none run bench/arena_scene.v --bench` times a tick with 50 enemies.

## Recording a session

```
bin\vcore.exe play examples/arena --record session.vrec
```

Close the window to save. Code changes to `arena.vs` are allowed while recording; component layout changes are not.
A long session can fill the record buffer; the file then ends at that tick, with a warning.

To replay it, start `bin\vcore.exe headless` and send these lines. The scene and the script come first, so that the
server has the same components as the recording:

```json
{"jsonrpc":"2.0","id":1,"method":"scene.load","params":{"path":"examples/arena/scene.vscene"}}
{"jsonrpc":"2.0","id":2,"method":"script.load","params":{"name":"arena","path":"examples/arena/arena.vs"}}
{"jsonrpc":"2.0","id":3,"method":"replay.run","params":{"path":"session.vrec"}}
```

The last answer has the final tick and state hash.
