#+private file
package demo_common

// The world of the biomes demo (4 km a side) in 3D, drawn with the kit's coloured triangles: no 3D backend, the points are projected here. Two ways to be in it, switched with C, Tab or the
// Mode button:
//   fly: a sphere camera moved with `HeightmapSphereSlide`, so it slides along hills and cannot enter the ground. WASD, Space/E up, Ctrl/Q down, Shift fast.
//   walk: a capsule (`HeightmapCapsuleSlide`, exact against the triangles) seen from behind: WASD relative to the view, Space jumps, Shift runs. It walks up and down the terrain, is stopped by cliffs (slopes steeper
//   than about 53 degrees cannot be climbed, it slides down them) and the camera behind it is pulled in with a sweep when a hill is in the way.
// A drag with the left mouse button or the arrows turn the view in both. The mouse also points: the point of the ground under it is found with `HeightmapRaycast` through that pixel.
// The ground is drawn in three levels of detail (every cell, every 4th, every 16th sample around the camera), far to near, each over the coarser one so no crack shows; a triangle is clipped
// against the near plane. The order far to near inside a level is correct for a height field.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import hm ".."
import geo "../../geometry3d"
import oc "../../octree"
import bsp "../../bsp3d"
import csg "../../csg3d"

@(private="package")
demo_fly: kit.Demo = {
    name = "fly",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SCREEN :: kit.Vec2{1280, 720}
NEAR :: f32(0.3)
FOG_START :: f32(500)
FOG_END :: f32(3500)
CAMERA_RADIUS :: f32(2)
STEP :: f32(1) / 60
SKY_TOP :: [3]f32{110, 160, 230}
SKY_HORIZON :: [3]f32{205, 222, 240}
MINIMAP :: kit.Rect{16, 544, 160, 160}

// the character: a capsule of 1.8 m
WALKER_RADIUS :: f32(0.4)
WALKER_HEIGHT :: f32(1.8)
WALK_SPEED :: f32(6)
RUN_SPEED :: f32(14)
JUMP_SPEED :: f32(7.5)
GRAVITY :: f32(22)
SNAP :: f32(0.4)              // how far down a walker on the ground looks for the ground again (walking down a slope)
WALKABLE :: f32(0.6)          // the lowest y of a surface normal a walker stands on
EYE_ABOVE_FEET :: f32(1.5)    // what the third person camera orbits

// levels of detail: a stride of samples, and how many cells around the camera it covers (0: the whole world)
LEVELS :: 3
LEVEL_STRIDE: [LEVELS]int = {1, 4, 16}
LEVEL_REACH: [LEVELS]int = {48, 192, 0}
GRID :: 100                   // samples along a side of a level's grid, at most
CHUNK :: 3000

Mode :: enum { FLY, WALK }
mode: Mode

position: [3]f32              // the fly camera
foot: [3]f32                  // the walker
walker_yaw: f32
walker_speed_y: f32
grounded: bool
distance: f32                 // of the third person camera
eye: [3]f32                   // what is drawn from, either mode
yaw, pitch: f32
fov: f32
speed: f32
looking: bool

// one projected vertex of a level's grid: view space (x right, y up, z forward) and the colour with fog
View :: struct {
    p: [3]f32,
    c: [3]f32,
}
grids: [LEVELS][GRID * GRID]View
vertices: [CHUNK]kit.Vertex
vertex_count: int
triangles: int

map_texture: kit.Texture
map_version: int

pick_valid: bool
pick: [3]f32
pick_distance: f32
pick_error: f32

// Props: stone blocks scattered over the world, kept in an octree. Drawing asks the tree for the ones in the view frustum (`OctreeQueryFrustum`, the same frustum that culls the
// terrain cells), keeps those the terrain does not hide (`HeightmapLineOfSight` from the eye to the top) and draws them far to near; the walker is pushed out of them (spheres along
// the capsule against the boxes found by `OctreeQueryBox`), so one world answers to the heightmap and the octree together.
PROP_COUNT :: 600
props: [PROP_COUNT]geo.Box
prop_count: int
prop_tree: oc.Octree(1024, 4096)
prop_found: [PROP_COUNT]oc.Item
prop_order: [PROP_COUNT]int
prop_distance: [PROP_COUNT]f32
props_in_view: int
props_drawn: int

placeProps :: proc() {
    placeHut()
    oc.OctreeInit(&prop_tree, {{0, terrain.low - 50, 0}, {WORLD_SIZE, terrain.high + 200, WORLD_SIZE}}, 7)
    prop_count = 0
    seed: u32 = 12345
    next :: proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / f32(1 << 24)
    }
    for attempt in 0 ..< PROP_COUNT * 3 {
        if prop_count == PROP_COUNT { break }
        x, z: f32 = 40 + next(&seed) * (WORLD_SIZE - 80), 40 + next(&seed) * (WORLD_SIZE - 80)
        // the first ones around where the walker starts, so there is something to walk into and look at
        if attempt < 200 { x, z = WORLD_SIZE * 0.5 - 150 + next(&seed) * 300, WORLD_SIZE * 0.5 - 150 + next(&seed) * 300 }
        width: f32 = 6 + next(&seed) * 10
        tall: f32 = 10 + next(&seed) * 30
        // on land only, standing on the highest ground under its footprint
        base: f32 = -1e9
        for corner in ([4][2]f32{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}) {
            h, _ := hm.HeightmapHeight(&terrain, x + corner.x * width * 0.5, z + corner.y * width * 0.5)
            base = max(base, h)
        }
        if base <= terrain.low + 0.5 { continue }
        box: geo.Box = {{x - width * 0.5, base - 2, z - width * 0.5}, {x + width * 0.5, base + tall, z + width * 0.5}}
        if hut_ok && geo.OverlapsBoxBox(box, {hut_box.min - {6, 0, 6}, hut_box.max + {6, 0, 6}}) { continue }
        props[prop_count] = box
        oc.OctreeInsert(&prop_tree, box, oc.Item(prop_count))
        prop_count += 1
    }
}

