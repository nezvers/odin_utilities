#+private file
package demo_common

// Editable 3D terrain: a field of 33 x 25 x 33 samples (ground with a cave and a floating island), meshed in chunks of 8 cells, a ball shaped brush that digs and builds,
// and only the chunks the brush touched are meshed again (tinted for a moment). The kit has no 3D backend, so the points are projected here and the triangles are drawn far
// to near with flat shading; back faces are left out.
//
// Tools (keys 1 to 4): brush, level (to the height where the stroke began), smooth, box; M changes the material that building lays (rock, sand), ground is the
// material of the top. Page up / down and home / end move the window over the endless world by a chunk (the world is a chunk store, edited chunks go to a map when evicted and come back; the ball and the
// character stay where they stand in the world). T switches between the two meshers (surface nets, marching tetrahedra). Keys: arrows turn the view, W / S move in and out. Left button digs, right button builds, under the mouse. B drops a ball over the spot under the mouse: it falls and
// slides on the ground with IsoSurfaceSphereSlide (swept against the triangles around its path, so it also follows every dig and build). C puts a walking capsule
// character on the spot (I J K L walk relative to the view, SPACE jumps): IsoSurfaceCapsuleWalk climbs small ledges and follows the slope down, gravity is the demo's.

import "core:fmt"
import "core:math"
import "core:slice"
import kit "../../../demo_kit"
import iso ".."
import cs "../../chunk_store"

@(private = "package")
demo_terrain: kit.Demo = {
    name = "terrain 3d",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script, rules = rules,
}

SIZE :: iso.Vec3i{33, 25, 33}
LEVEL :: f32(0.5)
CHUNK :: 8
CHUNKS :: iso.Vec3i{(SIZE.x - 1 + CHUNK - 1) / CHUNK, (SIZE.y - 1 + CHUNK - 1) / CHUNK, (SIZE.z - 1 + CHUNK - 1) / CHUNK}
CHUNK_COUNT :: CHUNKS.x * CHUNKS.y * CHUNKS.z
CHUNK_VERTICES :: 2000                                  // room for the tetrahedra mesher too (about three times the triangles of surface nets)
CHUNK_TRIANGLES :: 4500                                  // what a chunk keeps (a chunk that needs more is cut: the count says so)
SCREEN :: kit.Vec2{1280, 720}
FOCAL :: f32(900)
BRUSH_RADIUS :: f32(3.5)
BALL_RADIUS :: f32(1.2)
GRAVITY :: f32(0.025)
CHAR_RADIUS :: f32(0.9)
CHAR_HEIGHT :: f32(2.2)                    // from the lower sphere centre to the upper one
WALK :: iso.Walk{up = {0, 1, 0}, step_height = 1.0, snap = 0.6, min_ground = 0.6}

field: [SIZE.x * SIZE.y * SIZE.z]f32
chunk_vertices: [CHUNK_COUNT][CHUNK_VERTICES]iso.Vertex            // the indexed mesh of a chunk, with smooth normals
chunk_indices: [CHUNK_COUNT][CHUNK_TRIANGLES * 3]u32
mesh_table: [7 * (CHUNK + 3) * (CHUNK + 3) * (CHUNK + 3)]i32        // the last chunk of an axis has one more edge; the tetrahedra mesher keeps seven entries a sample
Mesher :: enum {
    NETS,           // surface nets
    TETRAHEDRA,     // marching tetrahedra, vertices on the grid edges
    CUBES,          // marching cubes with the built table, a third of the triangles
}
mesher: Mesher                          // T cycles through them
lod: bool                               // G: far chunks are meshed from every second or fourth sample (exact seams for tetrahedra and cubes, a skirt for nets)
LOD_NEAR :: 9.0                         // cells from the middle of the field where stride 2 starts
LOD_FAR :: 14.0                         // and stride 4
chunk_strides: [CHUNK_COUNT]int
lod_map: iso.Lod
skirt_scratch: [3 * 32768]i32           // IsoSurfaceSkirtScratch(CHUNK_TRIANGLES * 3)
chunk_count: [CHUNK_COUNT]int
chunk_needed: [CHUNK_COUNT]int
chunk_dirty: [CHUNK_COUNT]bool
chunk_rebuilt_at: [CHUNK_COUNT]int
rebuilt_now: int
rebuilt_total: int
rebuilt_peak: int

