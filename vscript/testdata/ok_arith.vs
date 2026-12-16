@event on_tick(e) {
    a := 1 + 2 * 3
    b := (a - 4) / 2 % 3
    c := -a
    d := a < b && !(c >= 0) || b == a
    a = d != false
}