// The hut: a building near the spawn made of wall boxes (a door in the south wall) as a BSP tree of triangles. It answers the walker (`BspCapsuleSlide`), the camera (`BspSphereSweep`)
// and is drawn from the tree itself: `BspVisit` back to front from the eye is the painter's order, so no sorting of its triangles is needed. It stands in the list of props by
// distance as one item (-1), so props in front of it are drawn over it and those behind are covered.
HUT_HALF :: f32(8)
HUT_WALL :: f32(1)
HUT_HEIGHT :: f32(7)
HUT_ITEM :: -1
Small :: bsp.Bsp3(512, 512)
hut_tree: bsp.Bsp3(2048, 2048)
hut_a, hut_b, hut_c: Small                // the parts while the hut is made
hut_mesh: [3][1024]geo.Triangle           // the result of each boolean
hut_scratch: [1024 * 12 + 64]geo.Triangle   // BspScratchSize(1024), the biggest build
hut_box: geo.Box              // the whole hut, for the frustum
hut_ok: bool
hut_door: [3]f32              // the middle of the doorway on the ground

// The 12 triangles of a box, the fronts pointing outward
boxTriangles :: proc(out: []geo.Triangle, at: int, lo, hi: [3]f32) {
    n: int = at
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            corners: [4][3]f32
            for k in 0 ..< 4 {
                c: [3]f32
                c[axis] = hi[axis] if sign == 1 else lo[axis]
                c[u] = hi[u] if (k == 1 || k == 2) else lo[u]
                c[w] = hi[w] if (k == 2 || k == 3) else lo[w]
                corners[k] = c
            }
            outward: [3]f32
            outward[axis] = 1 if sign == 1 else -1
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: geo.Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if dot(cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
}

cross :: proc(a, b: [3]f32) -> [3]f32 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// Looks for flat land around the point below the start camera and builds the hut there; without land (a world made of sea) there is no hut
placeHut :: proc() {
    hut_ok = false
    for step in 1 ..= 60 {
        // rings of candidates around the spawn: the flattest land that is not the sea
        angle: f32 = f32(step) * 2.4
        cx: f32 = WORLD_SIZE * 0.5 + math.cos(angle) * (30 + f32(step) * 6)
        cz: f32 = WORLD_SIZE * 0.3 + math.sin(angle) * (30 + f32(step) * 6)
        low, high: f32 = 1e9, -1e9
        for dz: f32 = -HUT_HALF; dz <= HUT_HALF; dz += 4 {
            for dx: f32 = -HUT_HALF; dx <= HUT_HALF; dx += 4 {
                h, _ := hm.HeightmapHeight(&terrain, cx + dx, cz + dz)
                low, high = min(low, h), max(high, h)
            }
        }
        if low <= terrain.low + 0.5 || high - low > 10 { continue }
        bottom: f32 = low - 3
        top: f32 = high + HUT_HEIGHT
        t: f32 = HUT_WALL
        h: f32 = HUT_HALF
        door: f32 = 2
        // The walls are one mesh made with csg3d: (shell + roof) minus (room + doorway). Every boolean takes two closed meshes as BSP trees and gives a closed mesh again; no two
        // parts share a face (the room is lower than the shell, the doorway starts outside it and ends inside the room), so no hairline gaps are needed.
        box_tree :: proc(tree: ^Small, lo, hi: [3]f32) -> bool {
            tris: [12]geo.Triangle
            boxTriangles(tris[:], 0, lo, hi)
            return bsp.BspBuild(tree, tris[:], hut_scratch[:])
        }
        mesh_tree :: proc(tree: ^Small, tris: []geo.Triangle) -> bool {
            return bsp.BspBuild(tree, tris, hut_scratch[:])
        }
        ok: bool = box_tree(&hut_a, {cx - h, bottom, cz - h}, {cx + h, top, cz + h})
        ok = ok && box_tree(&hut_b, {cx - h - 1, top - 0.5, cz - h - 1}, {cx + h + 1, top + 1.5, cz + h + 1})
        n1, ok1 := csg.CsgMesh(&hut_a, &hut_b, .UNION, hut_mesh[0][:])
        ok = ok && ok1 && mesh_tree(&hut_a, hut_mesh[0][:n1])
        ok = ok && box_tree(&hut_b, {cx - h + t, bottom - 1, cz - h + t}, {cx + h - t, top - t, cz + h - t})
        ok = ok && box_tree(&hut_c, {cx - door, bottom - 2, cz - h - 1}, {cx + door, high + 4.5, cz - h + t + 0.5})
        n2, ok2 := csg.CsgMesh(&hut_b, &hut_c, .UNION, hut_mesh[1][:])
        ok = ok && ok2 && mesh_tree(&hut_b, hut_mesh[1][:n2])
        n3, ok3 := csg.CsgMesh(&hut_a, &hut_b, .DIFFERENCE, hut_mesh[2][:])
        if !(ok && ok3) || !mesh_tree_big(hut_mesh[2][:n3]) { continue }
        hut_box = {{cx - h - 1, bottom, cz - h - 1}, {cx + h + 1, top + 1.5, cz + h + 1}}
        hut_door = {cx, high, cz - h}
        hut_ok = true
        return
    }
}

mesh_tree_big :: proc(tris: []geo.Triangle) -> bool {
    return bsp.BspBuild(&hut_tree, tris, hut_scratch[:])
}

// The hut's triangles as the painter's order gives them, the ones facing the eye only
HutDraw :: struct {
    ctx:   ^kit.Context,
    b:     Basis,
    focal: f32,
}

drawHutTriangle :: proc(user: rawptr, triangle: geo.Triangle) {
    draw: ^HutDraw = (^HutDraw)(user)
    normal: [3]f32 = cross(triangle.b - triangle.a, triangle.c - triangle.a)
    if dot(normal, eye - triangle.a) <= 0 { return }
    length: f32 = math.sqrt(dot(normal, normal))
    if length < 1e-9 { return }
    normal /= length
    shade: f32 = 0.62 + 0.25 * abs(normal.y) + 0.13 * abs(normal.x)
    centre: [3]f32 = (triangle.a + triangle.b + triangle.c) / 3
    rel0: [3]f32 = centre - eye
    far: f32 = math.sqrt(dot(rel0, rel0))
    fog: f32 = clamp((far - FOG_START) / (FOG_END - FOG_START), 0, 1)
    colour: [3]f32 = mix([3]f32{190, 160, 120} * shade, SKY_HORIZON, fog * fog)
    v: [3]View
    for point, k in ([3][3]f32{triangle.a, triangle.b, triangle.c}) {
        rel: [3]f32 = point - eye
        v[k] = {{dot(rel, draw.b.right), dot(rel, draw.b.up), dot(rel, draw.b.forward)}, colour}
    }
    emitTriangle(draw.ctx, v, draw.focal)
}

// The walker's capsule (three spheres) pushed out of every prop it overlaps; `landed` is true when a prop's top holds it up
pushOutOfProps :: proc(at: [3]f32) -> (pushed: [3]f32, landed: bool) {
    pushed = at
    for _ in 0 ..< 3 {
        found: [32]oc.Item
        n: int = oc.OctreeQueryBox(&prop_tree, {{pushed.x - 1, pushed.y - 1, pushed.z - 1}, {pushed.x + 1, pushed.y + WALKER_HEIGHT + 1, pushed.z + 1}}, found[:])
        moved: bool
        for item in found[:n] {
            for height in ([]f32{WALKER_RADIUS, WALKER_HEIGHT * 0.5, WALKER_HEIGHT - WALKER_RADIUS}) {
                contact, hit := geo.PenetrationSphereBox({pushed + {0, height, 0}, WALKER_RADIUS}, props[item])
                if !hit { continue }
                pushed -= contact.normal * contact.depth
                moved = true
                if contact.normal.y < -0.7 { landed = true }
            }
        }
        if !moved { break }
    }
    return
}

// A prop as the visible faces of its box, shaded by direction and fogged like the ground
drawProp :: proc(ctx: ^kit.Context, box: geo.Box, b: Basis, focal: f32) {
    centre: [3]f32 = (box.min + box.max) * 0.5
    rel0: [3]f32 = centre - eye
    far: f32 = math.sqrt(dot(rel0, rel0))
    fog: f32 = clamp((far - FOG_START) / (FOG_END - FOG_START), 0, 1)
    corner :: proc(box: geo.Box, i: int) -> [3]f32 {
        return {box.max.x if i & 1 != 0 else box.min.x, box.max.y if i & 2 != 0 else box.min.y, box.max.z if i & 4 != 0 else box.min.z}
    }
    // faces: the axis, the side (0 low, 1 high), the corner indices around it, the shade
    Face :: struct { axis, side: int, ids: [4]int, shade: f32 }
    faces: [6]Face = {
        {0, 0, {0, 2, 6, 4}, 0.7}, {0, 1, {1, 3, 7, 5}, 0.8},
        {1, 0, {0, 1, 5, 4}, 0.5}, {1, 1, {2, 3, 7, 6}, 1.0},
        {2, 0, {0, 1, 3, 2}, 0.75}, {2, 1, {4, 5, 7, 6}, 0.85},
    }
    for face in faces {
        low: f32 = box.min[face.axis]
        high: f32 = box.max[face.axis]
        if face.side == 0 && eye[face.axis] >= low { continue }
        if face.side == 1 && eye[face.axis] <= high { continue }
        colour: [3]f32 = mix([3]f32{150, 140, 130} * face.shade, SKY_HORIZON, fog * fog)
        v: [4]View
        for k in 0 ..< 4 {
            rel: [3]f32 = corner(box, face.ids[k]) - eye
            v[k] = {{dot(rel, b.right), dot(rel, b.up), dot(rel, b.forward)}, colour}
        }
        emitTriangle(ctx, {v[0], v[1], v[2]}, focal)
        emitTriangle(ctx, {v[0], v[2], v[3]}, focal)
    }
}

drawProps :: proc(ctx: ^kit.Context, b: Basis, focal: f32) {
    n: int = oc.OctreeQueryFrustum(&prop_tree, view_frustum, prop_found[:])
    props_in_view, props_drawn = n, 0
    count: int
    for item in prop_found[:n] {
        box: geo.Box = props[item]
        top: [3]f32 = {(box.min.x + box.max.x) * 0.5, box.max.y, (box.min.z + box.max.z) * 0.5}
        rel: [3]f32 = top - eye
        d: f32 = dot(rel, rel)
        if d > FOG_END * FOG_END * 1.2 { continue }
        // hidden behind a hill: the ground is already drawn, so a prop whose top the eye cannot see is not drawn over it
        if !hm.HeightmapLineOfSight(&terrain, eye, top) { continue }
        // far to near (insertion into the sorted list)
        at: int = count
        for at > 0 && prop_distance[at - 1] < d {
            prop_distance[at], prop_order[at] = prop_distance[at - 1], prop_order[at - 1]
            at -= 1
        }
        prop_distance[at], prop_order[at] = d, int(item)
        count += 1
    }
    if hut_ok && geo.OverlapsFrustumBox(view_frustum, hut_box) {
        centre: [3]f32 = (hut_box.min + hut_box.max) * 0.5 - eye
        d: f32 = dot(centre, centre)
        at: int = count
        for at > 0 && prop_distance[at - 1] < d {
            prop_distance[at], prop_order[at] = prop_distance[at - 1], prop_order[at - 1]
            at -= 1
        }
        prop_distance[at], prop_order[at] = d, HUT_ITEM
        count += 1
    }
    for i in 0 ..< count {
        if prop_order[i] == HUT_ITEM {
            draw: HutDraw = {ctx, b, focal}
            bsp.BspVisit(&hut_tree, eye, &draw, drawHutTriangle, true)
        } else {
            drawProp(ctx, props[prop_order[i]], b, focal)
        }
    }
    flush(ctx)
    props_drawn = count
}

init :: proc(ctx: ^kit.Context) {
    WorldEnsure()
    placeProps()
    fov, speed, distance = 70, 220, 9
    foot = {WORLD_SIZE * 0.5, 0, WORLD_SIZE * 0.5}
    walker_speed_y, walker_yaw = 0, 0
    mode = .FLY
    looking, pick_valid, grounded = false, false, false
    resetCamera()
    map_texture, map_version = {}, -1
}

finit :: proc(ctx: ^kit.Context) {
    if map_texture != {} { kit.TextureUnload(ctx, map_texture) }
    map_texture = {}
}

resetCamera :: proc() {
    position = {WORLD_SIZE * 0.5, vscale * 1.1, WORLD_SIZE * 0.3}
    yaw, pitch = 0, -0.5
    mode = .FLY
    keepOutOfGround()
    eye = position
}

// What moves is never in the ground: lifted out of it when the world changed under it
keepOutOfGround :: proc() {
    hm.HeightmapResolveSphere(&terrain, &position, CAMERA_RADIUS)
    a, b := walkerEnds(foot)
    if hm.HeightmapCapsuleResolve(&terrain, &a, &b, WALKER_RADIUS) { foot = a - {0, WALKER_RADIUS, 0} }
    // (the camera of the frame too: a button pressed while drawing changes the world after the update)
    hm.HeightmapResolveSphere(&terrain, &eye, CAMERA_RADIUS * 0.5)
}

// The centres of the two end spheres of the walker's capsule
walkerEnds :: proc(at: [3]f32) -> (a, b: [3]f32) {
    return at + {0, WALKER_RADIUS, 0}, at + {0, WALKER_HEIGHT - WALKER_RADIUS, 0}
}

toggleMode :: proc() {
    if mode == .FLY {
        // stand where the camera is above, on the ground
        foot = {position.x, groundUnder(position) + 1, position.z}
        walker_yaw, walker_speed_y, grounded = yaw, 0, false
        pitch = clamp(pitch, -1.0, -0.15)
        mode = .WALK
    } else {
        position = eye
        mode = .FLY
    }
    keepOutOfGround()
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// the camera

Basis :: struct {
    forward, right, up: [3]f32,
}

basis :: proc() -> Basis {
    cp: f32 = math.cos(pitch)
    forward: [3]f32 = {cp * math.sin(yaw), math.sin(pitch), cp * math.cos(yaw)}
    right: [3]f32 = {math.cos(yaw), 0, -math.sin(yaw)}
    // up = forward x right
    up: [3]f32 = {forward.y * right.z - forward.z * right.y, forward.z * right.x - forward.x * right.z, forward.x * right.y - forward.y * right.x}
    return {forward, right, up}
}

dot :: proc(a, b: [3]f32) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

focalLength :: proc() -> f32 {
    return SCREEN.y * 0.5 / math.tan(fov * math.PI / 360)
}

// The turning of the view, shared by both modes
readView :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    if !ctx.ui_focus {
        turn: f32 = 1.6 * STEP
        if kit.KeyDown(input, .LEFT) { yaw -= turn }
        if kit.KeyDown(input, .RIGHT) { yaw += turn }
        if kit.KeyDown(input, .UP) { pitch += turn }
        if kit.KeyDown(input, .DOWN) { pitch -= turn }
    }
    if looking && kit.MouseDown(input) {
        yaw += input.mouse_delta.x * 0.004
        pitch -= input.mouse_delta.y * 0.004
    }
    pitch = clamp(pitch, -1.5, 1.5)
}

fly :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    b: Basis = basis()
    move: [3]f32
    if !ctx.ui_focus {
        move += b.forward * kit.AxisKeys(input, .S, .W)
        move += b.right * kit.AxisKeys(input, .A, .D)
        move.y += (1 if kit.KeyDown(input, .SPACE) || kit.KeyDown(input, .E) else 0) - (1 if kit.KeyDown(input, .LEFT_CTRL) || kit.KeyDown(input, .Q) else 0)
    }
    fast: f32 = 3 if kit.ShiftDown(input) else 1
    position, _ = hm.HeightmapSphereSlide(&terrain, position, CAMERA_RADIUS, move * (speed * fast * STEP))
    // the map is a wall at its border and the sky has a ceiling
    position.x, position.z = clamp(position.x, 0, WORLD_SIZE), clamp(position.z, 0, WORLD_SIZE)
    position.y = min(position.y, vscale * 4)
    eye = position
}

