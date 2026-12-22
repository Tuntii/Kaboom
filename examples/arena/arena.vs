// Arena: dodge the chasers for as long as you can. The numbers at the top of the handlers are the ones to play
// with; save the file while the game runs and they apply at once.
// Reads see the start of the tick and writes land at the next one, so the handlers check `Game.over` themselves
// instead of counting on the order they run in.

@component Player { invuln i32 game entity }
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] }
@component Chase { target entity speed f32 @[unit: 'm/s'] }
@component Proto { on bool game entity }
@component Game { over bool started f32 next_spawn f32 spawn_i i32 alive i32 proto entity player entity }

// Player: keys to acceleration. Top speed is accel / Dynamics.damping (32 / 4 = 8 m/s).
@event on_tick(e) with Player, Health, Dynamics, Sprite {
    accel := 32
    g := e.Player.game
    over := g.Game.over
    dx := 0
    dy := 0
    if key('right') {
        dx = dx + 1
    }
    if key('left') {
        dx = dx - 1
    }
    if key('up') {
        dy = dy + 1
    }
    if key('down') {
        dy = dy - 1
    }
    d := sqrt(dx * dx + dy * dy)
    if over || d == 0 {
        e.Dynamics.ax = 0
        e.Dynamics.ay = 0
    } else {
        // Normalized, so that a diagonal is not faster.
        e.Dynamics.ax = dx / d * accel
        e.Dynamics.ay = dy / d * accel
    }
    if e.Player.invuln > 0 {
        e.Player.invuln = e.Player.invuln - 1
    }
    // White when healthy, red as hp drops, grey when it is over.
    if over {
        e.Sprite.r = 0.5
        e.Sprite.g = 0.5
        e.Sprite.b = 0.5
    } else {
        c := clamp(e.Health.hp / 100, 0, 1)
        e.Sprite.r = 1
        e.Sprite.g = c
        e.Sprite.b = c
    }
}

@event on_collision(a, b) with Player, Health {
    damage := 10
    invuln_ticks := 30
    g := a.Player.game
    // The restart writes hp in this same tick; a late hit must not overwrite it.
    if g.Game.over {
        return
    }
    if has(b, Chase) && a.Player.invuln == 0 {
        a.Health.hp = max(a.Health.hp - damage, 0)
        a.Player.invuln = invuln_ticks
    }
}

// Enemies accelerate toward their target; top speed is `speed`, how sharply they turn is Dynamics.damping.
@event on_tick(e) with Chase, Dynamics, Transform {
    speed := 4 // m/s
    if has(e, Proto) {
        return
    }
    t := e.Chase.target
    g := t.Player.game
    if g.Game.over {
        if key('restart') {
            despawn(e)
            return
        }
        e.Dynamics.ax = 0
        e.Dynamics.ay = 0
        return
    }
    // The field only shows the value in use, for the inspector and agents.
    if e.Chase.speed != speed {
        e.Chase.speed = speed
    }
    dx := t.Transform.x - e.Transform.x
    dy := t.Transform.y - e.Transform.y
    d := sqrt(dx * dx + dy * dy)
    if d > 0 {
        a := speed * e.Dynamics.damping
        e.Dynamics.ax = dx / d * a
        e.Dynamics.ay = dy / d * a
    }
}

// A fresh copy of the template: put it on the next of 8 edge points and make it visible.
@event on_spawn(e) with Proto, Transform, Sprite {
    size := 0.9
    edge := 14
    g := e.Proto.game
    // The template itself is "spawned" again when the scene is reloaded.
    if e == g.Game.proto {
        return
    }
    // Born in the same tick as a restart: it belongs to the old round.
    if g.Game.over && key('restart') {
        despawn(e)
        return
    }
    remove(e, Proto)
    // Opposite sides follow each other, so there is no single safe side.
    i := g.Game.spawn_i % 8
    x := 0
    y := 0
    if i == 0 {
        x = -edge
        y = edge
    } else if i == 1 {
        x = edge
        y = -edge
    } else if i == 2 {
        x = edge
        y = edge
    } else if i == 3 {
        x = -edge
        y = -edge
    } else if i == 4 {
        y = edge
    } else if i == 5 {
        y = -edge
    } else if i == 6 {
        x = edge
    } else {
        x = -edge
    }
    e.Transform.x = x
    e.Transform.y = y
    e.Sprite.size = size
    g.Game.alive = g.Game.alive + 1
    g.Game.spawn_i = g.Game.spawn_i + 1
}

// The rules of a round: spawning, the score bar, game over and restart.
@event on_tick(g) with Game, Sprite {
    first_interval := 90 // ticks (120 per second)
    interval_step := 2 // ticks less after each spawn
    min_interval := 20
    max_enemies := 50
    bar_start := 0.3 // m
    bar_per_second := 0.5 // m
    bar_max := 30
    p := g.Game.player
    if g.Game.over {
        if key('restart') {
            g.Game.over = false
            g.Game.started = tick()
            g.Game.next_spawn = tick() + first_interval
            g.Game.spawn_i = 0
            g.Game.alive = 0
            p.Health.hp = 100
            p.Player.invuln = 0
            p.Transform.x = 0
            p.Transform.y = 0
            p.Body.vx = 0
            p.Body.vy = 0
        }
        return
    }
    secs := (tick() - g.Game.started) / 120
    if p.Health.hp <= 0 {
        g.Game.over = true
        log(secs) // the score: seconds survived
        return
    }
    g.Sprite.size = min(bar_start + secs * bar_per_second, bar_max)
    if tick() >= g.Game.next_spawn && g.Game.alive < max_enemies {
        clone(g.Game.proto)
        g.Game.next_spawn = tick() + max(first_interval - interval_step * g.Game.spawn_i, min_interval)
    }
}
