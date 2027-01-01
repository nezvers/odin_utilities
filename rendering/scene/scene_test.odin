#+build !js
package render_scene

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import rlight "../lighting"

@(private="file")
TestStorage :: struct {
    instances: [Kind][8]Instance,
    highlight: [Kind][2]Instance,
    pairs:     [2][8][2]u32,
    scratch:   [8]Instance,
    keys:      [8]f32,
}

@(private="file")
testScene :: proc(scene: ^Scene, s: ^TestStorage) {
    storage: [Kind][]Instance
    highlight: [Kind][]Instance
    for kind in Kind {
        storage[kind] = s.instances[kind][:]
        highlight[kind] = s.highlight[kind][:]
    }
    SceneInit(scene, storage, highlight, {pairs = {s.pairs[0][:], s.pairs[1][:]}, scratch = s.scratch[:], keys = s.keys[:]})
}

@(private="file")
AXES :: [3]Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

// Opaque from the front, transparent from the back, both counted; a full kind drops and counts the rest
@(test)
test_scene_keeps_opaque_and_transparent_apart :: proc(t: ^testing.T) {
    s: TestStorage
    scene: Scene
    testScene(&scene, &s)
    SceneAppend(&scene, .CUBE, InstanceBox(AXES, {0, 0, 1}, {1, 0, 0, 1}, {}))
    SceneAppend(&scene, .CUBE, InstanceBox(AXES, {0, 0, 2}, {1, 0, 0, 0.5}, {}))
    SceneAppend(&scene, .SPHERE, InstanceSphere(AXES, {0, 0, 3}, 0.5, {0, 1, 0, 1}, {}))
    opaque, clear := SceneInstances(&scene, .CUBE)
    testing.expect_value(t, len(opaque), 1)
    testing.expect_value(t, len(clear), 1)
    testing.expect_value(t, clear[0].row2.w, f32(2))
    testing.expect_value(t, SceneCount(&scene), 3)
    for i in 0 ..< 10 { SceneAppend(&scene, .CAPSULE, InstanceCapsule(AXES, {f32(i), 0, 0}, 1, 0.2, {1, 1, 1, 1}, {})) }
    testing.expect_value(t, scene.dropped, 2)
    SceneClear(&scene)
    testing.expect_value(t, SceneCount(&scene), 0)
    testing.expect_value(t, scene.dropped, 0)
}

// Opaque cubes near to far, transparent ones far to near, triangles in the order they came
@(test)
test_scene_finish_sorts_for_drawing :: proc(t: ^testing.T) {
    s: TestStorage
    scene: Scene
    testScene(&scene, &s)
    for z in ([]f32{5, 1, 3, 2, 4}) {
        SceneAppend(&scene, .CUBE, InstanceBox(AXES, {0, 0, z}, {1, 1, 1, 1}, {}))
        SceneAppend(&scene, .CUBE, InstanceBox(AXES, {1, 0, z}, {1, 1, 1, 0.5}, {}))
        SceneAppend(&scene, .TRIANGLE, InstanceTriangle({0, 0, z}, {1, 0, z}, {0, 1, z}, {1, 1, 1, 1}, {}))
    }
    SceneFinish(&scene, {0, 0, 0})
    opaque, clear := SceneInstances(&scene, .CUBE)
    for i in 1 ..< len(opaque) { testing.expect(t, opaque[i - 1].row2.w < opaque[i].row2.w, "opaque near to far") }
    for i in 1 ..< len(clear) { testing.expect(t, clear[i - 1].row2.w > clear[i].row2.w, "transparent far to near") }
    triangles, _ := SceneInstances(&scene, .TRIANGLE)
    testing.expect_value(t, triangles[0].row0.z, f32(5))
    testing.expect_value(t, triangles[1].row0.z, f32(1))
    testing.expect_value(t, triangles[0].params.xyz, [3]f32{0, 0, 1})
}