// What the ground under a point is, from the heightmap's material ids (they are the biomes), and how fast a walker goes on it
groundBiome :: proc(at: [3]f32) -> Biome {
    id, _ := hm.HeightmapMaterial(&terrain, at.x, at.z)
    return Biome(id)
}

groundSpeed :: proc(at: [3]f32) -> f32 {
    #partial switch groundBiome(at) {
    case .DEEP_OCEAN, .OCEAN: return 0.45      // wading
    case .BEACH, .DESERT: return 0.8
    case .SNOW: return 0.65
    case .TUNDRA, .MOUNTAIN, .RAINFOREST: return 0.85
    }
    return 1
}

walk :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    // the wish: relative to where the view looks
    forward: [3]f32 = {math.sin(yaw), 0, math.cos(yaw)}
    right: [3]f32 = {math.cos(yaw), 0, -math.sin(yaw)}
    wish: [3]f32
    if !ctx.ui_focus {
        wish = forward * kit.AxisKeys(input, .S, .W) + right * kit.AxisKeys(input, .A, .D)
        if l := math.sqrt(dot(wish, wish)); l > 1 { wish /= l }
    }
    keepOutOfGround()
    normal: [3]f32 = hm.HeightmapNormal(&terrain, foot.x, foot.z)
    steep: bool = grounded && normal.y < WALKABLE
    downhill: [3]f32 = {normal.x, 0, normal.z}
    if steep {
        // a slope too steep to stand on: no way up (the part of the wish that climbs is dropped), and a slide down
        if climb := dot(wish, downhill); climb < 0 { wish -= downhill * (climb / max(dot(downhill, downhill), 1e-6)) }
    }
    if dot(wish, wish) > 0.01 { walker_yaw = math.atan2(wish.x, wish.z) }
    pace: f32 = (RUN_SPEED if kit.ShiftDown(input) else WALK_SPEED) * groundSpeed(foot)
    delta: [3]f32 = wish * (pace * STEP)
    if grounded && !steep {
        walker_speed_y = 0
        if !ctx.ui_focus && kit.KeyPressed(input, .SPACE) {
            walker_speed_y, grounded = JUMP_SPEED, false
        }
    }
    before: [3]f32 = foot
    moved: [3]f32
    if grounded && !steep {
        // on the ground: slide the walk, then look down for the ground again without sliding (a slide of the snap would carry it down the slope)
        a, b := walkerEnds(foot)
        slid, _ := hm.HeightmapCapsuleSlide(&terrain, a, b, WALKER_RADIUS, delta)
        moved = foot + slid
        a, b = walkerEnds(moved)
        if hit, ok := hm.HeightmapCapsuleSweep(&terrain, a, b, WALKER_RADIUS, {0, -SNAP, 0}); ok {
            moved.y -= SNAP * hit.t
            grounded = hit.normal == {} || hit.normal.y >= WALKABLE
        } else {
            grounded = false
        }
    } else {
        walker_speed_y -= GRAVITY * STEP
        delta.y = walker_speed_y * STEP
        if steep { delta += downhill / max(math.sqrt(dot(downhill, downhill)), 1e-6) * (5 * STEP) }
        a, b := walkerEnds(foot)
        slid, _ := hm.HeightmapCapsuleSlide(&terrain, a, b, WALKER_RADIUS, delta)
        moved = foot + slid
        // stopped by the ground when it ended higher than the move alone would have taken it
        if moved.y > before.y + delta.y + 1e-4 && delta.y < 0 {
            grounded = hm.HeightmapNormal(&terrain, moved.x, moved.z).y >= WALKABLE
            walker_speed_y = 0
        } else {
            grounded = false
        }
    }
    moved.x, moved.z = clamp(moved.x, 0, WORLD_SIZE), clamp(moved.z, 0, WORLD_SIZE)
    if hut_ok {
        // the walls: slide the move of this step along the hut's triangles; a roof stops a fall like ground
        a, b := walkerEnds(foot)
        step: [3]f32 = moved - foot
        slid, hit := bsp.BspCapsuleSlide(&hut_tree, a, b, WALKER_RADIUS, step)
        if hit {
            if step.y < 0 && slid.y > step.y + 1e-4 { walker_speed_y, grounded = max(walker_speed_y, 0), true }
            moved = foot + slid
        }
    }
    if pushed, landed := pushOutOfProps(moved); pushed != moved {
        moved = pushed
        if landed { walker_speed_y, grounded = max(walker_speed_y, 0), true }
    }
    foot = moved
    keepOutOfGround()
    // the camera: behind the walker, pulled in when the ground is between
    b: Basis = basis()
    target: [3]f32 = foot + {0, EYE_ABOVE_FEET, 0}
    away: [3]f32 = -b.forward * distance
    if hit, ok := hm.HeightmapSphereSweep(&terrain, target, CAMERA_RADIUS * 0.5, away); ok {
        away *= hit.t
    }
    if hut_ok {
        if hit, ok := bsp.BspSphereSweep(&hut_tree, target, CAMERA_RADIUS * 0.5, away); ok { away *= hit.t }
    }
    eye = target + away
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// drawing the ground

