@event on_spawn(e) with Transform {
    x := clamp(abs(e.Transform.x), 0, max(1, min(2, 3)))
    y := floor(sqrt(x)) + dt() * tick()
    if !has(e, Body) {
        add(e, Body)
    }
    remove(e, Sprite)
    log(y)
}