// Highlighted instances are copied for the outline, up to their storage, and a clear forgets them
@(test)
test_scene_highlight :: proc(t: ^testing.T) {
    s: TestStorage
    scene: Scene
    testScene(&scene, &s)
    SceneAppend(&scene, .SPHERE, InstanceSphere(AXES, {}, 1, {1, 1, 1, 1}, {}))
    testing.expect(t, !SceneHighlightAny(&scene))
    for _ in 0 ..< 3 { SceneAppend(&scene, .SPHERE, InstanceSphere(AXES, {}, 1, {1, 1, 1, 0.5}, {}), true) }
    testing.expect_value(t, len(SceneHighlight(&scene, .SPHERE)), 2)
    testing.expect_value(t, SceneCount(&scene), 4)
    SceneClear(&scene)
    testing.expect(t, !SceneHighlightAny(&scene))
}

@(test)
test_srgb_and_material :: proc(t: ^testing.T) {
    testing.expect_value(t, SrgbToLinear(0), 0)
    testing.expect(t, abs(SrgbToLinear(1) - 1) < 1e-6)
    testing.expect(t, abs(SrgbToLinear(0.5) - 0.2140) < 1e-3)
    testing.expect_value(t, ColorLinear({1, 0, 0, 0.25}).a, 0.25)
    testing.expect_value(t, InstanceMaterial(0.5, 0.25, GRID_CELL), [4]f32{0.5, 0.25, 1, GRID_CELL})
    testing.expect_value(t, InstanceMaterial(0, 1), [4]f32{0, 1, 0, 0})
}

@(private="file")
testView :: proc() -> View {
    eye: Vec3 = {0, 4, 8}
    back: Vec3 = normalize(eye)
    right: Vec3 = normalize(cross({0, 1, 0}, back))
    return {eye = eye, right = right, up = cross(back, right), back = back, fov = 0.8, near = 0.1, far = 100}
}

// The settings reach the frame: the flat ambient replaces the sky light in sun.a, exposure and saturation the tone, the sun strength its
// radiance; the panel's angles give the direction back; the sky is baked once per sun
@(test)
test_settings_reach_the_frame :: proc(t: ^testing.T) {
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    sky: Sky
    SkyInit(&sky, pixels)
    settings: Settings = SETTINGS_DEFAULT
    standard: Frame = FrameMake(testView(), settings, &sky)
    testing.expect_value(t, standard.sun.a, 0)
    testing.expect_value(t, standard.tone, [2]f32{EXPOSURE_EV, SATURATION})
    testing.expect(t, standard.ibl_version > 0, "the first frame bakes the sky")
    settings.ibl = false
    settings.exposure = -1
    settings.saturation = 1
    settings.sun_strength = 0.4
    changed: Frame = FrameMake(testView(), settings, &sky)
    testing.expect_value(t, changed.sun.a, FLAT_AMBIENT)
    testing.expect_value(t, changed.tone, [2]f32{-1, 1})
    testing.expect_value(t, changed.ibl_version, standard.ibl_version)
    testing.expect(t, abs(changed.sun.r - standard.sun.r * 0.5) < 1e-4, "half the sun strength halves the radiance")
    testing.expect(t, abs(standard.tan_half_fov - math.tan(f32(0.4))) < 1e-6)
    azimuth, elevation: f32 = SunAngles(SUN_DIRECTION)
    back: Vec3 = SunDirection(azimuth, elevation) - normalize(SUN_DIRECTION)
    testing.expect(t, dot(back, back) < 1e-10, "the angles give the direction back")
}

