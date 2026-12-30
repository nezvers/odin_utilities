#+build !js
package splats_gltf

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import splats ".."
import gltf2 "../../rendering/gltf/glTF2"

// A GLB of two splats made in memory: attributes in separate views, `node` is the JSON of the node holding the mesh, `extension` the object
// of the extension on the primitive.
@(private = "file")
makeGlb :: proc(node, extension: string, allocator := context.allocator) -> []u8 {
    bin: [dynamic]u8
    bin.allocator = allocator
    views: strings.Builder
    strings.builder_init(&views, allocator)
    accessors: strings.Builder
    strings.builder_init(&accessors, allocator)
    attributes: strings.Builder
    strings.builder_init(&attributes, allocator)

    add :: proc(bin: ^[dynamic]u8, views, accessors, attributes: ^strings.Builder, index: int, name, kind: string, values: []f32, components: int) {
        start: int = len(bin)
        append(bin, ..mem.slice_to_bytes(values))
        if index > 0 {
            strings.write_string(views, ",")
            strings.write_string(accessors, ",")
            strings.write_string(attributes, ",")
        }
        fmt.sbprintf(views, `{{"buffer":0,"byteOffset":%d,"byteLength":%d}}`, start, len(values) * 4)
        fmt.sbprintf(accessors, `{{"bufferView":%d,"componentType":5126,"count":2,"type":"%s"}}`, index, kind)
        fmt.sbprintf(attributes, `"%s":%d`, name, index)
    }
    // splat 0 at (1, 2, 3) round with the scales .1 .2 .3, splat 1 at (-1, 0, 0) turned 90 degrees about z
    add(&bin, &views, &accessors, &attributes, 0, "POSITION", "VEC3", {1, 2, 3, -1, 0, 0}, 3)
    add(&bin, &views, &accessors, &attributes, 1, "KHR_gaussian_splatting:ROTATION", "VEC4", {0, 0, 0, 1, 0, 0, 0.70710678, 0.70710678}, 4)
    add(&bin, &views, &accessors, &attributes, 2, "KHR_gaussian_splatting:SCALE", "VEC3", {0.1, 0.2, 0.3, 1, 1, 1}, 3)
    add(&bin, &views, &accessors, &attributes, 3, "KHR_gaussian_splatting:OPACITY", "SCALAR", {0.5, 1}, 1)
    add(&bin, &views, &accessors, &attributes, 4, "KHR_gaussian_splatting:SH_DEGREE_0_COEF_0", "VEC3", {0, 1, -1, 0, 0, 0}, 3)
    for k in 0 ..< 3 {
        // splat i, coefficient k, channel c holds 100 i + 10 k + c
        values: [6]f32
        for i in 0 ..< 2 { for c in 0 ..< 3 { values[i * 3 + c] = f32(100 * i + 10 * k + c) } }
        add(&bin, &views, &accessors, &attributes, 5 + k, fmt.tprintf("KHR_gaussian_splatting:SH_DEGREE_1_COEF_%d", k), "VEC3", values[:], 3)
    }
    json_text: string = fmt.aprintf(
        `{{"asset":{{"version":"2.0"}},"extensionsUsed":["KHR_gaussian_splatting"],"scene":0,"scenes":[{{"nodes":[0]}}],"nodes":[%s],` +
        `"meshes":[{{"primitives":[{{"mode":0,"attributes":{{%s}},"extensions":{{"KHR_gaussian_splatting":%s}}}}]}}],` +
        `"buffers":[{{"byteLength":%d}}],"bufferViews":[%s],"accessors":[%s]}}`,
        node, strings.to_string(attributes), extension, len(bin), strings.to_string(views), strings.to_string(accessors),
        allocator = allocator,
    )
    json_bytes: [dynamic]u8
    json_bytes.allocator = allocator
    append(&json_bytes, json_text)
    for len(json_bytes) % 4 != 0 { append(&json_bytes, ' ') }
    for len(bin) % 4 != 0 { append(&bin, 0) }

    out: [dynamic]u8
    out.allocator = allocator
    put :: proc(out: ^[dynamic]u8, value: u32) {
        v: u32le = u32le(value)
        append(out, ..mem.ptr_to_bytes(&v))
    }
    put(&out, 0x46546C67)
    put(&out, 2)
    put(&out, u32(12 + 8 + len(json_bytes) + 8 + len(bin)))
    put(&out, u32(len(json_bytes)))
    put(&out, 0x4E4F534A)
    append(&out, ..json_bytes[:])
    put(&out, u32(len(bin)))
    put(&out, 0x004E4942)
    append(&out, ..bin[:])
    return out[:]
}

