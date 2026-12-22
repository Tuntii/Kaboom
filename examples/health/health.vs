// Health demo: only a hard collision lowers hp by 10, the color fades with hp, and the entity is deleted when
// hp reaches 0.
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] }

// Each contact tick in which the relative speed exceeds the threshold (m/s) lowers hp by 10. The wall has no Body.
@event on_collision(a, b) with Health, Body {
    dvx := a.Body.vx
    dvy := a.Body.vy
    if has(b, Body) {
        dvx = dvx - b.Body.vx
        dvy = dvy - b.Body.vy
    }
    if sqrt(dvx * dvx + dvy * dvy) > 5 {
        a.Health.hp = max(a.Health.hp - 10, 0)
    }
}

@event on_tick(e) with Health, Sprite {
    hp := e.Health.hp
    if hp <= 0 {
        despawn(e)
        return
    }
    c := clamp(hp / 100, 0, 1)
    e.Sprite.g = c
    e.Sprite.b = c
}
