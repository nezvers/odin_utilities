package main

// `odin run spatial/impostor/tool/bench -o:speed [-- --quick]`
//
// What the CPU side of a forest of impostor cards costs, in microseconds per frame (the median of several frames):
//   select   `foliage.Select` for a camera with a frustum, by the range of the layer
//   plants   the plants of the selected cells: made cold (`Scatter`) and from the warm cache (`CacheGet`)
//   bucket   `CardsBucket` for N plants: the layout of every quad and the grouping by view, with and without the hand over fields, against one `Place` a plant (the least a renderer would do)
//   frame    select, plants and bucket together for the demo's settings: what a frame of the forest demo spends before the GPU draws
// The numbers say nothing about the GPU. Run with `-o:speed`: a debug build says nothing.

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:time"
import fl "../../../foliage"
import geo "../../../geometry3d"
import im "../.."

FRAMES: int = 15
VIEWS :: 25

flatHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) { return 0, true }
flatNormal :: proc(user: rawptr, x, z: f32) -> [3]f32 { return {0, 1, 0} }

median :: proc(values: []f64) -> f64 {
    slice.sort(values)
    return values[len(values) / 2]
}

// the time of `work` in microseconds, the median of `FRAMES` runs
measure :: proc(work: proc(user: rawptr), user: rawptr) -> f64 {
    values: []f64 = make([]f64, FRAMES)
    defer delete(values)
    for i in 0 ..< FRAMES {
        started: time.Tick = time.tick_now()
        work(user)
        values[i] = f64(time.duration_nanoseconds(time.tick_since(started))) / 1000
    }
    return median(values)
}

Scene :: struct {
    layer:     fl.Layer,
    ground:    fl.Ground,
    cache:     fl.Cache,
    cells:     []fl.CellRef,
    count:     int,
    eye:       [3]f32,
    frustum:   geo.Frustum,
    plants:    []fl.Instance,
    instances: []im.CardInstance,
    quads:     []im.CardQuad,
    starts:    [VIEWS + 1]int,
    card:      im.Card,
    grid:      im.Grid,
    hand_over: f32,
    n:         int,
}

sceneMake :: proc(far: f32, slots: int) -> ^Scene {
    scene: ^Scene = new(Scene)
    scene.layer = {seed = 21, cell = 16, per_cell = 14, min_distance = 9, scale_min = 1.4, scale_max = 2.4, slope_max = 0.5, height_min = -1, height_max = 1, variants = 1, height_pad = 16}
    fl.LayerLods(&scene.layer, {far})
    scene.ground = {height = flatHeight, normal = flatNormal}
    fl.CacheInit(&scene.cache, make([]fl.CacheSlot, slots), make([]fl.Instance, slots * 14), 14)
    scene.cells = make([]fl.CellRef, fl.SelectCapacity(&scene.layer))
    scene.eye = {0, 40, 0}
    forward: [3]f32 = {0, -0.3, 1}
    scene.frustum = geo.FrustumFromCamera(scene.eye, forward, {0, 1, 0}, math.to_radians(f32(60)), 16.0 / 9.0, 0.5, far)
    scene.grid = im.GridMake(VIEWS)
    scene.card = {offset = {0, 3.2, 0}, reach = 3.2, radius = 3.8}
    scene.hand_over = 120
    return scene
}

selectWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    scene.count = fl.Select(&scene.layer, scene.ground, {eye = scene.eye, frustum = scene.frustum, use_frustum = true}, 0, scene.cells)
}

coldWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    list: [64]fl.Instance
    total: int = 0
    for cell in scene.cells[:scene.count] { total += fl.Scatter(&scene.layer, scene.ground, nil, cell.cx, cell.cz, 0, list[:]) }
    scene.n = total
}

warmWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    total: int = 0
    for cell in scene.cells[:scene.count] { total += len(fl.CacheGet(&scene.cache, &scene.layer, scene.ground, nil, cell.cx, cell.cz, 0)) }
    scene.n = total
}

bucketWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    scene.n = im.CardsBucket(scene.card, scene.grid, scene.instances[:scene.n], scene.eye, scene.quads, scene.starts[:], scene.hand_over)
}

bucketPlainWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    scene.n = im.CardsBucket(scene.card, scene.grid, scene.instances[:scene.n], scene.eye, scene.quads, scene.starts[:])
}

placeWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    sum: f32 = 0
    for instance in scene.instances[:scene.n] {
        placed: im.Placement = im.Place(scene.card, scene.grid, instance.position, instance.scale, instance.turn, scene.eye)
        sum += placed.center.x
    }
    scene.starts[0] = int(sum) & 1
}

frameWork :: proc(user: rawptr) {
    scene: ^Scene = cast(^Scene)user
    selectWork(user)
    meshes, cards: int
    reach: f32 = math.sqrt(scene.card.reach * scene.card.reach + scene.card.radius * scene.card.radius)
    for cell in scene.cells[:scene.count] {
        for plant, i in fl.CacheGet(&scene.cache, &scene.layer, scene.ground, nil, cell.cx, cell.cz, 0) {
            key: u32 = u32(cell.cx) * 73856093 ~ u32(cell.cz) * 19349663 ~ u32(i) * 83492791
            limit: f32 = im.HandOverSwitch(scene.hand_over, key)
            centre: [3]f32 = plant.position + {0, scene.card.offset.y * plant.scale, 0}
            d: [3]f32 = centre - scene.eye
            mesh, card := im.HandOverFade(math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z), limit, reach * plant.scale)
            if mesh > 0 { meshes += 1 }
            if card > 0 && cards < len(scene.instances) {
                scene.instances[cards] = {position = plant.position, scale = plant.scale, turn = im.TurnOfFoliageYaw(plant.yaw), key = key}
                cards += 1
            }
        }
    }
    scene.n = im.CardsBucket(scene.card, scene.grid, scene.instances[:cards], scene.eye, scene.quads, scene.starts[:], scene.hand_over)
    _ = meshes
}

main :: proc() {
    fars: []f32 = {300, 600, 1200, 2400}
    sizes: []int = {1000, 10000, 40000, 100000}
    for argument in os.args[1:] {
        if argument == "--quick" {
            fars = {300, 600}
            sizes = {1000, 10000}
            FRAMES = 5
        }
    }
    fmt.printfln("impostor CPU cost, microseconds per frame (median of %d), flat forest of about 4 plants a 16 m cell, 60 degree view\n", FRAMES)
    fmt.printfln("%-10s %8s %8s %10s %10s %10s %10s", "range m", "cells", "plants", "select", "cold", "warm", "frame")
    for far in fars {
        scene: ^Scene = sceneMake(far, 16384)
        scene.instances = make([]im.CardInstance, 400000)
        scene.quads = make([]im.CardQuad, 400000)
        select_us: f64 = measure(selectWork, scene)
        cells: int = scene.count
        cold_us: f64 = measure(coldWork, scene)
        plants: int = scene.n
        warmWork(scene)
        warm_us: f64 = measure(warmWork, scene)
        frame_us: f64 = measure(frameWork, scene)
        fmt.printfln("%-10.0f %8d %8d %10.0f %10.0f %10.0f %10.0f", far, cells, plants, select_us, cold_us, warm_us, frame_us)
    }
    fmt.printfln("\n%-10s %12s %12s %12s %10s", "plants", "place only", "bucket", "bucket+fade", "ns/plant")
    scene: ^Scene = sceneMake(600, 16)
    scene.instances = make([]im.CardInstance, 100000)
    scene.quads = make([]im.CardQuad, 100000)
    for count in sizes {
        for i in 0 ..< count {
            // spread over 600 m around the camera, a stable key each
            a: f32 = f32(i) * 2.399963
            r: f32 = 5 + 595 * f32(i % 997) / 997
            scene.instances[i] = {position = {math.cos(a) * r, 0, math.sin(a) * r}, scale = 1.4 + f32(i % 10) * 0.1, turn = f32(i % 63) * 0.1, key = u32(i) * 2654435761}
        }
        scene.n = count
        place_us: f64 = measure(placeWork, scene)
        scene.n = count
        plain_us: f64 = measure(bucketPlainWork, scene)
        scene.n = count
        fade_us: f64 = measure(bucketWork, scene)
        fmt.printfln("%-10d %12.0f %12.0f %12.0f %10.1f", count, place_us, plain_us, fade_us, plain_us * 1000 / f64(count))
    }
}
