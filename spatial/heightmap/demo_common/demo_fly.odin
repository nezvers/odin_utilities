#+private file
package demo_common

// The world of the biomes demo seen from a flying camera, drawn with the kit's coloured triangles (no 3D backend: the points are projected here, the cells are drawn from the far
// side to the near, which is a correct order for a height field). The camera is a sphere that slides along the ground with `HeightmapSphereSlide`, so it cannot fly into a hill, and the
// point under the mouse is found with `HeightmapRaycast` from the camera through that pixel. WASD moves (Shift is fast), Space and E go up, Ctrl and Q down, the arrows or a drag with
// the left mouse button turn.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import hm ".."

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
FOG_START :: f32(40)
FOG_END :: f32(150)
CAMERA_RADIUS :: f32(0.8)
STEP :: f32(1) / 60
SKY_TOP :: [3]f32{110, 160, 230}
SKY_HORIZON :: [3]f32{205, 222, 240}
MINIMAP :: kit.Rect{16, 544, 160, 160}
CHUNK :: 3000

position: [3]f32
yaw, pitch: f32
fov: f32              // vertical, in degrees
speed: f32
looking: bool

// the projected corners of the map: the screen point and the depth in front of the camera
screen_x, screen_y, depth: [N * N]f32
colors: [N * N]kit.Color
vertices: [(N - 1) * (N - 1) * 6]kit.Vertex
drawn_cells: int

map_texture: kit.Texture
map_version: int

// the point of the ground under the mouse
pick_valid: bool
pick: [3]f32
pick_distance: f32
pick_error: f32

init :: proc(ctx: ^kit.Context) {
    WorldEnsure()
    fov, speed = 70, 12
    resetCamera()
    looking, pick_valid = false, false
    map_texture, map_version = {}, -1
}

finit :: proc(ctx: ^kit.Context) {
    if map_texture != {} { kit.TextureUnload(ctx, map_texture) }
    map_texture = {}
}

resetCamera :: proc() {
    middle: f32 = f32(N - 1) * CELL * 0.5
    position = {middle, vscale * 1.8, 6}
    yaw, pitch = 0, -0.5
    keepOutOfGround()
}

// The camera is never in the ground: lifted out of it when the world changed under it
keepOutOfGround :: proc() {
    hm.HeightmapResolveSphere(&terrain, &position, CAMERA_RADIUS)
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

fly :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    b: Basis = basis()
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
    move: [3]f32
    if !ctx.ui_focus {
        move += b.forward * kit.AxisKeys(input, .S, .W)
        move += b.right * kit.AxisKeys(input, .A, .D)
        move.y += (1 if kit.KeyDown(input, .SPACE) || kit.KeyDown(input, .E) else 0) - (1 if kit.KeyDown(input, .LEFT_CTRL) || kit.KeyDown(input, .Q) else 0)
    }
    fast: f32 = 3 if kit.ShiftDown(input) else 1
    keepOutOfGround()
    position, _ = hm.HeightmapSphereSlide(&terrain, position, CAMERA_RADIUS, move * (speed * fast * STEP))
    // the map is a wall at its border and the sky has a ceiling
    limit: f32 = f32(N - 1) * CELL
    position.x, position.z = clamp(position.x, 0, limit), clamp(position.z, 0, limit)
    position.y = min(position.y, vscale * 4)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// drawing the ground

mix :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
    return a + (b - a) * t
}

// The cells of an axis from the edges towards the camera's cell: the far ones come first
order :: proc(a, camera_cell: int) -> int {
    if a <= camera_cell { return a }
    return (N - 2) - (a - camera_cell - 1)
}

// Every sample of the map to the screen, with the fog mixed into its colour
project :: proc(b: Basis) {
    focal: f32 = focalLength()
    for iz in 0 ..< N {
        for ix in 0 ..< N {
            i: int = iz * N + ix
            rel: [3]f32 = {f32(ix) * CELL - position.x, store[i] - position.y, f32(iz) * CELL - position.z}
            z: f32 = dot(rel, b.forward)
            depth[i] = z
            if z > NEAR {
                screen_x[i] = SCREEN.x * 0.5 + dot(rel, b.right) / z * focal
                screen_y[i] = SCREEN.y * 0.5 - dot(rel, b.up) / z * focal
            }
            distance: f32 = math.sqrt(dot(rel, rel))
            fog: f32 = clamp((distance - FOG_START) / (FOG_END - FOG_START), 0, 1)
            c: [3]f32 = mix(lit[i], SKY_HORIZON, fog * fog)
            colors[i] = {u8(c.r), u8(c.g), u8(c.b), 255}
        }
    }
}