// The light of a puff: the sky adds to the sun (more than the sun alone, bluer than it), the flat ambient replaces the sky, and a sun
// under the horizon leaves the sky alone
@(test)
test_diffuse_light :: proc(t: ^testing.T) {
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    sky: Sky
    SkyInit(&sky, pixels)
    settings: Settings = SETTINGS_DEFAULT
    frame: Frame = FrameMake(testView(), settings, &sky)
    light: Vec3 = FrameDiffuseLight(frame, &sky)
    sun: Vec3 = frame.sun.xyz / math.PI * 0.5
    // a surface facing the sun gets the whole sun, a puff half of it
    sun_part, ambient := FrameLambertLight(frame, &sky)
    testing.expectf(t, abs(sun_part.y - frame.sun.y / math.PI * frame.sky.y) < 1e-5 && abs(sun_part.y * 0.5 + ambient.y - light.y) < 1e-5, "Lambert parts %v %v against the puff's %v", sun_part, ambient, light)
    testing.expectf(t, light.z > sun.z && light.x > sun.x, "the sky adds light: %v against the sun's %v", light, sun)
    testing.expectf(t, light.z - sun.z > light.x - sun.x, "the sky's part is bluer: %v", light - sun)
    settings.ibl = false
    flat: Frame = FrameMake(testView(), settings, &sky)
    testing.expect(t, abs(FrameDiffuseLight(flat, &sky).y - (sun.y + FLAT_AMBIENT)) < 1e-5, "the flat ambient replaces the sky")
    settings.ibl = true
    settings.sun_dir = {0.3, -0.5, 0.2}
    night: Frame = FrameMake(testView(), settings, &sky)
    dark: Vec3 = FrameDiffuseLight(night, &sky)
    testing.expectf(t, dark.y < light.y * 0.5, "a sun under the horizon lights no puff: %v", dark)
}

@(private="file")
testFrame :: proc() -> (frame: Frame) {
    view: View = testView()
    frame.eye = view.eye
    frame.look = -view.back
    frame.right = view.right
    frame.up = view.up
    frame.tan_half_fov = math.tan(view.fov * 0.5)
    frame.near, frame.far = view.near, view.far
    frame.sun_dir = normalize(SUN_DIRECTION)
    return
}

@(test)
test_shadow_modes :: proc(t: ^testing.T) {
    frame: Frame = testFrame()
    off: Shadow = ShadowFit(frame, 1.5, .OFF)
    testing.expect_value(t, off.count, 0)
    simple: Shadow = ShadowFit(frame, 1.5, .SIMPLE)
    testing.expect_value(t, simple.count, 1)
    testing.expect_value(t, simple.map_size, SHADOW_SIMPLE_SIZE)
    cascaded: Shadow = ShadowFit(frame, 1.5, .CASCADED)
    testing.expect_value(t, cascaded.count, SHADOW_CASCADES)
    testing.expect_value(t, cascaded.map_size, 2 * SHADOW_CASCADE_SIZE)
}

// The shadow row of the atlas: its own row after the BRDF table, the mode, count and sizes where the shaders read them
@(test)
test_shadow_row_layout :: proc(t: ^testing.T) {
    testing.expect_value(t, SHADOW_ROW, rlight.ENVIRONMENT_HEIGHT)
    testing.expect(t, SHADOW_TEXELS <= SKY_WIDTH)
    frame: Frame = testFrame()
    s: Shadow = ShadowFit(frame, 1.5, .CASCADED)
    texels: [SHADOW_TEXELS][4]f32 = ShadowTexels(s, frame)
    testing.expect_value(t, texels[15], [4]f32{f32(ShadowMode.CASCADED), 4, SHADOW_CASCADE_SIZE, 2 * SHADOW_CASCADE_SIZE})
    testing.expect_value(t, texels[5], s.fits[1].rows[2])
    testing.expect_value(t, texels[12], [4]f32{s.fits[0].far, s.fits[1].far, s.fits[2].far, s.fits[3].far})
}

