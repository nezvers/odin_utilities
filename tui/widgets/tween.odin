package widgets

import "core:testing"
import "core:time"

// A value that eases toward a target on `ui.now`, for the modal fade and anything a program wants to animate (a gauge, a scrolling offset). It is
// a few numbers in the caller's own struct. The `tween` library of odin_utilities has steps, loops and a handle pool, which is more than a widget
// needs here, and it runs on frame deltas where the widgets run on the time of the frame (tests set `ui.now`).

TWEEN_DURATION_DEFAULT :: 200 * time.Millisecond

UiTweenState :: struct {
    from: f64,
    target: f64,
    start: time.Tick,
    duration: time.Duration,
    ready: bool,                                         // false: the first `UiTween` puts the value on its target at once
}

// Puts the value at `value` with no movement; the next `UiTween` with another target starts moving from there.
UiTweenSet :: proc(state: ^UiTweenState, value: f64) {
    state^ = {from = value, target = value, ready = true}
}

// Where a value heading for `target` is this frame. The first call puts it there; after that, when `target` changes it moves over `duration`
// (also when it was still on its way, from where it is). While it moves `ui.animating` is set and `UiTimeout` asks for frames.
UiTween :: proc(ui: ^Ui, state: ^UiTweenState, target: f64, duration: time.Duration = TWEEN_DURATION_DEFAULT) -> f64 {
    if !state.ready {
        UiTweenSet(state, target)
        return target
    }
    if target != state.target {
        state.from = UiTweenValue(state, ui.now)
        state.target = target
        state.start = ui.now
        state.duration = duration
    }
    if UiTweenRunning(state, ui.now) {
        ui.animating = true
    }
    return UiTweenValue(state, ui.now)
}

UiTweenRunning :: proc(state: ^UiTweenState, now: time.Tick) -> bool {
    return state.ready && state.duration > 0 && time.tick_diff(state.start, now) < state.duration
}

UiTweenValue :: proc(state: ^UiTweenState, now: time.Tick) -> f64 {
    if !UiTweenRunning(state, now) {
        return state.target
    }
    progress: f64 = clamp(f64(time.tick_diff(state.start, now)) / f64(state.duration), 0, 1)
    inverse: f64 = 1 - progress
    eased: f64 = 1 - inverse * inverse * inverse         // out cubic: fast first, settles softly
    return state.from + (state.target - state.from) * eased
}

// Milliseconds the program can wait for input before something needs a frame by itself (a toast sliding or expiring, a tooltip opening, a
// tween), at most `wait_ms` (-1: no limit).
UiTimeout :: proc(ui: ^Ui, wait_ms: int) -> int {
    result: int = ToastsTimeout(ui, wait_ms)
    result = TooltipTimeout(ui, result)
    if ui.animating {
        result = 16 if result < 0 else min(16, result)   // a frame at 60 fps while something moves
    }
    return result
}

@(test)
UiTweenTest :: proc(t: ^testing.T) {
    ui: ^Ui = new(Ui)
    defer free(ui)
    ui.now = time.tick_now()
    state: UiTweenState
    testing.expect_value(t, UiTween(ui, &state, 5), 5)   // the first call is already there
    testing.expect(t, !ui.animating)

    testing.expect_value(t, UiTween(ui, &state, 9, 100 * time.Millisecond), 5)
    testing.expect(t, ui.animating)
    ui.now = time.tick_add(ui.now, 50 * time.Millisecond)
    halfway: f64 = UiTween(ui, &state, 9, 100 * time.Millisecond)
    testing.expect(t, halfway > 7 && halfway < 9)        // eased out: past the middle at half the time
    ui.now = time.tick_add(ui.now, 60 * time.Millisecond)
    ui.animating = false
    testing.expect_value(t, UiTween(ui, &state, 9, 100 * time.Millisecond), 9)
    testing.expect(t, !ui.animating)

    // a new target in the middle starts from where the value is
    UiTweenSet(&state, 0)
    UiTween(ui, &state, 10, 100 * time.Millisecond)
    ui.now = time.tick_add(ui.now, 50 * time.Millisecond)
    mid: f64 = UiTween(ui, &state, 0, 100 * time.Millisecond)
    testing.expect(t, mid > 7)
    testing.expect_value(t, UiTweenValue(&state, time.tick_add(ui.now, 100 * time.Millisecond)), 0)

    ui.animating = true
    testing.expect_value(t, UiTimeout(ui, 100), 16)
    ui.animating = false
    testing.expect_value(t, UiTimeout(ui, 100), 100)
}
