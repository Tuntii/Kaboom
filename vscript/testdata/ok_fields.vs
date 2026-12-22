// color by health, delete at zero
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