@(private = "file")
parseGlb :: proc(bytes: []u8, allocator: mem.Allocator) -> ^gltf2.Data {
    data, err := gltf2.parse(bytes, {is_glb = true}, allocator)
    if err != nil { return nil }
    return data
}

@(test)
gltf_splats_decode_with_node_transform_and_harmonics :: proc(t: ^testing.T) {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    allocator := virtual.arena_allocator(&arena)

    glb: []u8 = makeGlb(`{"mesh":0,"translation":[10,0,0],"scale":[2,2,2]}`, `{"kernel":"ellipse","colorSpace":"srgb_rec709_display"}`, allocator)
    data: ^gltf2.Data = parseGlb(glb, allocator)
    if !testing.expect(t, data != nil, "the file parses") { return }
    count, ok := GltfSplatsCount(data)
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    degree: int = GltfSplatsShDegree(data)
    testing.expect_value(t, degree, 1)

    out: [2]splats.Splat
    sh: [18]f16
    n, decoded := GltfSplatsDecode(data, out[:], sh[:], degree)
    testing.expect(t, decoded)
    testing.expect_value(t, n, 2)
    // the node doubles and moves the splats
    testing.expect_value(t, out[0].position, [3]f32{12, 4, 6})
    testing.expect_value(t, out[1].position, [3]f32{8, 0, 0})
    testing.expect_value(t, out[0].id, 0)
    testing.expect_value(t, out[1].id, 1)
    testing.expect(t, abs(out[0].axes[0].x - 0.2) < 1e-5 && abs(out[0].axes[1].y - 0.4) < 1e-5 && abs(out[0].axes[2].z - 0.6) < 1e-5, "axes are the scales times the node scale")
    // splat 1 is turned 90 degrees about z: its first axis points along y
    testing.expect(t, abs(out[1].axes[0].y - 2) < 1e-4 && abs(out[1].axes[0].x) < 1e-4, "the quaternion turns the axes")
    testing.expect_value(t, out[0].color.a, 128)
    testing.expect_value(t, out[1].color.a, 255)
    // dc (0, 1, -1): 0.5, 0.5 + SH_C0, 0.5 - SH_C0
    testing.expect_value(t, out[0].color.r, 128)
    testing.expect_value(t, out[0].color.g, 199)
    testing.expect_value(t, out[0].color.b, 56)
    for i in 0 ..< 2 {
        for k in 0 ..< 3 {
            for c in 0 ..< 3 {
                testing.expect_value(t, f32(sh[i * 9 + c * 3 + k]), f32(100 * i + 10 * k + c))
            }
        }
    }
}

@(test)
gltf_splats_refuse_what_they_cannot_read :: proc(t: ^testing.T) {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    allocator := virtual.arena_allocator(&arena)

    rotated: ^gltf2.Data = parseGlb(makeGlb(`{"mesh":0,"rotation":[0,0,0.70710678,0.70710678]}`, `{"kernel":"ellipse","colorSpace":"lin_rec709_display"}`, allocator), allocator)
    if !testing.expect(t, rotated != nil) { return }
    count, ok := GltfSplatsCount(rotated)
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    // a turned node keeps its harmonics: the turn goes to the frame (90 degrees about z: x becomes y)
    testing.expect_value(t, GltfSplatsShDegree(rotated), 1)
    turn, turned := GltfSplatsRotation(rotated)
    testing.expect(t, turned)
    testing.expect(t, abs(turn[1, 0] - 1) < 1e-4 && abs(turn[0, 1] + 1) < 1e-4 && abs(turn[2, 2] - 1) < 1e-4, "the rotation matrix is the node's")

    other: ^gltf2.Data = parseGlb(makeGlb(`{"mesh":0}`, `{"kernel":"sphere","colorSpace":"srgb_rec709_display"}`, allocator), allocator)
    if !testing.expect(t, other != nil) { return }
    _, ok = GltfSplatsCount(other)
    testing.expect(t, !ok, "a kernel this reader does not know is refused")
}