// Every case gets MEASURE_ROUNDS blocks of timed frames after its settle frames, with its own settings set, and the medians are per case
@(test)
test_measure_times_every_case_in_turns :: proc(t: ^testing.T) {
    m: ^Measure = new(Measure)
    defer free(m)
    settings: Settings = SETTINGS_DEFAULT
    cases: [MEASURE_CASE_COUNT]MeasureCase = MEASURE_CASES
    timed_frames: int
    for !MeasureDone(m) {
        frame: int = m.frame
        if MeasureBegin(m, &settings) {
            timed_frames += 1
            c: MeasureCase = cases[m.timing]
            ok: bool = settings.ao == c.ao && settings.ao_quality == c.quality && settings.ao_resolution == c.resolution && settings.float_target == c.float_target && settings.msaa == c.msaa && settings.msaa_prepass == c.msaa_prepass
            testing.expect(t, ok, "a timed frame draws with the settings of its case")
            testing.expect(t, frame % (MEASURE_SETTLE + MEASURE_BLOCK) >= MEASURE_SETTLE, "the settle frames of a block are not timed")
            // each case takes a time of its own: the medians come out per case
            MeasureAdd(m, f64(m.timing) + 1, 1280, 720)
        }
    }
    testing.expect_value(t, m.frame, MEASURE_FRAMES)
    testing.expect_value(t, timed_frames, MEASURE_CASE_COUNT * MEASURE_ROUNDS * MEASURE_BLOCK)
    testing.expect(t, !MeasureBegin(m, &settings), "nothing is timed after the last block")
    medians: [MEASURE_CASE_COUNT]f64 = MeasureMedians(m)
    for i in 0 ..< MEASURE_CASE_COUNT {
        testing.expect_value(t, m.counts[i], MEASURE_ROUNDS * MEASURE_BLOCK)
        testing.expect_value(t, medians[i], f64(i) + 1)
    }
    testing.expect_value(t, m.size, [2]int{1280, 720})
}

@(test)
lightTexelsTest :: proc(t: ^testing.T) {
    frame: Frame
    testing.expect(t, FrameLightAdd(&frame, Light{position = {1, 2, 3}, range = 5, color = {1, 0.5, 0.25}}))
    testing.expect(t, FrameLightAdd(&frame, Light{position = {0, 4, 0}, color = {2, 2, 2}, direction = {0, -2, 0}, inner = 0.2, outer = 0.5}))
    texels: [LIGHTS_TEXELS][4]f32 = LightTexels(frame)
    testing.expect_value(t, texels[0].x, 2)
    testing.expect_value(t, texels[1], [4]f32{1, 2, 3, 5})
    // a point light has no cone: scale 0, offset 1 (the shader's cone factor is skipped)
    testing.expect_value(t, texels[2].w, 0)
    testing.expect_value(t, texels[3].w, 1)
    // the spot: its axis normalized, full inside the inner angle (scale * cos(inner) + offset = 1), none at the outer (0)
    testing.expect_value(t, texels[6].xyz, [3]f32{0, -1, 0})
    scale: f32 = texels[5].w
    testing.expect(t, abs(scale * math.cos(f32(0.2)) + texels[6].w - 1) < 1e-4)
    testing.expect(t, abs(scale * math.cos(f32(0.5)) + texels[6].w) < 1e-4)
    for _ in 0 ..< LIGHTS_MAX { _ = FrameLightAdd(&frame, Light{}) }
    testing.expect(t, !FrameLightAdd(&frame, Light{}))
    testing.expect_value(t, frame.light_count, LIGHTS_MAX)
}

@(test)
lightTilesTest :: proc(t: ^testing.T) {
    sky: Sky
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    SkyInit(&sky, pixels)
    view: View = {eye = {0, 0, 0}, right = {1, 0, 0}, up = {0, 1, 0}, back = {0, 0, 1}, fov = 1.0, near = 0.1, far = 100}
    frame: Frame = FrameMake(view, SETTINGS_DEFAULT, &sky)
    texels: [][4]f32 = make([][4]f32, SKY_WIDTH * TILES_ROWS_MAX)
    defer delete(texels)
    // few lights: no tiles
    testing.expect(t, FrameLightAdd(&frame, Light{position = {0, 0, -5}, range = 1}))
    testing.expect_value(t, LightTilesMake(frame, 1280, 720, false, texels).size, 0)
    // one small light straight ahead lights the middle tiles and none at the corners; a light behind the camera none
    for _ in 0 ..< TILES_MIN_LIGHTS { _ = FrameLightAdd(&frame, Light{position = {0, 0, 5}, range = 1}) }
    tiles: LightTiles = LightTilesMake(frame, 1280, 720, false, texels)
    testing.expect_value(t, tiles.size, TILE_SIZE_MIN)
    testing.expect_value(t, tiles.grid_w, 80)
    testing.expect_value(t, tiles.grid_h, 45)
    centre: [4]f32 = texels[22 * SKY_WIDTH + 40]
    testing.expect_value(t, centre[0], 1)   // the first light only
    testing.expect_value(t, texels[0], [4]f32{})
    testing.expect_value(t, texels[44 * SKY_WIDTH + 79], [4]f32{})
    // an unlimited light reaches every tile, a light with the tiles switched off gives none
    frame.light_count = 0
    _ = FrameLightAdd(&frame, Light{position = {0, 0, 0}})
    for _ in 0 ..< TILES_MIN_LIGHTS { _ = FrameLightAdd(&frame, Light{position = {0, 0, -5}, range = 1}) }
    _ = LightTilesMake(frame, 1280, 720, false, texels)
    testing.expect_value(t, texels[0][0], 1)
    testing.expect_value(t, texels[44 * SKY_WIDTH + 79][0], 1)
    frame.light_tiles_off = true
    testing.expect_value(t, LightTilesMake(frame, 1280, 720, false, texels).size, 0)
}