mix :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
    return a + (b - a) * t
}

// The cells of an axis of `count` cells from the edges towards the camera's cell `camera`: the far ones come first
order :: proc(a, camera, count: int) -> int {
    if a <= camera { return a }
    return (count - 1) - (a - camera - 1)
}

Level :: struct {
    x0, z0: int,              // first sample
    cells_x, cells_z: int,
}

// The window of samples a level covers around the camera, aligned to the stride of the next level so the levels stack
levelWindow :: proc(level: int) -> Level {
    stride: int = LEVEL_STRIDE[level]
    if LEVEL_REACH[level] == 0 { return {0, 0, (N - 1) / stride, (N - 1) / stride} }
    align: int = LEVEL_STRIDE[min(level + 1, LEVELS - 1)]
    cx, cz: int = int(eye.x / CELL), int(eye.z / CELL)
    reach: int = LEVEL_REACH[level]
    x0: int = max(0, (cx - reach) / align * align)
    z0: int = max(0, (cz - reach) / align * align)
    x1: int = min(N - 1, ((cx + reach) / align + 1) * align)
    z1: int = min(N - 1, ((cz + reach) / align + 1) * align)
    return {x0, z0, min((x1 - x0) / stride, GRID - 2), min((z1 - z0) / stride, GRID - 2)}
}

