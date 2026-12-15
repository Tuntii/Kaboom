// alan yazımından sonra gelen deyimlerde okuma ifadenin geri kalanını atlamamalı
@event on_tick(e) with Health {
    e.Health.hp = 1
    x := 1 + e.Health.hp * 2
    x = e.Health.hp + 2
    if e.Health.hp > 0 {
        x = 0
    }
    for e.Health.hp < 3 {
        break
    }
}