// The tile masks keep every pixel a spot can light: points inside its cone, projected, sit in tiles that hold its bit
@(test)
lightTilesSpotTest :: proc(t: ^testing.T) {
    sky: Sky
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    SkyInit(&sky, pixels)
    view: View = {eye = {0, 0, 0}, right = {1, 0, 0}, up = {0, 1, 0}, back = {0, 0, 1}, fov = 1.0, near = 0.1, far = 100}
    frame: Frame = FrameMake(view, SETTINGS_DEFAULT, &sky)
    texels: [][4]f32 = make([][4]f32, SKY_WIDTH * TILES_ROWS_MAX)
    defer delete(texels)
    spot: Light = {position = {1, 0.5, -3}, range = 4, direction = {0.6, -0.3, -1}, inner = 0.2, outer = 0.5, color = {1, 1, 1}}
    _ = FrameLightAdd(&frame, spot)
    for _ in 0 ..< TILES_MIN_LIGHTS { _ = FrameLightAdd(&frame, Light{position = {50, 50, 50}, range = 1}) }
    tiles: LightTiles = LightTilesMake(frame, 1280, 720, false, texels)
    axis: Vec3 = normalize(spot.direction)
    side: Vec3 = normalize(cross(axis, {0, 1, 0}))
    other: Vec3 = cross(axis, side)
    tan_y: f32 = frame.tan_half_fov
    tan_x: f32 = tan_y * 1280.0 / 720.0
    checked, missed: int
    for ai in 0 ..< 8 {
        for ri in 1 ..= 5 {
            for di in 1 ..= 8 {
                angle: f32 = f32(ai) * math.PI / 4
                off: f32 = spot.outer * f32(ri) / 5
                dist: f32 = spot.range * f32(di) / 8
                dir: Vec3 = normalize(axis * math.cos(off) + (side * math.cos(angle) + other * math.sin(angle)) * math.sin(off))
                p: Vec3 = spot.position + dir * dist
                z: f32 = -p.z
                if z <= frame.near { continue }
                px: int = int((p.x / z / tan_x * 0.5 + 0.5) * 1280)
                py: int = int((0.5 - p.y / z / tan_y * 0.5) * 720)
                if px < 0 || px >= 1280 || py < 0 || py >= 720 { continue }
                checked += 1
                if int(texels[(py / tiles.size) * SKY_WIDTH + px / tiles.size][0]) & 1 == 0 { missed += 1 }
            }
        }
    }
    testing.expect(t, checked > 100)
    testing.expect_value(t, missed, 0)
}