// Every sample of a level's window into view space, with the fog mixed into its colour
projectLevel :: proc(level: int, window: Level, b: Basis) {
    stride: int = LEVEL_STRIDE[level]
    for gz in 0 ..= window.cells_z {
        for gx in 0 ..= window.cells_x {
            ix, iz: int = window.x0 + gx * stride, window.z0 + gz * stride
            i: int = iz * N + ix
            rel: [3]f32 = {f32(ix) * CELL - eye.x, store[i] - eye.y, f32(iz) * CELL - eye.z}
            far: f32 = math.sqrt(dot(rel, rel))
            fog: f32 = clamp((far - FOG_START) / (FOG_END - FOG_START), 0, 1)
            grids[level][gz * GRID + gx] = {{dot(rel, b.right), dot(rel, b.up), dot(rel, b.forward)}, mix(lit[i], SKY_HORIZON, fog * fog)}
        }
    }
}

flush :: proc(ctx: ^kit.Context) {
    kit.DrawTriangles(ctx, vertices[:vertex_count])
    vertex_count = 0
}

toScreen :: proc(v: View, focal: f32) -> kit.Vertex {
    return {{SCREEN.x * 0.5 + v.p.x / v.p.z * focal, SCREEN.y * 0.5 - v.p.y / v.p.z * focal}, {u8(v.c.r), u8(v.c.g), u8(v.c.b), 255}}
}

