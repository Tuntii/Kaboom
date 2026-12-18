// Sağlık gösterimi: her çarpışmada hp 10 düşer, renk hp ile solar, hp bitince varlık silinir.
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] }

@event on_collision(a, b) with Health {
    a.Health.hp = max(a.Health.hp - 10, 0)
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