Item :: struct {
    depth: f32,
    chunk: i32,
    triangle: i32,
}
items: [CHUNK_COUNT * CHUNK_TRIANGLES]Item
item_count: int

yaw: f32
pitch: f32
distance: f32
brush_hit: iso.Hit
last_hit: iso.Vec3
stroking: bool
Tool :: enum { BRUSH, LEVEL, SMOOTH, BOX }
tool: Tool
layer: u8                               // the material that building lays: 1 rock, 2 sand
level_height: f32
materials: [SIZE.x * SIZE.y * SIZE.z]u8
smooth_scratch: [2197]f32               // IsoSurfaceSmoothScratch(BRUSH_RADIUS): 13 ^ 3
ball_on: bool
ball: iso.Vec3
ball_velocity: iso.Vec3
ball_touched: bool                      // it has met the ground since it was dropped
ball_scratch: [4000]iso.Triangle
char_on: bool
char: iso.Vec3                          // the lower sphere centre
char_vy: f32
char_grounded: bool
char_walked: f32                        // how far it has walked, for the script

Basis :: struct {
    eye: iso.Vec3,
    forward: iso.Vec3,
    right: iso.Vec3,
    up: iso.Vec3,
}

center :: proc() -> iso.Vec3 {
    return {f32(SIZE.x - 1) * 0.5, f32(SIZE.y - 1) * 0.35, f32(SIZE.z - 1) * 0.5}
}

normalize :: proc(v: iso.Vec3) -> iso.Vec3 {
    return v / max(math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z), 1e-9)
}

cross :: proc(a, b: iso.Vec3) -> iso.Vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

dot :: proc(a, b: iso.Vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

camera :: proc() -> Basis {
    target: iso.Vec3 = center()
    eye: iso.Vec3 = target + {math.cos(pitch) * math.sin(yaw), math.sin(pitch), math.cos(pitch) * math.cos(yaw)} * distance
    forward: iso.Vec3 = normalize(target - eye)
    right: iso.Vec3 = normalize(cross(forward, {0, 1, 0}))
    return {eye = eye, forward = forward, right = right, up = cross(right, forward)}
}

project :: proc(view: Basis, p: iso.Vec3) -> (screen: kit.Vec2, depth: f32, ok: bool) {
    d: iso.Vec3 = p - view.eye
    depth = dot(d, view.forward)
    if depth < 0.3 { return }
    return {SCREEN.x * 0.5 + dot(d, view.right) / depth * FOCAL, SCREEN.y * 0.5 - dot(d, view.up) / depth * FOCAL}, depth, true
}

// The ray through a pixel.
pixel_ray :: proc(view: Basis, pixel: kit.Vec2) -> iso.Vec3 {
    return view.forward + view.right * ((pixel.x - SCREEN.x * 0.5) / FOCAL) - view.up * ((pixel.y - SCREEN.y * 0.5) / FOCAL)
}

// The endless world: a sample at a world position (the window shows SIZE of it from `origin`)
world_sample :: proc(wx, y, wz: int) -> (value: f32, material: u8) {
    x: f32 = f32(wx)
    z: f32 = f32(wz)
    surface: f32 = 9 + 3 * math.sin(x * 0.3) + 2 * math.cos(z * 0.25)
    value = clamp(surface - f32(y) + 0.5, 0, 1)
    // caves and floating islands repeat every 48 samples
    cx: f32 = x - 48 * math.floor(x / 48)
    cz: f32 = z - 48 * math.floor(z / 48)
    cave: f32 = math.sqrt(math.pow(cx - 16, 2) + math.pow(f32(y) - 8, 2) + math.pow(cz - 16, 2))
    value = min(value, clamp(cave - 5 + 0.5, 0, 1))
    island: f32 = math.sqrt(math.pow(cx - 7, 2) + math.pow(f32(y) - 17, 2) + math.pow(cz - 24, 2))
    value = max(value, clamp(3.2 - island + 0.5, 0, 1))
    if y == 0 || y == SIZE.y - 1 { value = 0 }                         // closed below and above, open at the sides
    return value, 1 if f32(y) < surface - 3 else 0                      // rock deep down, ground on top
}

// The world in chunks of 8 samples: the store makes a chunk from `world_sample` and, when it has to give a slot up, hands an edited chunk to the "disk" (a map here)
WORLD_CHUNK :: 8
WORLD_SLOTS :: 120                       // enough for every chunk the window overlaps (5 x 4 x 5 = 100)
world_slots: [WORLD_SLOTS]cs.Slot
world_values: [WORLD_SLOTS * WORLD_CHUNK * WORLD_CHUNK * WORLD_CHUNK]f32
world_layers: [WORLD_SLOTS * WORLD_CHUNK * WORLD_CHUNK * WORLD_CHUNK]u8
world_store: cs.Store
window: iso.World
disk: map[cs.Key][]f32
disk_layers: map[cs.Key][]u8

generate_chunk :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    if kept, found := disk[key]; found {
        copy(values, kept)
        copy(materials, disk_layers[key])
        return
    }
    for i in 0 ..< len(values) {
        x, y, z := key.x * WORLD_CHUNK + i % WORLD_CHUNK, key.y * WORLD_CHUNK + (i / WORLD_CHUNK) % WORLD_CHUNK, key.z * WORLD_CHUNK + i / (WORLD_CHUNK * WORLD_CHUNK)
        values[i], materials[i] = world_sample(x, y, z)
    }
}

