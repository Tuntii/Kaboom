@event on_tick(e) {
    x := 1
    if x < 2 {
        x = 2
    } else if x == 3 {
        x = 4
    } else {
        y := 5
        x = y
    }
}