// One triangle of the ground, clipped against the near plane (a polygon of up to 4 corners, drawn as a fan) and left out when it is off screen
emitTriangle :: proc(ctx: ^kit.Context, tri: [3]View, focal: f32) {
    corners: [4]View
    n: int
    for i in 0 ..< 3 {
        a, c: View = tri[i], tri[(i + 1) % 3]
        a_in, c_in: bool = a.p.z > NEAR, c.p.z > NEAR
        if a_in { corners[n] = a; n += 1 }
        if a_in != c_in {
            t: f32 = (NEAR - a.p.z) / (c.p.z - a.p.z)
            corners[n] = {mix(a.p, c.p, t), mix(a.c, c.c, t)}
            n += 1
        }
    }
    if n < 3 { return }
    screen: [4]kit.Vertex
    low, high: kit.Vec2 = {1e9, 1e9}, {-1e9, -1e9}
    for i in 0 ..< n {
        screen[i] = toScreen(corners[i], focal)
        low.x, low.y = min(low.x, screen[i].position.x), min(low.y, screen[i].position.y)
        high.x, high.y = max(high.x, screen[i].position.x), max(high.y, screen[i].position.y)
    }
    if high.x < 0 || low.x > SCREEN.x || high.y < 0 || low.y > SCREEN.y { return }
    for i in 1 ..< n - 1 {
        if vertex_count + 3 > CHUNK { flush(ctx) }
        vertices[vertex_count + 0], vertices[vertex_count + 1], vertices[vertex_count + 2] = screen[0], screen[i], screen[i + 1]
        vertex_count += 3
        triangles += 1
    }
}

// The view as a frustum of geometry3d (the same type the octree culls with): the cells of a level outside it are not projected into triangles at all
view_frustum: geo.Frustum
cells_culled: int
cells_kept: int

drawLevel :: proc(ctx: ^kit.Context, level: int, b: Basis, focal: f32) {
    window: Level = levelWindow(level)
    projectLevel(level, window, b)
    stride: int = LEVEL_STRIDE[level]
    camera_x: int = clamp((int(eye.x / CELL) - window.x0) / stride, 0, window.cells_x - 1)
    camera_z: int = clamp((int(eye.z / CELL) - window.z0) / stride, 0, window.cells_z - 1)
    grid: ^[GRID * GRID]View = &grids[level]
    for a in 0 ..< window.cells_z {
        gz: int = order(a, camera_z, window.cells_z)
        for c in 0 ..< window.cells_x {
            gx: int = order(c, camera_x, window.cells_x)
            // the box of the cell as drawn: the four samples of its corners (a coarse level draws the stride's triangles, not the fine surface)
            ix, iz: int = window.x0 + gx * stride, window.z0 + gz * stride
            low: f32 = min(store[iz * N + ix], store[iz * N + ix + stride], store[(iz + stride) * N + ix], store[(iz + stride) * N + ix + stride])
            high: f32 = max(store[iz * N + ix], store[iz * N + ix + stride], store[(iz + stride) * N + ix], store[(iz + stride) * N + ix + stride])
            if !geo.OverlapsFrustumBox(view_frustum, {{f32(ix) * CELL, low, f32(iz) * CELL}, {f32(ix + stride) * CELL, high, f32(iz + stride) * CELL}}) {
                cells_culled += 1
                continue
            }
            cells_kept += 1
            p00: View = grid[gz * GRID + gx]
            p10: View = grid[gz * GRID + gx + 1]
            p01: View = grid[(gz + 1) * GRID + gx]
            p11: View = grid[(gz + 1) * GRID + gx + 1]
            // the diagonal of the heightmap's own triangles, so what is drawn is what is queried
            emitTriangle(ctx, {p00, p01, p11}, focal)
            emitTriangle(ctx, {p00, p11, p10}, focal)
        }
    }
}

drawGround :: proc(ctx: ^kit.Context, b: Basis) {
    focal: f32 = focalLength()
    triangles = 0
    for level := LEVELS - 1; level >= 0; level -= 1 { drawLevel(ctx, level, b, focal) }
    flush(ctx)
}

drawSky :: proc(ctx: ^kit.Context) {
    BANDS :: 24
    for band in 0 ..< BANDS {
        c: [3]f32 = mix(SKY_TOP, SKY_HORIZON, f32(band) / (BANDS - 1))
        kit.DrawRect(ctx, {0, f32(band) * SCREEN.y / BANDS, SCREEN.x, SCREEN.y / BANDS + 1}, {u8(c.r), u8(c.g), u8(c.b), 255})
    }
}

// A world point on the screen, and its distance in front of the camera (0 when it is behind)
project :: proc(b: Basis, point: [3]f32) -> (at: kit.Vec2, depth: f32) {
    rel: [3]f32 = point - eye
    depth = dot(rel, b.forward)
    if depth <= NEAR { return {}, 0 }
    focal: f32 = focalLength()
    return {SCREEN.x * 0.5 + dot(rel, b.right) / depth * focal, SCREEN.y * 0.5 - dot(rel, b.up) / depth * focal}, depth
}

// The walker: two circles and the band between them, with a nose the way it faces. Drawn after the ground, so only when nothing of the ground is between it and the camera.
drawWalker :: proc(ctx: ^kit.Context, b: Basis) {
    low, high := walkerEnds(foot)
    chest: [3]f32 = (low + high) * 0.5
    if !hm.HeightmapLineOfSight(&terrain, eye, chest) { return }
    a, depth_a := project(b, low)
    c, depth_c := project(b, high)
    if depth_a == 0 || depth_c == 0 { return }
    focal: f32 = focalLength()
    ra, rc: f32 = WALKER_RADIUS * focal / depth_a, WALKER_RADIUS * focal / depth_c
    side: kit.Vec2 = {c.y - a.y, a.x - c.x}
    if l := math.sqrt(side.x * side.x + side.y * side.y); l > 1e-3 { side /= l } else { side = {1, 0} }
    body: kit.Color = {225, 95, 45, 255}
    dark: kit.Color = {40, 30, 30, 255}
    kit.DrawCircle(ctx, a, ra + 2, dark)
    kit.DrawCircle(ctx, c, rc + 2, dark)
    outline: [6]kit.Vertex = {
        {a + side * (ra + 2), dark}, {a - side * (ra + 2), dark}, {c + side * (rc + 2), dark},
        {a - side * (ra + 2), dark}, {c - side * (rc + 2), dark}, {c + side * (rc + 2), dark},
    }
    kit.DrawTriangles(ctx, outline[:])
    kit.DrawCircle(ctx, a, ra, body)
    kit.DrawCircle(ctx, c, rc, body)
    fill: [6]kit.Vertex = {
        {a + side * ra, body}, {a - side * ra, body}, {c + side * rc, body},
        {a - side * ra, body}, {c - side * rc, body}, {c + side * rc, body},
    }
    kit.DrawTriangles(ctx, fill[:])
    nose, depth_n := project(b, chest + {math.sin(walker_yaw), 0, math.cos(walker_yaw)} * WALKER_RADIUS * 0.9 + {0, 0.35, 0})
    if depth_n > 0 { kit.DrawCircle(ctx, nose, max(2, WALKER_RADIUS * 0.3 * focal / depth_n), kit.WHITE) }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    in_view: bool = !ctx.ui_hover && mouse.y > 48 && !kit.PointInRect(mouse, MINIMAP)
    if kit.MousePressed(&ctx.input) { looking = in_view }
    if kit.MouseReleased(&ctx.input) { looking = false }
    if !ctx.ui_focus && (kit.KeyPressed(&ctx.input, .C) || kit.KeyPressed(&ctx.input, .TAB)) { toggleMode() }
    readView(ctx)
    if mode == .FLY { fly(ctx) } else { walk(ctx) }
    // what is under the mouse: a ray from the camera through the pixel
    pick_valid = false
    if in_view && !looking {
        b: Basis = basis()
        focal: f32 = focalLength()
        direction: [3]f32 = b.forward + b.right * ((mouse.x - SCREEN.x * 0.5) / focal) + b.up * ((SCREEN.y * 0.5 - mouse.y) / focal)
        direction /= math.sqrt(dot(direction, direction))
        hit, ok := hm.HeightmapRaycast(&terrain, {eye, direction}, 6000)
        if ok {
            pick_valid = true
            pick, pick_distance = hit.point, hit.t
            pick_error = abs(hit.point.y - groundUnder(hit.point))
        }
    }
}