evict_chunk :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8, edited: bool) {
    if !edited { return }
    if key not_in disk {
        disk[key] = make([]f32, len(values))
        disk_layers[key] = make([]u8, len(values))
    }
    copy(disk[key], values)
    copy(disk_layers[key], materials)
}

scroll_window :: proc(shift: iso.Vec3i) {
    iso.IsoSurfaceWorldScroll(field[:], SIZE, shift, &window, materials[:])
    for i in 0 ..< CHUNK_COUNT { chunk_dirty[i] = true }
    // what stands in the window moves with it
    ball -= {f32(shift.x), 0, f32(shift.z)}
    char -= {f32(shift.x), 0, f32(shift.z)}
    last_hit -= {f32(shift.x), 0, f32(shift.z)}
    stroking = false
}

init :: proc(ctx: ^kit.Context) {
    if disk == nil { disk = make(map[cs.Key][]f32) }
    if disk_layers == nil { disk_layers = make(map[cs.Key][]u8) }
    for _, v in disk { delete(v) }
    for _, v in disk_layers { delete(v) }
    clear(&disk)
    clear(&disk_layers)
    cs.ChunkStoreInit(&world_store, WORLD_CHUNK * WORLD_CHUNK * WORLD_CHUNK, world_slots[:], world_values[:], world_layers[:], nil, generate_chunk, evict_chunk)
    window = {store = &world_store, chunk = {WORLD_CHUNK, WORLD_CHUNK, WORLD_CHUNK}}
    iso.IsoSurfaceWorldFill(field[:], SIZE, &window, materials[:])
    for i in 0 ..< CHUNK_COUNT {
        chunk_dirty[i] = true
        chunk_rebuilt_at[i] = 0
    }
    yaw = 0.7
    pitch = 0.65
    distance = 48
    stroking = false
    tool = .BRUSH
    mesher = .NETS
    lod = false
    for &stride in chunk_strides { stride = 1 }
    lod_map = {strides = chunk_strides[:], chunks = CHUNKS, chunk_cells = CHUNK}
    layer = 1
    ball_on = false
    ball_touched = false
    char_on = false
    rebuilt_total = 0
    rebuild(ctx)
    rebuilt_peak = 0
}

finit :: proc(ctx: ^kit.Context) {
    for _, v in disk { delete(v) }
    for _, v in disk_layers { delete(v) }
    delete(disk)
    delete(disk_layers)
    disk = nil
    disk_layers = nil
}

// The stride of every chunk by its distance from the middle of the field (all 1 with the level of detail off), then made valid: neighbours at most one level apart.
update_lod :: proc() {
    for cz in 0 ..< CHUNKS.z {
        for cy in 0 ..< CHUNKS.y {
            for cx in 0 ..< CHUNKS.x {
                dx: f32 = (f32(cx) + 0.5) * f32(CHUNK) - f32(SIZE.x) * 0.5
                dz: f32 = (f32(cz) + 0.5) * f32(CHUNK) - f32(SIZE.z) * 0.5
                away: f32 = math.sqrt(dx * dx + dz * dz)
                stride: int = 1
                if lod && away > LOD_FAR { stride = 4 } else if lod && away > LOD_NEAR { stride = 2 }
                chunk_strides[cx + cy * CHUNKS.x + cz * CHUNKS.x * CHUNKS.y] = stride
            }
        }
    }
    iso.IsoSurfaceLodSmooth(lod_map)
}