// The depth bins: a pixel at any depth inside a light's sphere sits in a bin that holds the light's bit, and a far light's bit is missing from the
// near bins (the shader's bin formula: log2(depth) * scale + offset, texels BINS and BINS + 1 of the row)
@(test)
lightBinsTest :: proc(t: ^testing.T) {
    sky: Sky
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    SkyInit(&sky, pixels)
    view: View = {eye = {0, 0, 0}, right = {1, 0, 0}, up = {0, 1, 0}, back = {0, 0, 1}, fov = 1.0, near = 0.1, far = 100}
    frame: Frame = FrameMake(view, SETTINGS_DEFAULT, &sky)
    texels: [][4]f32 = make([][4]f32, SKY_WIDTH * TILES_ROWS_MAX)
    defer delete(texels)
    _ = FrameLightAdd(&frame, Light{position = {0, 0, -5}, range = 2, color = {1, 1, 1}})
    _ = FrameLightAdd(&frame, Light{position = {0, 0, -30}, range = 4, color = {1, 1, 1}})
    for _ in 0 ..< TILES_MIN_LIGHTS { _ = FrameLightAdd(&frame, Light{position = {0, 0, -60}, range = 1, color = {1, 1, 1}}) }
    _ = LightTilesMake(frame, 1280, 720, false, texels)
    row: []([4]f32) = texels[SKY_WIDTH * (TILES_ROWS_MAX - 1):][:SKY_WIDTH]
    scale, offset: f32 = row[BINS].w, row[BINS + 1].w
    binOf :: proc(depth, scale, offset: f32) -> int { return clamp(int(math.floor(math.log2(depth) * scale + offset)), 0, BINS - 1) }
    for z: f32 = 3; z <= 7; z += 0.25 { testing.expect(t, int(row[binOf(z, scale, offset)][0]) & 1 != 0) }
    for z: f32 = 26; z <= 34; z += 0.25 { testing.expect(t, int(row[binOf(z, scale, offset)][0]) & 2 != 0) }
    testing.expect(t, int(row[binOf(1, scale, offset)][0]) & 3 == 0)
    testing.expect(t, int(row[binOf(15, scale, offset)][0]) & 3 == 0)
}

// A point light's tiles are those its sphere meets: every pixel inside the sphere sits in a tile with its bit, and the corners of the box around
// the sphere's picture, which the sphere does not reach, are left out
@(test)
lightTilesSphereTest :: proc(t: ^testing.T) {
    sky: Sky
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    SkyInit(&sky, pixels)
    view: View = {eye = {0, 0, 0}, right = {1, 0, 0}, up = {0, 1, 0}, back = {0, 0, 1}, fov = 1.0, near = 0.1, far = 100}
    frame: Frame = FrameMake(view, SETTINGS_DEFAULT, &sky)
    texels: [][4]f32 = make([][4]f32, SKY_WIDTH * TILES_ROWS_MAX)
    defer delete(texels)
    light: Light = {position = {1.2, 0.6, -9}, range = 4, color = {1, 1, 1}}
    _ = FrameLightAdd(&frame, light)
    for _ in 0 ..< TILES_MIN_LIGHTS { _ = FrameLightAdd(&frame, Light{position = {50, 50, 50}, range = 1}) }
    tiles: LightTiles = LightTilesMake(frame, 1280, 720, false, texels)
    tan_y: f32 = frame.tan_half_fov
    tan_x: f32 = tan_y * 1280.0 / 720.0
    checked, missed: int
    for xi in -8 ..= 8 {
        for yi in -8 ..= 8 {
            for zi in -8 ..= 8 {
                p: Vec3 = light.position + Vec3{f32(xi), f32(yi), f32(zi)} * (light.range / 8)
                if dot(p - light.position, p - light.position) > light.range * light.range { continue }
                z: f32 = -p.z
                if z <= frame.near { continue }
                px: int = int((p.x / z / tan_x * 0.5 + 0.5) * 1280)
                py: int = int((0.5 - p.y / z / tan_y * 0.5) * 720)
                if px < 0 || px >= 1280 || py < 0 || py >= 720 { continue }
                checked += 1
                if int(texels[(py / tiles.size) * SKY_WIDTH + px / tiles.size][0]) & 1 == 0 { missed += 1 }
            }
        }
    }
    testing.expect(t, checked > 1000)
    testing.expect_value(t, missed, 0)
    // the sphere's picture is round, so fewer tiles than the box around it holds
    set, box_x0, box_x1, box_y0, box_y1: int = 0, tiles.grid_w, -1, tiles.grid_h, -1
    for ty in 0 ..< tiles.grid_h {
        for tx in 0 ..< tiles.grid_w {
            if int(texels[ty * SKY_WIDTH + tx][0]) & 1 != 0 {
                set += 1
                box_x0, box_x1 = min(box_x0, tx), max(box_x1, tx)
                box_y0, box_y1 = min(box_y0, ty), max(box_y1, ty)
            }
        }
    }
    box: int = (box_x1 - box_x0 + 1) * (box_y1 - box_y0 + 1)
    testing.expect(t, set > 0 && set < box * 9 / 10, "the tiles of a light leave the corners of its box out")
}