draw :: proc(ctx: ^kit.Context) {
    drawSky(ctx)
    b: Basis = basis()
    view_frustum = geo.FrustumFromCamera(eye, b.forward, b.up, fov * math.PI / 180, SCREEN.x / SCREEN.y, NEAR, 1e6)
    cells_culled, cells_kept = 0, 0
    drawGround(ctx, b)
    drawProps(ctx, b, focalLength())
    if mode == .WALK { drawWalker(ctx, b) }
    if pick_valid { drawPick(ctx, b) }
    drawMinimap(ctx)
    drawControls(ctx)
}

drawPick :: proc(ctx: ^kit.Context, b: Basis) {
    at, depth := project(b, pick)
    if depth == 0 { return }
    kit.DrawCircle(ctx, at, 7, kit.BLACK)
    kit.DrawCircle(ctx, at, 5, kit.ORANGE)
    ix: int = clamp(int(pick.x / CELL + 0.5), 0, N - 1)
    iz: int = clamp(int(pick.z / CELL + 0.5), 0, N - 1)
    text: string = fmt.tprintf("%s, height %.0f m, %.0f m away", BIOME_NAMES[biome[iz * N + ix]], pick.y, pick_distance)
    kit.DrawRect(ctx, {at.x + 12, at.y - 10, f32(len(text)) * 8.6 + 12, 22}, {255, 255, 255, 210})
    kit.DrawText(ctx, text, {at.x + 18, at.y - 7}, 15, kit.BLACK)
}

// The map from above with the camera (or the walker) and the way it looks
drawMinimap :: proc(ctx: ^kit.Context) {
    if map_version != world_version {
        if map_texture != {} { kit.TextureUnload(ctx, map_texture) }
        map_texture = kit.TextureFromPixels(ctx, N, N, pixels[:])
        map_version = world_version
    }
    kit.DrawRect(ctx, {MINIMAP.x - 3, MINIMAP.y - 3, MINIMAP.z + 6, MINIMAP.w + 6}, {255, 255, 255, 220})
    if map_texture != {} { kit.DrawTexture(ctx, map_texture, MINIMAP) }
    scale: f32 = MINIMAP.z / WORLD_SIZE
    focus: [3]f32 = position if mode == .FLY else foot
    at: kit.Vec2 = {MINIMAP.x + focus.x * scale, MINIMAP.y + focus.z * scale}
    left: [2]f32 = {math.sin(yaw - 0.5), math.cos(yaw - 0.5)}
    right: [2]f32 = {math.sin(yaw + 0.5), math.cos(yaw + 0.5)}
    kit.DrawLine(ctx, at, at + kit.Vec2{left.x, left.y} * 26, 2, kit.WHITE)
    kit.DrawLine(ctx, at, at + kit.Vec2{right.x, right.y} * 26, 2, kit.WHITE)
    kit.DrawCircle(ctx, at, 4, kit.ORANGE)
    kit.DrawRectOutline(ctx, MINIMAP, 1, kit.DARK_GRAY)
}

drawControls :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, SCREEN.x, 40}, {255, 255, 255, 215})
    kit.Slider(ctx, {10, 9, 190, 22}, "view", &fov, 40, 100)
    if mode == .FLY {
        kit.Slider(ctx, {215, 9, 190, 22}, "speed", &speed, 20, 1500)
    } else {
        kit.Slider(ctx, {215, 9, 190, 22}, "camera", &distance, 3, 40)
    }
    if kit.Button(ctx, {420, 6, 130, 28}, "Mode: fly" if mode == .FLY else "Mode: walk") { toggleMode() }
    if kit.Button(ctx, {560, 6, 110, 28}, "New world") {
        seed = math.mod(seed + 1, 41)
        regenerate = true
        WorldRefresh()
        keepOutOfGround()
    }
    if kit.Button(ctx, {680, 6, 110, 28}, "Reset view") { resetCamera() }
    help: string = "WASD fly   Space/E up   Ctrl/Q down   Shift fast   C mode" if mode == .FLY else "WASD walk   Space jump   Shift run   C mode"
    kit.DrawText(ctx, help, {810, 6}, 14, kit.DARK_GRAY)
    height_above: f32 = (position.y - groundUnder(position) - CAMERA_RADIUS) if mode == .FLY else (foot.y - groundUnder(foot))
    standing: string = fmt.tprintf("   on %s (x%.2f)", BIOME_NAMES[groundBiome(foot)], groundSpeed(foot)) if mode == .WALK else ""
    kit.DrawText(ctx, fmt.tprintf("seed %d    %.0f m above the ground%s", int(seed), height_above, standing), {810, 22}, 14, kit.DARK_GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    // the camera is a sphere in the open: its centre is above the surface under it
    kit.Always(proc(ctx: ^kit.Context) -> bool { return position.y >= groundUnder(position) - 0.02 }, "the fly camera is above the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return mode != .WALK || (foot.y >= groundUnder(foot) - 0.02 && eye.y >= groundUnder(eye) - 0.02) }, "the walker and the third person camera are above the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !pick_valid || pick_error < 0.05 }, "the point under the mouse is on the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        return position.x >= 0 && position.x <= WORLD_SIZE && position.z >= 0 && position.z <= WORLD_SIZE && foot.x >= 0 && foot.x <= WORLD_SIZE && foot.z >= 0 && foot.z <= WORLD_SIZE
    }, "the camera and the walker are over the map"),
}