rebuild :: proc(ctx: ^kit.Context) {
    rebuilt_now = 0
    for cz in 0 ..< CHUNKS.z {
        for cy in 0 ..< CHUNKS.y {
            for cx in 0 ..< CHUNKS.x {
                index: int = cx + cy * CHUNKS.x + cz * CHUNKS.x * CHUNKS.y
                if !chunk_dirty[index] { continue }
                chunk_dirty[index] = false
                edges: iso.Edges = iso.IsoSurfaceChunkEdges(SIZE, CHUNK, {cx, cy, cz})
                n: int
                index_count: int
                if lod {
                    fits: bool
                    chunk: iso.Vec3i = {cx, cy, cz}
                    verts: []iso.Vertex = chunk_vertices[index][:]
                    inds: []u32 = chunk_indices[index][:]
                    switch mesher {
                    case .TETRAHEDRA: _, index_count, fits = iso.IsoSurfaceTetraLodMesh(field[:], SIZE, LEVEL, chunk, lod_map, verts, inds, mesh_table[:], materials[:])
                    case .CUBES: _, index_count, fits = iso.IsoSurfaceCubesLodMesh(field[:], SIZE, LEVEL, chunk, lod_map, verts, inds, mesh_table[:], materials[:])
                    case .NETS: _, index_count, fits = iso.IsoSurfaceMeshLod(field[:], SIZE, LEVEL, chunk, lod_map, {0, -f32(chunk_strides[index]), 0}, verts, inds, mesh_table[:], skirt_scratch[:], materials[:])
                    }
                    n = index_count / 3 if fits else CHUNK_TRIANGLES + 1
                } else {
                switch mesher {
                case .TETRAHEDRA:
                    n, _ = iso.IsoSurfaceTetra(field[:], SIZE, LEVEL, edges, nil)
                    _, index_count, _ = iso.IsoSurfaceTetraMesh(field[:], SIZE, LEVEL, edges, chunk_vertices[index][:], chunk_indices[index][:], mesh_table[:], materials[:])
                case .CUBES:
                    n, _ = iso.IsoSurfaceCubes(field[:], SIZE, LEVEL, edges, nil)
                    _, index_count, _ = iso.IsoSurfaceCubesMesh(field[:], SIZE, LEVEL, edges, chunk_vertices[index][:], chunk_indices[index][:], mesh_table[:], materials[:])
                case .NETS:
                    n, _ = iso.IsoSurfaceIn(field[:], SIZE, LEVEL, edges, nil)
                    _, index_count, _ = iso.IsoSurfaceMesh(field[:], SIZE, LEVEL, edges, chunk_vertices[index][:], chunk_indices[index][:], mesh_table[:], materials[:])
                }
                }
                chunk_needed[index] = n
                chunk_count[index] = index_count / 3
                chunk_rebuilt_at[index] = ctx.frame
                rebuilt_now += 1
            }
        }
    }
    rebuilt_total += rebuilt_now
}

linalg_length :: proc(v: iso.Vec3) -> f32 {
    return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
}

vertex_of :: proc(chunk, triangle, corner: int) -> iso.Vertex {
    return chunk_vertices[chunk][chunk_indices[chunk][triangle * 3 + corner]]
}

triangle_of :: proc(chunk, triangle: int) -> iso.Triangle {
    return {vertex_of(chunk, triangle, 0).position, vertex_of(chunk, triangle, 1).position, vertex_of(chunk, triangle, 2).position}
}

// Vertices of the chunk meshes that carry a material
count_material :: proc(material: u8) -> int {
    total: int
    for chunk in 0 ..< CHUNK_COUNT {
        for i in 0 ..< chunk_count[chunk] * 3 {
            if chunk_vertices[chunk][chunk_indices[chunk][i]].material == material { total += 1 }
        }
    }
    return total
}

snapshot: f32

field_sum :: proc() -> f32 {
    total: f32
    for v in field { total += v }
    return total
}

total_triangles :: proc() -> int {
    total: int
    for n in chunk_count { total += n }
    return total
}

