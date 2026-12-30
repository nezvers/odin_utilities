#+build !js

package ui_harness

import ui ".."

// A font where every character is half as wide as it is high: no framework needed to test a layout
@(thread_local)
measure_calls: int          // how often the ui asked the measure proc (per test thread)

testMeasure :: proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
    measure_calls += 1
    return {f32(len(text)) * font_size * 0.5, font_size}
}

TestStorage :: ui.Storage(64, 128, 32, 1024)

// What the styles of the tests saw
Seen :: struct {
    kinds: [ui.StyleKind]int,
    last: [ui.StyleKind]ui.DrawInfo,
    clip_begin: int,
    clip_end: int,
    focused: [64]ui.Id,
    focused_count: int,
}

@(thread_local)
seen: Seen            // per test thread: the tests run in parallel

testStyle :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    seen.kinds[info.kind] += 1
    seen.last[info.kind] = info^
    if .FOCUSED in info.flags && seen.focused_count < len(seen.focused) {
        seen.focused[seen.focused_count] = info.id
        seen.focused_count += 1
    }
}

testClip :: proc(ctx: ^ui.Context, rect: ui.Rect, begin: bool) {
    if begin { seen.clip_begin += 1 } else { seen.clip_end += 1 }
}

makeStyle :: proc() -> ui.Style {
    style: ui.Style = {metrics = ui.DEFAULT_METRICS, clip = testClip}
    for &entry in style.procs {
        entry = testStyle
    }
    return style
}

Harness :: struct {
    storage: TestStorage,
    ctx: ui.Context,
    style: ui.Style,
}

harnessInit :: proc(harness: ^Harness) {
    harness.style = makeStyle()
    ui.UiInit(&harness.ctx, &harness.storage, testMeasure)
    seen = {}
}

frame :: proc(harness: ^Harness, input: ui.Input = {}, screen: ui.Vec2 = {400, 300}) {
    ui.UiBegin(&harness.ctx, input, 1.0 / 60, screen, &harness.style)
}

pointerAt :: proc(position: ui.Vec2, down: bool = false, pressed: bool = false, released: bool = false) -> ui.Input {
    return {mouse_position = position, mouse_down = down, mouse_pressed = pressed, mouse_released = released}
}

near :: proc(a: f32, b: f32) -> bool {
    return abs(a - b) < 0.01
}

InspectorStorage :: ui.Storage(512, 512, 128, 8192)

insideScreen :: proc(rect: ui.Rect, screen: ui.Vec2) -> bool {
    return rect.x >= -0.01 && rect.y >= -0.01 && rect.x + rect.z <= screen.x + 0.01 && rect.y + rect.w <= screen.y + 0.01
}