// The cull of 64 lights at 4K stays far below a frame
@(test)
lightTilesTimeTest :: proc(t: ^testing.T) {
    sky: Sky
    pixels: [][4]f32 = make([][4]f32, SKY_WIDTH * SKY_HEIGHT)
    defer delete(pixels)
    SkyInit(&sky, pixels)
    view: View = {eye = {0, 2, 8}, right = {1, 0, 0}, up = {0, 1, 0}, back = {0, 0, 1}, fov = 0.8, near = 0.1, far = 100}
    frame: Frame = FrameMake(view, SETTINGS_DEFAULT, &sky)
    texels: [][4]f32 = make([][4]f32, SKY_WIDTH * TILES_ROWS_MAX)
    defer delete(texels)
    for i in 0 ..< LIGHTS_MAX { _ = FrameLightAdd(&frame, Light{position = {f32(i % 8) - 3.5, 1, -f32(i / 8)}, range = 6}) }
    start: time.Tick = time.tick_now()
    runs :: 20
    for _ in 0 ..< runs { _ = LightTilesMake(frame, 3840, 2160, false, texels) }
    per: f64 = time.duration_milliseconds(time.tick_since(start)) / runs
    fmt.printfln("[light tiles] 64 lights at 3840 x 2160: %.3f ms a frame", per)
    // a build without optimization runs this loop about ten times slower (the default -o:minimal too) (13 ms against 1.4 ms at -o:speed, 2027-01-01)
    limit: f64 = 5.0 when ODIN_OPTIMIZATION_MODE >= .Size else 30.0
    testing.expect(t, per < limit)
}

@(test)
lightShadowTest :: proc(t: ^testing.T) {
    frame: Frame
    frame.eye = {0, 0, 0}
    // a spot, a point light farther away and one nearer, none asking, the point lights too many for the budget together
    _ = FrameLightAdd(&frame, Light{position = {10, 0, 0}, range = 5, color = {1, 1, 1}, shadow = true})                           // 0: far point light
    _ = FrameLightAdd(&frame, Light{position = {0, 0, 3}, range = 5, color = {1, 1, 1}})                                           // 1: no shadow asked
    _ = FrameLightAdd(&frame, Light{position = {2, 0, 0}, range = 4, color = {1, 1, 1}, shadow = true})                            // 2: near point light
    _ = FrameLightAdd(&frame, Light{position = {0, 5, 0}, range = 8, direction = {0, -1, 0}, inner = 0.2, outer = 0.4, shadow = true}) // 3: spot
    shadows: LightShadows = LightShadowFit(frame)
    testing.expect_value(t, shadows.first[2], 0)    // the nearest first: six views
    testing.expect_value(t, shadows.first[3], 6)    // then the spot, one view
    testing.expect_value(t, shadows.first[0], -1)   // the far point light does not fit the budget of 8
    testing.expect_value(t, shadows.first[1], -1)
    testing.expect_value(t, shadows.count, 7)
    // the point light's faces: a point 2 units along +x of the light sits at the middle of face 0 and inside the depth range
    centre: [4]f32 = shadows.views[0].clip * [4]f32{4, 0, 0, 1}
    testing.expect(t, abs(centre.x / centre.w) < 1e-5 && abs(centre.y / centre.w) < 1e-5)
    depth: f32 = centre.z / centre.w
    testing.expect(t, depth > -1 && depth < 1)
    beyond: [4]f32 = shadows.views[0].clip * [4]f32{7, 0, 0, 1}   // 5 units from the light, past its range of 4
    testing.expect(t, beyond.z / beyond.w > 1)
    // the spot looks down: a point under it is in the middle
    under: [4]f32 = shadows.views[6].clip * [4]f32{0, 1, 0, 1}
    testing.expect(t, abs(under.x / under.w) < 1e-5 && abs(under.y / under.w) < 1e-5 && under.w > 0)
    // the texels: the matrix rows and the lights' first views + 1
    texels: [LIGHT_SHADOW_TEXELS][4]f32 = LightShadowTexels(shadows)
    testing.expect_value(t, texels[4 * 6][0], shadows.views[6].clip[0, 0])
    testing.expect_value(t, texels[4 * LIGHT_SHADOW_VIEWS_MAX + 0][2], 1)   // light 2: first view 0
    testing.expect_value(t, texels[4 * LIGHT_SHADOW_VIEWS_MAX + 0][3], 7)   // light 3: first view 6
    testing.expect_value(t, texels[4 * LIGHT_SHADOW_VIEWS_MAX + 0][0], 0)
    testing.expect_value(t, LightShadowOrigin(5), [2]int{LIGHT_SHADOW_SIZE, LIGHT_SHADOW_SIZE})
}

