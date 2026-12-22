# V-Core

V-Core is an agent-native 2D game engine written in [V](https://vlang.io). Everything the engine can do goes through one JSON-RPC protocol: an AI agent, a script and the built-in editor all use the same commands.

> Early stage: Windows only, and the API can change at any time.

## Features

- **Deterministic simulation:** fixed 120 Hz step, state hashing, recording and replay.
- **ECS and physics:** column-based component storage, circle and wall collisions, scalar and AVX2 kernels with bit-equal results.
- **VScript:** a small scripting language with its own bytecode VM, script-defined components and hot reload.
- **Editor:** hierarchy, inspector, scene gizmo, scripts panel, undo and redo. It is a client of the same protocol.
- **Few dependencies:** Win32 and OpenGL 3.3 directly; cJSON and stb_truetype are vendored.

## Build

You need Windows 10 or later and V 0.5.2.

```
git clone https://github.com/Tuntii/Kaboom
cd Kaboom
v -gc none -subsystem console -o bin/vcore.exe cmd_main
```

## Run

```
bin\vcore.exe editor examples/health/health_demo.vscene
bin\vcore.exe headless
bin\vcore.exe play examples/arena
```

`headless` reads one JSON-RPC request per line from stdin and writes one response per line:

```json
{"jsonrpc":"2.0","id":1,"method":"scene.load","params":{"path":"examples/health/health_demo.vscene"}}
{"jsonrpc":"2.0","id":2,"method":"script.load","params":{"name":"health","path":"examples/health/health.vs"}}
{"jsonrpc":"2.0","id":3,"method":"sim.step","params":{"n":120}}
{"jsonrpc":"2.0","id":4,"method":"sim.state_hash"}
```

`schema.commands` lists every command with its parameters and results. Run `bin\vcore.exe` without arguments to see all modes and flags.

## VScript

```v
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] }

@event on_tick(e) with Health, Sprite {
    if e.Health.hp <= 0 {
        despawn(e)
        return
    }
    e.Sprite.g = e.Health.hp / 100
}
```

The language reference is in [docs/vscript.md](docs/vscript.md).

## Tests

```
v -gc none -subsystem console test .
```

This starts one job per CPU core. Set `VJOBS=1` to keep the machine usable while it runs.

## License

[MIT](LICENSE). Third-party code and fonts keep their own licenses: cJSON (MIT), stb_truetype (MIT or public domain), Inter and JetBrains Mono (SIL OFL 1.1).
