package box3d_odin

import "core:fmt"

import b3 "box3d"

// Frame time profile (the left panel of the C++ host, key I): the last PROFILE_CAPACITY world steps, one row per timer of b3.Profile with the
// smoothed value now, the average and the maximum over the history in ms, and a bar of the value against the whole step.

PROFILE_CAPACITY :: 256
PROFILE_ROW_COUNT :: 23
PROFILE_NOW_WINDOW :: 10

PROFILE_ROW_NAMES: [PROFILE_ROW_COUNT]string = {
    "step", "pairs", "collide", "solve", "solver setup", "constraints", "prepare", "integrate velocities", "warm start", "solve impulses",
    "integrate positions", "relax impulses", "restitution", "store impulses", "split islands", "transforms", "sensor hits", "joint events",
    "hit events", "refit", "bullets", "sleep islands", "sensors",
}

// The ring buffer of the profiles; lives in the context, so a restart clears it with the rest
ProfileHistory :: struct {
    values: [PROFILE_CAPACITY][PROFILE_ROW_COUNT]f32,
    count: int,
    next: int,
}

// b3.Profile is 23 floats in the order of PROFILE_ROW_NAMES
#assert(size_of(b3.Profile) == size_of([PROFILE_ROW_COUNT]f32))

ProfileRecord :: proc(history: ^ProfileHistory, profile: b3.Profile) {
    history.values[history.next] = transmute([PROFILE_ROW_COUNT]f32)profile
    history.next = (history.next + 1) % PROFILE_CAPACITY
    history.count = min(history.count + 1, PROFILE_CAPACITY)
}

// Which C++ samples hide the panel (`HasProfile` false) and the Solver section (`HasSolverControls` false). The solver controls are hidden in
// the samples that have no world step to tune: the distance, cast and manifold tests, the hull editors, the tree and SAT benchmarks.
SampleHasProfile :: proc(sample: ^Sample) -> bool {
    switch sample.name {
    case "SAT vs GJK", "Hull Ghost Manifold", "Sphere Ghost Manifold", "Ghost Oracle", "Replay Viewer":
        return false
    }
    return true
}

SampleHasSolverControls :: proc(sample: ^Sample) -> bool {
    if sample.category == "Manifold" { return false }
    switch sample.name {
    case "SAT vs GJK", "Mesh Scale", "Shape Cast", "Initial Overlap", "Encroach Cast", "Distance Debug", "Shape Distance", "Time of Impact",
         "Box Hull", "Hull Reduction", "Hull Transform", "Capsule Mass", "Replay Viewer":
        return false
    }
    return !(sample.category == "Tree" && sample.name == "Benchmark")
}

PROFILE_PANEL_WIDTH :: 400
PROFILE_ROW_HEIGHT :: 16
PROFILE_FONT :: 13

// The panel in the lower left of the 3D view, `x` is the left edge and `bottom` the lowest pixel
ProfilePanel :: proc(backend: ^Backend, history: ^ProfileHistory, x: f32, bottom: f32) {
    height: f32 = f32(PROFILE_ROW_COUNT + 1) * PROFILE_ROW_HEIGHT + 8
    panel: Rect = {x, bottom - height, PROFILE_PANEL_WIDTH, height}
    backend.rect(panel, UI_COLOR_PANEL)

    // oldest first: the ring starts at `next` when it is full
    first: int = (history.next - history.count + PROFILE_CAPACITY) % PROFILE_CAPACITY
    now: [PROFILE_ROW_COUNT]f32
    average: [PROFILE_ROW_COUNT]f32
    peak: [PROFILE_ROW_COUNT]f32
    window: int = min(history.count, PROFILE_NOW_WINDOW)
    for i in 0 ..< history.count {
        slot: int = (first + i) % PROFILE_CAPACITY
        for row in 0 ..< PROFILE_ROW_COUNT {
            value: f32 = history.values[slot][row]
            average[row] += value
            peak[row] = max(peak[row], value)
            if i >= history.count - window { now[row] += value }
        }
    }
    for row in 0 ..< PROFILE_ROW_COUNT {
        if history.count > 0 { average[row] /= f32(history.count) }
        if window > 0 { now[row] /= f32(window) }
    }

    columns: [4]f32 = {x + 6, x + 150, x + 205, x + 260}
    y: f32 = panel.y + 4
    backend.text("ms", {columns[0], y}, PROFILE_FONT, UI_COLOR_TITLE)
    backend.text("now", {columns[1], y}, PROFILE_FONT, UI_COLOR_TITLE)
    backend.text("avg", {columns[2], y}, PROFILE_FONT, UI_COLOR_TITLE)
    backend.text("max", {columns[3], y}, PROFILE_FONT, UI_COLOR_TITLE)
    y += PROFILE_ROW_HEIGHT
    bar_x: f32 = x + 315
    bar_width: f32 = PROFILE_PANEL_WIDTH - 321
    for row in 0 ..< PROFILE_ROW_COUNT {
        buffer: [3][16]byte
        backend.text(PROFILE_ROW_NAMES[row], {columns[0], y}, PROFILE_FONT, UI_COLOR_TEXT)
        backend.text(fmt.bprintf(buffer[0][:], "%.3f", now[row]), {columns[1], y}, PROFILE_FONT, UI_COLOR_TEXT)
        backend.text(fmt.bprintf(buffer[1][:], "%.3f", average[row]), {columns[2], y}, PROFILE_FONT, UI_COLOR_TEXT)
        backend.text(fmt.bprintf(buffer[2][:], "%.3f", peak[row]), {columns[3], y}, PROFILE_FONT, UI_COLOR_TEXT)
        backend.rect({bar_x, y + 3, bar_width, PROFILE_ROW_HEIGHT - 6}, UI_COLOR_WIDGET)
        if now[0] > 0 {
            backend.rect({bar_x, y + 3, bar_width * clamp(now[row] / now[0], 0, 1), PROFILE_ROW_HEIGHT - 6}, UI_COLOR_ACTIVE)
        }
        y += PROFILE_ROW_HEIGHT
    }
}