update :: proc(ctx: ^kit.Context) {
    if kit.KeyDown(&ctx.input, .LEFT) { yaw -= 0.02 }
    if kit.KeyDown(&ctx.input, .RIGHT) { yaw += 0.02 }
    if kit.KeyDown(&ctx.input, .UP) { pitch = min(pitch + 0.02, 1.5) }
    if kit.KeyDown(&ctx.input, .DOWN) { pitch = max(pitch - 0.02, 0.1) }
    if kit.KeyDown(&ctx.input, .W) { distance = max(distance - 0.5, 15) }
    if kit.KeyDown(&ctx.input, .S) { distance = min(distance + 0.5, 90) }
    view: Basis = camera()
    brush_hit = {}
    if !ctx.ui_hover {
        brush_hit = iso.IsoSurfaceRay(field[:], SIZE, LEVEL, view.eye, pixel_ray(view, ctx.input.mouse_position), 200)
        digging: bool = kit.MouseDown(&ctx.input, .LEFT)
        building: bool = kit.MouseDown(&ctx.input, .RIGHT)
        if kit.KeyPressed(&ctx.input, .N1) { tool = .BRUSH }
        if kit.KeyPressed(&ctx.input, .N2) { tool = .LEVEL }
        if kit.KeyPressed(&ctx.input, .N3) { tool = .SMOOTH }
        if kit.KeyPressed(&ctx.input, .N4) { tool = .BOX }
        if kit.KeyPressed(&ctx.input, .M) { layer = layer % 2 + 1 }
        if (digging || building) && brush_hit.hit && tool != .BRUSH {
            at: iso.Vec3 = brush_hit.point
            region: iso.Region
            switch tool {
            case .BRUSH:
            case .LEVEL:
                // the first press fixes the height, the stroke keeps it
                if !stroking { level_height = at.y }
                region = iso.IsoSurfaceLevel(field[:], SIZE, at, BRUSH_RADIUS + 1, level_height, 0.4, 0, 1, materials[:], layer)
            case .SMOOTH:
                region = iso.IsoSurfaceSmooth(field[:], SIZE, at, BRUSH_RADIUS, 0.6, smooth_scratch[:])
            case .BOX:
                centre: iso.Vec3 = at + brush_hit.normal * (2 if building else -1)
                region = iso.IsoSurfaceSetBox(field[:], SIZE, centre - 2, centre + 2, 1 if building else 0, 1, materials[:], layer)
            }
            _ = iso.IsoSurfaceMarkDirty(chunk_dirty[:], SIZE, CHUNK, region)
            stroking = true
        } else if (digging || building) && brush_hit.hit {
            from: iso.Vec3 = last_hit if stroking else brush_hit.point
            // a build lays its ball just outside of the surface, a dig reaches into it
            target: iso.Vec3 = brush_hit.point + brush_hit.normal * (2 if building else -1)
            region: iso.Region = iso.IsoSurfaceBrush(field[:], SIZE, {
                from = from, to = target, radius = BRUSH_RADIUS, strength = 0.5 if building else -0.5, hardness = 0.3, low = 0, high = 1,
            }, materials[:], layer)
            _ = iso.IsoSurfaceMarkDirty(chunk_dirty[:], SIZE, CHUNK, region)
            last_hit = target
            stroking = true
        } else {
            stroking = false
        }
    }
    if kit.KeyPressed(&ctx.input, .B) && brush_hit.hit {
        ball = brush_hit.point + {0, 6, 0}
        ball_velocity = {}
        ball_on = true
        ball_touched = false
    }
    if kit.KeyPressed(&ctx.input, .T) {
        mesher = Mesher((int(mesher) + 1) % len(Mesher))
        for i in 0 ..< CHUNK_COUNT { chunk_dirty[i] = true }
    }
    if kit.KeyPressed(&ctx.input, .G) {
        lod = !lod
        update_lod()
        for i in 0 ..< CHUNK_COUNT { chunk_dirty[i] = true }
    }
    if kit.KeyPressed(&ctx.input, .PAGE_UP) { scroll_window({CHUNK, 0, 0}) }
    if kit.KeyPressed(&ctx.input, .PAGE_DOWN) { scroll_window({-CHUNK, 0, 0}) }
    if kit.KeyPressed(&ctx.input, .HOME) { scroll_window({0, 0, CHUNK}) }
    if kit.KeyPressed(&ctx.input, .END) { scroll_window({0, 0, -CHUNK}) }
    if kit.KeyPressed(&ctx.input, .C) && brush_hit.hit {
        char = brush_hit.point + {0, 1.5, 0}
        char_vy = 0
        char_on = true
        char_walked = 0
    }
    if ball_on { move_ball() }
    if char_on { move_char(ctx) }
    rebuild(ctx)
    rebuilt_peak = max(rebuilt_peak, rebuilt_now)
}

