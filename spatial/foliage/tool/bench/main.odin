package main

// What the library costs: making the plants of one cell, choosing the cells of a view, a whole frame with a cold and a warm cache. A flat ground, so the numbers are the library's.

import "core:fmt"
import "core:time"
import fl "../.."
import geo "../../../geometry3d"

flatHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) { return 1, true }
flatNormal :: proc(user: rawptr, x, z: f32) -> [3]f32 { return {0, 1, 0} }

slots: [4096]fl.CacheSlot
store: [4096 * 300]fl.Instance
cells: [4096]fl.CellRef
one: [300]fl.Instance

main :: proc() {
    layer: fl.Layer = {seed = 1, cell = 16, per_cell = 300, scale_min = 1, scale_max = 2, slope_max = 0.7, height_min = -10, height_max = 10, variants = 3, height_pad = 2}
    fl.LayerLods(&layer, {60, 130, 240})
    ground: fl.Ground = {height = flatHeight, normal = flatNormal, world_low = 0, world_high = 2}
    eye: [3]f32 = {500, 5, 500}
    view: fl.View = {eye = eye, use_frustum = true, frustum = geo.FrustumFromCamera(eye, {1, 0, 0.2}, {0, 1, 0}, 1.2, 1.78, 0.1, 400)}
    cache: fl.Cache
    fl.CacheInit(&cache, slots[:], store[:], 300)

    rounds :: 2000
    start: time.Tick = time.tick_now()
    total: int = 0
    for i in 0 ..< rounds { total += fl.Scatter(&layer, ground, nil, i, 3, 0, one[:]) }
    scatter_ns: f64 = f64(time.duration_nanoseconds(time.tick_since(start))) / rounds
    fmt.printfln("Scatter, one cell (300 candidates, level 0): %.1f us, %d plants a cell", scatter_ns / 1000, total / rounds)

    start = time.tick_now()
    n: int
    for _ in 0 ..< rounds { n = fl.Select(&layer, ground, view, 0, cells[:]) }
    select_ns: f64 = f64(time.duration_nanoseconds(time.tick_since(start))) / rounds
    fmt.printfln("Select, %d cells in view of %d in range: %.1f us", n, fl.SelectCapacity(&layer), select_ns / 1000)

    frame :: proc(layer: ^fl.Layer, ground: fl.Ground, cache: ^fl.Cache, cells: []fl.CellRef, n: int) -> int {
        plants: int = 0
        for cell in cells[:n] { plants += len(fl.CacheGet(cache, layer, ground, nil, cell.cx, cell.cz, int(cell.lod))) }
        return plants
    }
    start = time.tick_now()
    plants: int = frame(&layer, ground, &cache, cells[:], n)
    cold_ms: f64 = f64(time.duration_nanoseconds(time.tick_since(start))) / 1e6
    start = time.tick_now()
    for _ in 0 ..< 200 { plants = frame(&layer, ground, &cache, cells[:], n) }
    warm_ms: f64 = f64(time.duration_nanoseconds(time.tick_since(start))) / 200 / 1e6
    fmt.printfln("a frame of %d plants: %.2f ms with an empty cache, %.3f ms from the cache", plants, cold_ms, warm_ms)
}