start_z, start_yaw: f32
start_foot: [3]f32

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return triangles > 5000 }, "the ground is drawn"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return prop_count > 400 && props_in_view < prop_count && props_drawn <= props_in_view }, "the octree culls the props with the frustum"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a walker in the middle of a prop is pushed out of it, one beside it is left alone
        box: geo.Box = props[0]
        inside: [3]f32 = {(box.min.x + box.max.x) * 0.5, box.min.y + 1, (box.min.z + box.max.z) * 0.5}
        pushed, _ := pushOutOfProps(inside)
        free, _ := pushOutOfProps({box.max.x + 3, box.max.y + 20, box.max.z + 3})
        return pushed != inside && free == {box.max.x + 3, box.max.y + 20, box.max.z + 3}
    }, "a prop pushes the walker out"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the hut: a wall is solid, the doorway and the inside are not, a capsule goes through the door and not through the wall
        if !hut_ok { return false }
        mid: [3]f32 = (hut_box.min + hut_box.max) * 0.5
        wall: [3]f32 = {mid.x - 5, hut_door.y + 2, hut_box.min.z + 1.5}
        inside: [3]f32 = {mid.x, hut_door.y + 2, mid.z}
        door: [3]f32 = {hut_door.x, hut_door.y + 2, hut_door.z + 0.5}
        a, b := walkerEnds({hut_door.x, hut_door.y, hut_door.z - 3})
        _, through := bsp.BspCapsuleSweep(&hut_tree, a, b, WALKER_RADIUS, {0, 0, 6})
        a, b = walkerEnds({hut_door.x - 5, hut_door.y, hut_door.z - 3})
        _, stopped := bsp.BspCapsuleSweep(&hut_tree, a, b, WALKER_RADIUS, {0, 0, 6})
        return bsp.BspPointSolid(&hut_tree, wall) && !bsp.BspPointSolid(&hut_tree, inside) && !bsp.BspPointSolid(&hut_tree, door) && !through && stopped
    }, "the hut has walls and a door"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return cells_culled > cells_kept / 4 && cells_kept > 1000 }, "cells outside the view are culled with the frustum"),
    // flying forward
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_z = position.z; return true }, "z before"),
    kit.Hold(.W, 50),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.z > start_z + 20 }, "W flies forward"),
    // turning with a drag of the left mouse button
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_yaw = yaw; return true }, "yaw before"),
    kit.Drag({640, 400}, {720, 380}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return yaw > start_yaw + 0.1 }, "dragging to the right turns right"),
    kit.MoveTo({900, 450}),
    kit.Wait(2),
    kit.Capture("fly"),
    // down into the ground: the camera slides along it, it does not enter
    kit.Hold(.LEFT_CTRL, 200),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.y >= groundUnder(position) - 0.02 }, "the ground stops the camera"),
    // the walker: stands on the ground, walks, jumps
    kit.Tap(.C),
    kit.Wait(90),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mode == .WALK && grounded && foot.y - groundUnder(foot) < 0.3 }, "C puts a walker on the ground"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_foot = foot; return true }, "the walker before"),
    kit.Hold(.W, 90),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        d: [3]f32 = foot - start_foot
        return d.x * d.x + d.z * d.z > 4 * 4
    }, "W walks"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the ground under the feet is the biome of the cell the map says it is (the material ids ARE the biomes)
        ix, iz: int = clamp(int(foot.x / CELL), 0, N - 2), clamp(int(foot.z / CELL), 0, N - 2)
        return groundBiome(foot) == Biome(cell_biome[iz * (N - 1) + ix]) && groundSpeed(foot) > 0
    }, "the walker knows what it stands on"),
    kit.Tap(.SPACE),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !grounded && foot.y > groundUnder(foot) + 0.3 }, "Space jumps"),
    kit.Wait(90),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return grounded }, "and lands"),
    // look up a little, then turn to see more than the ground under the feet
    kit.Drag({640, 520}, {700, 330}, 8),
    kit.MoveTo({900, 450}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return pick_valid }, "the mouse points at the ground"),
    kit.Capture("walk"),
    // to the hut: stand 6 m south of the door looking north, walk in through it, a wall beside the door stops the walk
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        foot = {hut_door.x, hut_door.y + 0.5, hut_door.z - 6}
        yaw, pitch, walker_yaw, walker_speed_y, grounded, distance = 0, -0.2, 0, 0, false, 6
        return hut_ok
    }, "the walker is put before the door"),
    kit.Wait(30),
    kit.Hold(.W, 100),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return foot.z > hut_door.z + 0.8 && abs(foot.x - hut_door.x) < 2 && eye.z < foot.z
    }, "the walker went through the door"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the walls hold: from beside the door the same walk stops outside
        foot = {hut_door.x - 5, hut_door.y + 0.5, hut_door.z - 4}
        walker_speed_y, grounded = 0, false
        return true
    }, "the walker is put beside the door"),
    kit.Wait(30),
    kit.Hold(.W, 100),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return foot.z < hut_door.z + 0.01 }, "a wall stops the walker"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        foot = {hut_door.x, hut_door.y + 0.5, hut_door.z - 6}
        walker_speed_y, grounded = 0, false
        return true
    }, "the walker is put before the door again"),
    kit.Wait(30),
    kit.Hold(.W, 70),
    kit.MoveTo({900, 450}),
    kit.Wait(2),
    kit.Capture("hut"),
}