move_char :: proc(ctx: ^kit.Context) {
    forward: iso.Vec3 = {-math.sin(yaw), 0, -math.cos(yaw)}
    right: iso.Vec3 = {-forward.z, 0, forward.x}
    wish: iso.Vec3
    if kit.KeyDown(&ctx.input, .I) { wish += forward }
    if kit.KeyDown(&ctx.input, .K) { wish -= forward }
    if kit.KeyDown(&ctx.input, .L) { wish += right }
    if kit.KeyDown(&ctx.input, .J) { wish -= right }
    if wish != {} { wish = normalize(wish) * 0.18 }
    top: iso.Vec3 = {0, CHAR_HEIGHT, 0}
    moved: iso.Vec3
    grounded: bool
    fit: bool
    if char_vy > 0 {
        // rising: the walk would snap it back to the ground
        moved, _, fit = iso.IsoSurfaceCapsuleSlide(field[:], SIZE, LEVEL, char, char + top, CHAR_RADIUS, wish, ball_scratch[:])
    } else {
        moved, grounded, fit = iso.IsoSurfaceCapsuleWalk(field[:], SIZE, LEVEL, char, char + top, CHAR_RADIUS, wish, WALK, ball_scratch[:])
    }
    if !fit { return }
    char += moved
    char_walked += math.sqrt(moved.x * moved.x + moved.z * moved.z)
    char_grounded = grounded
    if grounded && char_vy <= 0 {
        char_vy = 0
        if kit.KeyPressed(&ctx.input, .SPACE) { char_vy = 0.33 }
    } else {
        char_vy = max(char_vy - GRAVITY, -0.8)
    }
    if char_vy != 0 {
        lift, hit, fit_lift := iso.IsoSurfaceCapsuleSlide(field[:], SIZE, LEVEL, char, char + top, CHAR_RADIUS, {0, char_vy, 0}, ball_scratch[:])
        if fit_lift {
            char += lift
            if hit { char_vy = 0 }
        }
    }
    if char.y < -10 { char_on = false }
}

move_ball :: proc() {
    ball_velocity.y = max(ball_velocity.y - GRAVITY, -0.8)
    wanted: iso.Vec3 = ball + ball_velocity
    position, hit, fit := iso.IsoSurfaceSphereSlide(field[:], SIZE, LEVEL, ball, BALL_RADIUS, ball_velocity, ball_scratch[:])
    if !fit { return }
    if hit {
        ball_touched = true
        moved: iso.Vec3 = position - ball
        // what the slide took off the move is the speed lost against the surface, the rest stays; the ground also rubs a little
        ball_velocity = moved * 0.97
        if wanted.y < position.y - 0.0001 { ball_velocity.y = 0 }
    }
    ball = position
    if ball.y < -10 { ball_on = false }                 // fell out of the world (through the open border)
}