// The views' fingerprint: the same scene gives the same key, a moved instance or light gives another, and it is never 0
@(test)
lightShadowKeyTest :: proc(t: ^testing.T) {
    s: TestStorage
    scene: Scene
    testScene(&scene, &s)
    SceneAppend(&scene, .CUBE, InstanceBox(AXES, {0, 0, 1}, {1, 0, 0, 1}, {}))
    frame: Frame
    testing.expect(t, FrameLightAdd(&frame, Light{position = {1, 2, 3}, range = 5, color = {1, 1, 1}, shadow = true}))
    shadows: LightShadows = LightShadowFit(frame)
    testing.expect(t, shadows.count > 0)
    key: u64 = LightShadowKey(&scene, shadows, 7)
    testing.expect(t, key != 0)
    testing.expect_value(t, LightShadowKey(&scene, shadows, 7), key)
    testing.expect(t, LightShadowKey(&scene, shadows, 8) != key)
    opaque, _ := SceneInstances(&scene, .CUBE)
    opaque[0].row2.w += 0.5
    testing.expect(t, LightShadowKey(&scene, shadows, 7) != key)
    opaque[0].row2.w -= 0.5
    testing.expect_value(t, LightShadowKey(&scene, shadows, 7), key)
    frame.lights[0].position.x += 1
    testing.expect(t, LightShadowKey(&scene, LightShadowFit(frame), 7) != key)
}

// A point light's six views: a caster that moves on one side changes the key of the views that see it, not of the ones that look away; the
// instances are in the scene key
@(test)
lightShadowViewKeysTest :: proc(t: ^testing.T) {
    s: TestStorage
    scene: Scene
    testScene(&scene, &s)
    SceneAppend(&scene, .CUBE, InstanceBox(AXES, {6, 0, 0}, {1, 0, 0, 1}, {}))
    frame: Frame
    testing.expect(t, FrameLightAdd(&frame, Light{position = {0, 0, 0}, range = 20, color = {1, 1, 1}, shadow = true}))
    shadows: LightShadows = LightShadowFit(frame)
    testing.expect_value(t, shadows.count, 6)
    scene_key: u64 = LightShadowSceneKey(&scene)
    testing.expect_value(t, LightShadowKey(&scene, shadows, 3), LightShadowKeyOf(scene_key, shadows, 3))
    opaque, _ := SceneInstances(&scene, .CUBE)
    opaque[0].row1.w += 0.5
    testing.expect(t, LightShadowSceneKey(&scene) != scene_key)
    before, after: [LIGHT_SHADOW_VIEWS_MAX]u64
    c: [1]LightCaster = {{centre = {6, 0, 0}, radius = 1, key = 11}}
    LightShadowViewKeys(shadows, c[:], 3, &before)
    for v in 0 ..< 6 { testing.expect(t, before[v] != 0) }
    c[0].key = 12
    LightShadowViewKeys(shadows, c[:], 3, &after)
    testing.expect(t, after[0] != before[0])   // +x sees it
    testing.expect_value(t, after[1], before[1])   // -x looks away
}
