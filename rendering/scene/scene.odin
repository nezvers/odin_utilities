package render_scene

// A scene for a GPU drawer: cubes, spheres, capsules and world space triangles as 96 byte instances (six vec4, as the official Box3D samples'
// instance structs), opaque and transparent apart, sorted for drawing. The caller owns every array (`SceneInit`); nothing grows: an
// instance past a kind's capacity is counted in `dropped` and left out. The drawers of the glues (glue_raylib, glue_karl2d) draw it with a
// depth buffer, the sun, the sky light, shadows, ambient occlusion and the tone map.
//
//     scene: Scene
//     SceneInit(&scene, storage, highlight, sort_pairs, sort_scratch, keys)   // once: the caller's arrays
//     SceneClear(&scene)                                                       // each frame
//     SceneAppend(&scene, .CUBE, InstanceBox(axes, position, color, material))
//     SceneFinish(&scene, eye)                                                 // sorts; the drawer reads SceneInstances

import "core:math"

Kind :: enum u8 { CUBE, SPHERE, CAPSULE, TRIANGLE }

// The kinds that go into the depth only pass of a multisampled target (`Settings.msaa_prepass`): the rasterized ones. Spheres and capsules
// write their depth in the shader, which turns early depth rejection off for them anyway, and their colour covers only the samples of their
// alpha to coverage: a prepass gave the rest their depth with no colour, so the sky failed there and their silhouettes kept the clear colour
PREPASS_KINDS :: bit_set[Kind]{.CUBE, .TRIANGLE}

// Six vec4. Cube: rows = rotation * scale | position. Sphere: rows = rotation | centre, params.x = radius. Capsule: rows = rotation | centre,
// params.xy = half length (along the local x), radius. Triangle: rows = the three corners, params.xyz = the face normal. color = linear rgb,
// alpha; material = metallic, roughness, ground grid (1), grid cell.
Instance :: struct {
    row0, row1, row2: [4]f32,
    color:            [4]f32,
    params:           [4]f32,
    material:         [4]f32,
}
#assert(size_of(Instance) == 96)

// The arrays the sort of `SceneFinish` works in: `pairs` two arrays of at least the largest cube, sphere or capsule capacity, `scratch` as long,
// `keys` at least as long as the transparent instances of a frame that are sorted (more than 4096 keep their order)
SortStorage :: struct {
    pairs:   [2][][2]u32,
    scratch: []Instance,
    keys:    []f32,
}

// Opaque instances per kind from the front of its array, transparent ones (alpha under 0.99, as IsTransparent of the official renderer) from
// the back; `highlight` copies of the instances appended with `highlight` set (a selected body, for its outline)
Scene :: struct {
    storage:         [Kind][]Instance,
    opaque_count:    [Kind]int,
    clear_count:     [Kind]int,
    dropped:         int,
    highlight:       [Kind][]Instance,
    highlight_count: [Kind]int,
    sort:            SortStorage,
}

SceneInit :: proc(scene: ^Scene, storage: [Kind][]Instance, highlight: [Kind][]Instance, sort: SortStorage) {
    scene^ = {storage = storage, highlight = highlight, sort = sort}
}

SceneClear :: proc(scene: ^Scene) {
    scene.opaque_count = {}
    scene.clear_count = {}
    scene.highlight_count = {}
    scene.dropped = 0
}

SceneAppend :: proc(scene: ^Scene, kind: Kind, instance: Instance, highlight: bool = false) {
    if highlight && scene.highlight_count[kind] < len(scene.highlight[kind]) {
        scene.highlight[kind][scene.highlight_count[kind]] = instance
        scene.highlight_count[kind] += 1
    }
    all: []Instance = scene.storage[kind]
    if scene.opaque_count[kind] + scene.clear_count[kind] >= len(all) {
        scene.dropped += 1
        return
    }
    if instance.color.a < 0.99 {
        scene.clear_count[kind] += 1
        all[len(all) - scene.clear_count[kind]] = instance
    } else {
        all[scene.opaque_count[kind]] = instance
        scene.opaque_count[kind] += 1
    }
}

// The opaque instances of a kind (near to far after SceneFinish, but the triangles) and the transparent ones (far to near)
SceneInstances :: proc(scene: ^Scene, kind: Kind) -> (opaque, transparent: []Instance) {
    all: []Instance = scene.storage[kind]
    return all[:scene.opaque_count[kind]], all[len(all) - scene.clear_count[kind]:]
}

// The highlighted instances of a kind, for the drawer's outline
SceneHighlight :: proc(scene: ^Scene, kind: Kind) -> []Instance {
    return scene.highlight[kind][:scene.highlight_count[kind]]
}

SceneHighlightAny :: proc(scene: ^Scene) -> bool {
    for kind in Kind {
        if scene.highlight_count[kind] > 0 { return true }
    }
    return false
}

// Every instance appended since the last clear, opaque and transparent, of all kinds
SceneCount :: proc(scene: ^Scene) -> (count: int) {
    for kind in Kind { count += scene.opaque_count[kind] + scene.clear_count[kind] }
    return
}

// Colours given in sRGB go linear for the shading (SrgbToLinear of the official gfx/utility.h)
SrgbToLinear :: proc "contextless" (c: f32) -> f32 {
    return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
}

ColorLinear :: proc "contextless" (srgb: [4]f32) -> [4]f32 {
    return {SrgbToLinear(srgb.r), SrgbToLinear(srgb.g), SrgbToLinear(srgb.b), srgb.a}
}