@(test)
nodes_that_turn_splats_differently_keep_their_harmonics :: proc(t: ^testing.T) {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    allocator := virtual.arena_allocator(&arena)

    // node 0 turns the mesh 90 degrees about z, its child turns it 60 degrees about x more: two primitives, two different world turns
    half: f32 = 0.5235987755982988 // sin(30 degrees) is 0.5, cos is 0.866
    node: string = fmt.tprintf(`{{"mesh":0,"rotation":[0,0,0.70710678,0.70710678],"children":[1]}},{{"mesh":0,"rotation":[%f,0,0,%f]}}`, math.sin(half), math.cos(half))
    data: ^gltf2.Data = parseGlb(makeGlb(node, `{"kernel":"ellipse","colorSpace":"srgb_rec709_display"}`, allocator), allocator)
    if !testing.expect(t, data != nil) { return }
    count, ok := GltfSplatsCount(data)
    testing.expect(t, ok)
    testing.expect_value(t, count, 4)
    degree: int = GltfSplatsShDegree(data)
    testing.expect_value(t, degree, 1)
    frame_turn, found := GltfSplatsRotation(data)
    testing.expect(t, found && frame_turn == splats.ShFrameMake(), "the turns are baked in: the frame is the identity")

    out: [4]splats.Splat
    sh: [36]f16
    n, decoded := GltfSplatsDecode(data, out[:], sh[:], degree)
    testing.expect(t, decoded)
    testing.expect_value(t, n, 4)

    // splats 0 and 1 are turned by rz, splats 2 and 3 by rz * rx. The file's numbers are large (100 i + 10 k + c), so they are compared as numbers
    // against the matrix of `ShRotationMake` for that turn (that the matrix reads the turned directions is tested in sh_test.odin)
    rz: matrix[3, 3]f32 = linalg.matrix3_from_quaternion(linalg.quaternion_angle_axis_f32(linalg.PI / 2, {0, 0, 1}))
    rx: matrix[3, 3]f32 = linalg.matrix3_from_quaternion(linalg.quaternion_angle_axis_f32(linalg.PI / 3, {1, 0, 0}))
    turns: [2]matrix[3, 3]f32 = {rz, rz * rx}
    worst: f32
    differs: bool
    for i in 0 ..< 4 {
        m: splats.ShMatrix = splats.ShRotationMake(turns[i / 2], 1)
        for c in 0 ..< 3 {
            numbers: [3]f32
            for k in 0 ..< 3 { numbers[k] = f32(100 * (i % 2) + 10 * k + c) }
            plain: [3]f32 = numbers
            splats.ShRotateChannel(&m, numbers[:], 1)
            for k in 0 ..< 3 {
                worst = max(worst, abs(numbers[k] - f32(sh[i * 9 + c * 3 + k])))
                if abs(plain[k] - numbers[k]) > 1 { differs = true }
            }
        }
    }
    testing.expect(t, worst < 0.25, "each primitive's coefficients are turned by its own world rotation")
    testing.expect(t, differs, "the turn changed the numbers")
}

@(test)
real_gltf_splats_decode :: proc(t: ^testing.T) {
    path :: #directory + "../../assets/gaussian_splats/khr_lego/lego.gltf"
    if !os.exists(path) {
        fmt.println("SKIPPED: assets/gaussian_splats/khr_lego/lego.gltf is not there (git ignored, see AGENTS.md)")
        return
    }
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    allocator := virtual.arena_allocator(&arena)
    data, err := gltf2.load_from_file(path)
    defer if data != nil { gltf2.unload(data) }
    if !testing.expect(t, err == nil, "the file parses") { return }
    count, ok := GltfSplatsCount(data)
    testing.expect(t, ok)
    testing.expect_value(t, count, 242002)
    testing.expect_value(t, GltfSplatsShDegree(data), 3)
    // the node is turned 45 degrees about y
    turn, turned := GltfSplatsRotation(data)
    testing.expect(t, turned)
    testing.expect(t, abs(turn[0, 0] - 0.70710678) < 1e-4 && abs(turn[0, 2] - 0.70710678) < 1e-4, "the node rotation")
    out: []splats.Splat = make([]splats.Splat, count, allocator)
    sh: []f16 = make([]f16, count * splats.ShPerSplat(3), allocator)
    n, decoded := GltfSplatsDecode(data, out, sh, 3)
    testing.expect(t, decoded)
    testing.expect_value(t, n, count)
    visible: int
    for s in out { if s.color.a > 10 { visible += 1 } }
    testing.expect(t, visible > count / 2, "most splats are not transparent")
}