draw :: proc(ctx: ^kit.Context) {
    view: Basis = camera()
    light: iso.Vec3 = normalize({0.4, 0.8, 0.3})
    item_count = 0
    for chunk in 0 ..< CHUNK_COUNT {
        for i in 0 ..< chunk_count[chunk] {
            tri: iso.Triangle = triangle_of(chunk, i)
            centroid: iso.Vec3 = (tri.a + tri.b + tri.c) / 3
            normal: iso.Vec3 = cross(tri.b - tri.a, tri.c - tri.a)
            if dot(normal, view.eye - centroid) <= 0 { continue }                      // facing away
            depth: f32 = dot(centroid - view.eye, view.forward)
            if depth < 0.3 { continue }
            items[item_count] = {depth = depth, chunk = i32(chunk), triangle = i32(i)}
            item_count += 1
        }
    }
    slice.sort_by(items[:item_count], proc(a, b: Item) -> bool { return a.depth > b.depth })          // far to near
    for item in items[:item_count] {
        tri: iso.Triangle = triangle_of(int(item.chunk), int(item.triangle))
        // the smooth normals of the three vertices, averaged (the kit draws flat colored triangles)
        normal: iso.Vec3 = normalize(vertex_of(int(item.chunk), int(item.triangle), 0).normal + vertex_of(int(item.chunk), int(item.triangle), 1).normal + vertex_of(int(item.chunk), int(item.triangle), 2).normal)
        a, depth_a, ok_a := project(view, tri.a)
        b, _, ok_b := project(view, tri.b)
        c, _, ok_c := project(view, tri.c)
        if !(ok_a && ok_b && ok_c) { continue }
        _ = depth_a
        grass: f32 = clamp((normal.y - 0.45) * 4, 0, 1)
        shade: f32 = 0.35 + 0.65 * max(dot(normal, light), 0)
        fresh: bool = ctx.frame - chunk_rebuilt_at[item.chunk] < 20 && chunk_rebuilt_at[item.chunk] > 0
        material: u8 = vertex_of(int(item.chunk), int(item.triangle), 0).material
        base: [3]f32 = {140, 125, 110} * (1 - grass) + {85, 165, 80} * grass
        if material == 1 { base = {120, 122, 128} } else if material == 2 { base = {214, 190, 120} }
        if fresh { base = base * 0.7 + {255, 220, 120} * 0.3 }
        color: kit.Color = {u8(clamp(base.x * shade, 0, 255)), u8(clamp(base.y * shade, 0, 255)), u8(clamp(base.z * shade, 0, 255)), 255}
        kit.DrawTriangle(ctx, a, b, c, color)
    }
    if brush_hit.hit {
        marker, _, ok := project(view, brush_hit.point)
        if ok { kit.DrawCircleOutline(ctx, marker, 14, 2, kit.RED) }
    }
    if ball_on {
        centre, depth, ok := project(view, ball)
        if ok { kit.DrawCircle(ctx, centre, BALL_RADIUS / depth * FOCAL, kit.RED) }
    }
    if char_on {
        foot, depth, ok := project(view, char)
        head, _, ok_head := project(view, char + {0, CHAR_HEIGHT, 0})
        if ok && ok_head {
            pixels: f32 = CHAR_RADIUS / depth * FOCAL
            kit.DrawLine(ctx, foot, head, pixels * 2, kit.BLUE)
            kit.DrawCircle(ctx, foot, pixels, kit.BLUE)
            kit.DrawCircle(ctx, head, pixels, kit.BLUE)
        }
    }
    kit.DrawText(ctx, "Terrain in 3D: left digs, right builds (1 brush, 2 level, 3 smooth, 4 box; M material), B ball, C character, arrows turn, W / S zoom, T mesher, G detail.", {10, 10}, 18, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("triangles: %d   chunks meshed this frame: %d of %d   in total: %d", total_triangles(), rebuilt_now, CHUNK_COUNT, rebuilt_total), {10, 40}, 18, kit.DARK_GRAY)
}

// The chunks hold exactly the mesh of the whole field (when none waits for a rebuild and none was cut for its size).
chunks_match_whole :: proc() -> bool {
    for dirty in chunk_dirty {
        if dirty { return true }
    }
    needed: int
    for n in chunk_needed { needed += n }
    whole: int
    switch mesher {
    case .NETS: whole, _ = iso.IsoSurfaceIn(field[:], SIZE, LEVEL, {{0, 0, 0}, SIZE}, nil)
    case .TETRAHEDRA: whole, _ = iso.IsoSurfaceTetra(field[:], SIZE, LEVEL, {{0, 0, 0}, SIZE}, nil)
    case .CUBES: whole, _ = iso.IsoSurfaceCubes(field[:], SIZE, LEVEL, {{0, 0, 0}, SIZE}, nil)
    }
    return needed == whole
}