// metallic, roughness, and the procedural ground grid of `grid_cell` (0: none)
InstanceMaterial :: proc "contextless" (metallic, roughness: f32, grid_cell: f32 = 0) -> [4]f32 {
    return {metallic, roughness, 1 if grid_cell > 0 else 0, grid_cell}
}

// The rows of a placed shape: `axes` its local x, y and z in the world (scaled by the size for a cube, unit for a sphere or capsule)
@(private)
axisRows :: proc "contextless" (axes: [3]Vec3, p: Vec3) -> (row0, row1, row2: [4]f32) {
    x, y, z := axes[0], axes[1], axes[2]
    return {x.x, y.x, z.x, p.x}, {x.y, y.y, z.y, p.y}, {x.z, y.z, z.z, p.z}
}

// A box: `axes` its local axes scaled by its full size (the unit cube has corners at +-0.5)
InstanceBox :: proc "contextless" (axes: [3]Vec3, center: Vec3, color, material: [4]f32) -> Instance {
    r0, r1, r2 := axisRows(axes, center)
    return {r0, r1, r2, color, {}, material}
}

InstanceSphere :: proc "contextless" (axes: [3]Vec3, center: Vec3, radius: f32, color, material: [4]f32) -> Instance {
    r0, r1, r2 := axisRows(axes, center)
    return {r0, r1, r2, color, {radius, 0, 0, 0}, material}
}

// A capsule along its local x axis, centred at `center`
InstanceCapsule :: proc "contextless" (axes: [3]Vec3, center: Vec3, half_length, radius: f32, color, material: [4]f32) -> Instance {
    r0, r1, r2 := axisRows(axes, center)
    return {r0, r1, r2, color, {half_length, radius, 0, 0}, material}
}

// A world space triangle with its face normal (both sides are drawn, the shader turns the normal toward the eye)
InstanceTriangle :: proc "contextless" (a, b, c: Vec3, color, material: [4]f32) -> Instance {
    n: Vec3 = normalize(cross(b - a, c - a))
    return {{a.x, a.y, a.z, 1}, {b.x, b.y, b.z, 1}, {c.x, c.y, c.z, 1}, color, {n.x, n.y, n.z, 0}, material}
}

// The centre of an instance, for the orders of SceneFinish
@(private)
instanceCenter :: proc "contextless" (kind: Kind, instance: ^Instance) -> Vec3 {
    if kind == .TRIANGLE {
        return (instance.row0.xyz + instance.row1.xyz + instance.row2.xyz) / 3
    }
    return {instance.row0.w, instance.row1.w, instance.row2.w}
}

// End of the frame's recording: the opaque cubes, spheres and capsules near to far from `eye` (the depth test then rejects the hidden
// fragments before they are shaded: box3d Large Pyramid on a Steam Deck 0.22 to 0.26 ms less per frame), the transparent ones of each kind far
// to near (an insertion sort: a frame has few; more than 4096 keep their order). Triangles keep the order they were appended in: a caller may
// draw a hull over a hull in the same planes and the later one must win, which a sort by the centre of each triangle breaks.
SceneFinish :: proc(scene: ^Scene, eye: Vec3) {
    for kind in ([]Kind{.CUBE, .SPHERE, .CAPSULE}) {
        opaque, _ := SceneInstances(scene, kind)
        sortNearFirst(scene, kind, opaque, eye)
    }
    for kind in Kind {
        _, clear := SceneInstances(scene, kind)
        if len(clear) < 2 || len(clear) > 4096 || len(clear) > len(scene.sort.keys) { continue }
        keys: []f32 = scene.sort.keys[:len(clear)]
        for &instance, i in clear {
            d: Vec3 = instanceCenter(kind, &instance) - eye
            keys[i] = dot(d, d)
        }
        for i in 1 ..< len(clear) {
            key: f32 = keys[i]
            value: Instance = clear[i]
            j: int = i - 1
            for j >= 0 && keys[j] < key {
                keys[j + 1] = keys[j]
                clear[j + 1] = clear[j]
                j -= 1
            }
            keys[j + 1] = key
            clear[j + 1] = value
        }
    }
}

// A stable radix sort on the top 16 bits of the squared distance (a positive float keeps its order as bits; 7 bits of mantissa are about 1 %
// of the distance, enough for an order of draws); a kind with more instances than the sort arrays stays as it is
@(private)
sortNearFirst :: proc(scene: ^Scene, kind: Kind, opaque: []Instance, eye: Vec3) {
    n: int = len(opaque)
    if n < 2 || n > len(scene.sort.pairs[0]) || n > len(scene.sort.pairs[1]) || n > len(scene.sort.scratch) { return }
    a: [][2]u32 = scene.sort.pairs[0][:n]
    b: [][2]u32 = scene.sort.pairs[1][:n]
    for &instance, i in opaque {
        d: Vec3 = instanceCenter(kind, &instance) - eye
        a[i] = {transmute(u32)dot(d, d) >> 16, u32(i)}
    }
    for pass in 0 ..< 2 {
        shift: u32 = u32(pass * 8)
        counts: [257]int
        for p in a { counts[((p[0] >> shift) & 0xFF) + 1] += 1 }
        for k in 1 ..< 257 { counts[k] += counts[k - 1] }
        for p in a {
            k: u32 = (p[0] >> shift) & 0xFF
            b[counts[k]] = p
            counts[k] += 1
        }
        a, b = b, a
    }
    for p, i in a { scene.sort.scratch[i] = opaque[p[1]] }
    copy(opaque, scene.sort.scratch[:n])
}
