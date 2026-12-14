#+build js
package demo_kit

// A page cannot tell or change whether the screen is powered (screen.odin is the desktop side)

ScreenAsleep :: proc() -> bool {
    return false
}

ScreenWake :: proc() -> (woken: bool) {
    return false
}