drawGround :: proc(ctx: ^kit.Context, b: Basis) {
    project(b)
    cell_x: int = clamp(int(position.x / CELL), 0, N - 2)
    cell_z: int = clamp(int(position.z / CELL), 0, N - 2)
    count: int
    drawn_cells = 0
    for a in 0 ..< N - 1 {
        iz: int = order(a, cell_z)
        for c in 0 ..< N - 1 {
            ix: int = order(c, cell_x)
            i00: int = iz * N + ix
            i10, i01, i11: int = i00 + 1, i00 + N, i00 + N + 1
            // a corner behind the camera (or too near) drops the cell: there is no clipping
            if depth[i00] <= NEAR || depth[i10] <= NEAR || depth[i01] <= NEAR || depth[i11] <= NEAR { continue }
            low_x: f32 = min(screen_x[i00], screen_x[i10], screen_x[i01], screen_x[i11])
            high_x: f32 = max(screen_x[i00], screen_x[i10], screen_x[i01], screen_x[i11])
            low_y: f32 = min(screen_y[i00], screen_y[i10], screen_y[i01], screen_y[i11])
            high_y: f32 = max(screen_y[i00], screen_y[i10], screen_y[i01], screen_y[i11])
            if high_x < 0 || low_x > SCREEN.x || high_y < 0 || low_y > SCREEN.y { continue }
            p00: kit.Vertex = {{screen_x[i00], screen_y[i00]}, colors[i00]}
            p10: kit.Vertex = {{screen_x[i10], screen_y[i10]}, colors[i10]}
            p01: kit.Vertex = {{screen_x[i01], screen_y[i01]}, colors[i01]}
            p11: kit.Vertex = {{screen_x[i11], screen_y[i11]}, colors[i11]}
            // the diagonal of the heightmap's own triangles, so what is drawn is what is queried
            vertices[count + 0], vertices[count + 1], vertices[count + 2] = p00, p01, p11
            vertices[count + 3], vertices[count + 4], vertices[count + 5] = p00, p11, p10
            count += 6
            drawn_cells += 1
        }
    }
    for start := 0; start < count; start += CHUNK {
        kit.DrawTriangles(ctx, vertices[start:min(start + CHUNK, count)])
    }
}