// The triangles of the whole field with the cubes mesher at full detail (what the level of detail is measured against).
chunks_needed_whole :: proc() -> int {
    whole, _ := iso.IsoSurfaceCubes(field[:], SIZE, LEVEL, {{0, 0, 0}, SIZE}, nil)
    return whole
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_total == CHUNK_COUNT && total_triangles() > 1000 }, "every chunk is meshed once at the start"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "the chunks hold the mesh of the whole field"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n, i in chunk_needed { if n > CHUNK_TRIANGLES || chunk_count[i] != n { return false } }
        return true
    }, "no chunk is cut for lack of room"),
    kit.MoveTo({640, 420}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return brush_hit.hit }, "the ray through the mouse hits the ground"),
    kit.Tap(.B),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ball_on && ball_touched }, "the ball fell on the ground and rests"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !iso.IsoSurfaceSolid(field[:], SIZE, LEVEL, ball) && iso.IsoSurfaceValue(field[:], SIZE, ball) < LEVEL }, "the ball is not inside the terrain"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return linalg_length(ball_velocity) < 0.2 }, "and it has come to rest"),
    kit.Tap(.C),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return char_on && char_grounded }, "the character stands on the ground"),
    kit.Hold(.L, 40),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return char_walked > 2 }, "it walks"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !iso.IsoSurfaceSolid(field[:], SIZE, LEVEL, char) && !iso.IsoSurfaceSolid(field[:], SIZE, LEVEL, char + {0, CHAR_HEIGHT, 0}) }, "and is not inside the terrain"),
    kit.Tap(.SPACE),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !char_grounded }, "a jump leaves the ground"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return char_grounded }, "and lands again"),
    kit.Drag({560, 420}, {720, 440}, 40, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_peak > 0 && rebuilt_peak < CHUNK_COUNT / 2 + 4 }, "a stroke meshes some chunks a frame, not all of them"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "after the dig the chunks still hold the whole mesh"),
    kit.Drag({600, 440}, {680, 440}, 20, .RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "after the build too"),
    kit.Tap(.M),
    kit.Tap(.N4),
    kit.Drag({600, 460}, {610, 460}, 6, .RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() && count_material(2) > 0 }, "a box of sand: the chunks hold the mesh and sand is in the mesh"),
    kit.Tap(.N2),
    kit.Drag({560, 470}, {640, 470}, 12, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "after a level"),
    kit.Tap(.N3),
    kit.Drag({600, 440}, {700, 440}, 12, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "after a smooth"),
    kit.Tap(.N1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { snapshot = field_sum(); return true }, "remember the window"),
    kit.Tap(.PAGE_UP),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return window.origin.x == CHUNK && chunks_match_whole() && abs(field_sum() - snapshot) > 0.01 }, "the window moved over the world and shows something else"),
    kit.Tap(.PAGE_DOWN),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return window.origin.x == 0 && chunks_match_whole() && abs(field_sum() - snapshot) < 0.01 }, "back again: the edits came back from the map"),
    kit.Drag({700, 450}, {640, 400}, 20, .LEFT),
    kit.Wait(2),
    kit.Capture("isosurface3d_terrain_edited"),
    // the other mesher: the chunks hold its mesh, an edit meshes some chunks, and back
    kit.Tap(.T),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesher == .TETRAHEDRA && chunks_match_whole() && total_triangles() > 3000 }, "marching tetrahedra: the chunks hold its mesh of the whole field"),
    kit.Capture("isosurface3d_terrain_tetrahedra"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n, i in chunk_needed { if n > CHUNK_TRIANGLES || chunk_count[i] != n { return false } }
        return true
    }, "and no chunk is cut for lack of room"),
    kit.Drag({600, 440}, {680, 440}, 20, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunks_match_whole() }, "an edit keeps them whole"),
    kit.Tap(.T),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesher == .CUBES && chunks_match_whole() && total_triangles() > 1000 }, "marching cubes: its mesh of the whole field"),
    kit.Capture("isosurface3d_terrain_cubes"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n, i in chunk_needed { if n > CHUNK_TRIANGLES || chunk_count[i] != n { return false } }
        return true
    }, "with no chunk cut"),
    // level of detail: far chunks from every second or fourth sample, fewer triangles, none cut, for every mesher
    kit.Tap(.G),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n in chunk_needed { if n > CHUNK_TRIANGLES { return false } }
        return lod && iso.IsoSurfaceLodValid(lod_map) && total_triangles() > 1000 && total_triangles() < chunks_needed_whole() - 300
    }, "cubes: far chunks use fewer triangles, the map is valid and none is cut for lack of room"),
    kit.Capture("isosurface3d_terrain_detail"),
    kit.Wait(1),
    kit.Tap(.T),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n in chunk_needed { if n > CHUNK_TRIANGLES { return false } }
        return mesher == .NETS && total_triangles() > 1000
    }, "nets at a level of detail (with skirts) fit too"),
    kit.Tap(.T),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for n in chunk_needed { if n > CHUNK_TRIANGLES { return false } }
        return mesher == .TETRAHEDRA && total_triangles() > 1000
    }, "and tetrahedra"),
    kit.Tap(.T),
    kit.Tap(.T),
    kit.Tap(.G),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !lod && mesher == .NETS && chunks_match_whole() }, "and back to the full mesh of surface nets"),
    kit.Wait(1),
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return total_triangles() >= 0 && rebuilt_now <= CHUNK_COUNT }, "never more chunks than there are"),
}
