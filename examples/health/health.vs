// Sağlık gösterimi: yalnız sert çarpışma hp'yi 10 düşürür, renk hp ile solar, hp bitince varlık silinir.
@component Health { hp f32 @[min: 0, max: 100, unit: 'hp'] }

// Göreli hız eşiği (m/s) aşılan her temas tick'inde hp 10 düşer. Duvarın Body'si yoktur.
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