drawSky :: proc(ctx: ^kit.Context) {
    BANDS :: 24
    for band in 0 ..< BANDS {
        c: [3]f32 = mix(SKY_TOP, SKY_HORIZON, f32(band) / (BANDS - 1))
        kit.DrawRect(ctx, {0, f32(band) * SCREEN.y / BANDS, SCREEN.x, SCREEN.y / BANDS + 1}, {u8(c.r), u8(c.g), u8(c.b), 255})
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    in_view: bool = !ctx.ui_hover && mouse.y > 48 && !kit.PointInRect(mouse, MINIMAP)
    if kit.MousePressed(&ctx.input) { looking = in_view }
    if kit.MouseReleased(&ctx.input) { looking = false }
    fly(ctx)
    // what is under the mouse: a ray from the camera through the pixel
    pick_valid = false
    if in_view && !looking {
        b: Basis = basis()
        focal: f32 = focalLength()
        direction: [3]f32 = b.forward + b.right * ((mouse.x - SCREEN.x * 0.5) / focal) + b.up * ((SCREEN.y * 0.5 - mouse.y) / focal)
        length: f32 = math.sqrt(dot(direction, direction))
        direction /= length
        hit, ok := hm.HeightmapRaycast(&terrain, {position, direction}, 400)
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
    drawGround(ctx, b)
    if pick_valid { drawPick(ctx, b) }
    drawMinimap(ctx)
    drawControls(ctx)
}

drawPick :: proc(ctx: ^kit.Context, b: Basis) {
    rel: [3]f32 = pick - position
    z: f32 = dot(rel, b.forward)
    if z <= NEAR { return }
    focal: f32 = focalLength()
    at: kit.Vec2 = {SCREEN.x * 0.5 + dot(rel, b.right) / z * focal, SCREEN.y * 0.5 - dot(rel, b.up) / z * focal}
    kit.DrawCircle(ctx, at, 7, kit.BLACK)
    kit.DrawCircle(ctx, at, 5, kit.ORANGE)
    ix: int = clamp(int(pick.x / CELL + 0.5), 0, N - 1)
    iz: int = clamp(int(pick.z / CELL + 0.5), 0, N - 1)
    text: string = fmt.tprintf("%s, height %.1f, %.0f m away", BIOME_NAMES[biome[iz * N + ix]], pick.y, pick_distance)
    kit.DrawRect(ctx, {at.x + 12, at.y - 10, f32(len(text)) * 8.6 + 12, 22}, {255, 255, 255, 210})
    kit.DrawText(ctx, text, {at.x + 18, at.y - 7}, 15, kit.BLACK)
}

// The map from above with the camera and the way it looks
drawMinimap :: proc(ctx: ^kit.Context) {
    if map_version != world_version {
        if map_texture != {} { kit.TextureUnload(ctx, map_texture) }
        map_texture = kit.TextureFromPixels(ctx, N, N, pixels[:])
        map_version = world_version
    }
    kit.DrawRect(ctx, {MINIMAP.x - 3, MINIMAP.y - 3, MINIMAP.z + 6, MINIMAP.w + 6}, {255, 255, 255, 220})
    if map_texture != {} { kit.DrawTexture(ctx, map_texture, MINIMAP) }
    scale: f32 = MINIMAP.z / (N * CELL)
    at: kit.Vec2 = {MINIMAP.x + position.x * scale, MINIMAP.y + position.z * scale}
    left: [2]f32 = {math.sin(yaw - 0.5), math.cos(yaw - 0.5)}
    right: [2]f32 = {math.sin(yaw + 0.5), math.cos(yaw + 0.5)}
    kit.DrawLine(ctx, at, at + kit.Vec2{left.x, left.y} * 26, 2, kit.WHITE)
    kit.DrawLine(ctx, at, at + kit.Vec2{right.x, right.y} * 26, 2, kit.WHITE)
    kit.DrawCircle(ctx, at, 4, kit.ORANGE)
    kit.DrawRectOutline(ctx, MINIMAP, 1, kit.DARK_GRAY)
}

drawControls :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, SCREEN.x, 40}, {255, 255, 255, 215})
    kit.Slider(ctx, {10, 9, 250, 22}, "view", &fov, 40, 100)
    kit.Slider(ctx, {280, 9, 250, 22}, "speed", &speed, 3, 40)
    if kit.Button(ctx, {550, 6, 120, 28}, "New world") {
        seed = math.mod(seed + 1, 41)
        regenerate = true
        WorldRefresh()
        keepOutOfGround()
    }
    if kit.Button(ctx, {680, 6, 110, 28}, "Reset view") { resetCamera() }
    kit.DrawText(ctx, "WASD fly   Space/E up   Ctrl/Q down   Shift fast   drag or arrows look", {810, 6}, 14, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("seed %d    %.1f above the ground", int(seed), position.y - groundUnder(position) - CAMERA_RADIUS), {810, 22}, 14, kit.DARK_GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    // the camera is a sphere in the open: its centre is above the surface under it
    kit.Always(proc(ctx: ^kit.Context) -> bool { return position.y >= groundUnder(position) - 0.02 }, "the camera is above the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !pick_valid || pick_error < 0.02 }, "the point under the mouse is on the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return position.x >= 0 && position.x <= f32(N - 1) * CELL && position.z >= 0 && position.z <= f32(N - 1) * CELL }, "the camera is over the map"),
}

start_z, start_yaw, start_y: f32

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn_cells > 1000 }, "the ground is drawn"),
    // flying forward
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_z = position.z; return true }, "z before"),
    kit.Hold(.W, 50),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.z > start_z + 4 }, "W flies forward"),
    // turning with a drag of the left mouse button
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_yaw = yaw; return true }, "yaw before"),
    kit.Drag({640, 400}, {720, 380}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return yaw > start_yaw + 0.1 }, "dragging to the right turns right"),
    // down into the ground: the camera slides along it, it does not enter
    kit.Hold(.LEFT_CTRL, 90),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.y >= groundUnder(position) - 0.02 }, "the ground stops the camera"),
    kit.Hold(.E, 40),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { start_y = position.y; return position.y > groundUnder(position) + 1 }, "E rises"),
    kit.MoveTo({900, 450}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return pick_valid }, "the mouse points at the ground"),
    kit.Capture("fly"),
}
