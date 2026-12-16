@event on_tick(e) {
    for i in 0 .. 10 {
        if i == 2 {
            continue
        }
        if i > 5 {
            break
        }
    }
    k := 0
    for k < 3 {
        k = k + 1
        if k == 1 { continue }
        break
    }
}
