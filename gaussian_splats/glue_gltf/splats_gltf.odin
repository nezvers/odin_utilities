package splats_gltf

// Reads Gaussian splats from a glTF file with the Khronos extension KHR_gaussian_splatting (ellipse kernel). A primitive of mode POINTS holds
// one point a splat: POSITION, KHR_gaussian_splatting:ROTATION (unit quaternion x y z w), :SCALE (linear, the spread along the local axes),
// :OPACITY (0 to 1, already through the sigmoid), :SH_DEGREE_0_COEF_0 (colour, `0.5 + SH_C0 * dc`) and the optional SH_DEGREE_l_COEF_k of
// the higher bands. The node transforms of the scene are applied to positions and axes.
//
// This is a glue package: the library `splats` stays free of the glTF parser (`rendering/gltf/glTF2`, which the caller runs: `gltf2.parse`).
// Nothing here allocates: the caller counts (`GltfSplatsCount`), gives the output slices, and keeps the parsed `Data` alive meanwhile.
//
// The frame is glTF's (right, up, BACK), ours is right, up, forward: mirror z after the decode (`splats.SplatsFlipZ`, `splats.ShFrameFlipZ`), as
// for SPZ.
//
// Limits: kernel "ellipse" only (a primitive with another kernel makes the read fail, as the extension asks of a reader that does not know it);
// colour spaces srgb_rec709_display and lin_rec709_display; accessors need a buffer view (no sparse ones); harmonics are returned only while no
// node transform shears them and as many bands as every primitive has (nodes that turn splats differently get their coefficients turned into the
// scene's directions, `ShRotationMake`; one common turn goes to the caller's `ShFrame`); the draw order
// of several primitives is the order of the walk, not sorted by node.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:encoding/json"
import splats ".."
import models3d "../../rendering/gltf"
import gltf2 "../../rendering/gltf/glTF2"

@(private = "file")
Mat4 :: matrix[4, 4]f32
@(private = "file")
Mat3 :: matrix[3, 3]f32
@(private = "file")
ShMatrix :: splats.ShMatrix
EXTENSION :: "KHR_gaussian_splatting"
SH_C0 :: 0.28209479177387814
@(private = "file")
MAX_DEPTH :: 64

@(private = "file")
Sink :: struct {
    data:       ^gltf2.Data,
    out:        []splats.Splat, // nil while counting
    sh:         []f16,
    sh_degree:  int, // what `sh` is written with
    written:    int,
    wanted:     int, // splats met, also when `out` is full
    rotated:    bool, // the primitives were turned differently (or sheared): no single frame for the harmonics
    sheared:    bool, // a node matrix is no rotation times a scale: nothing to turn the harmonics by
    bake:       bool, // turn each primitive's coefficients by its own rotation (set by the decode when the turns differ)
    have_rotation: bool,
    rotation:   Mat3, // the rotation every splat primitive got from its nodes
    failed:     bool,
}

// Whether a primitive is a splat primitive this reader can read; `known` false is a kernel or colour space it does not know.
@(private = "file")
primitiveInfo :: proc(primitive: gltf2.Mesh_Primitive) -> (is_splats, known, linear: bool) {
    object, has_object := primitive.extensions.(json.Object)
    if !has_object { return }
    extension, has := object[EXTENSION]
    if !has { return }
    is_splats = true
    fields, has_fields := extension.(json.Object)
    if !has_fields { return}
    kernel, _ := fields["kernel"].(json.String)
    space, _ := fields["colorSpace"].(json.String)
    known = primitive.mode == .Points && kernel == "ellipse" && (space == "srgb_rec709_display" || space == "lin_rec709_display")
    linear = space == "lin_rec709_display"
    return
}

@(private = "file")
attributeName :: proc(buffer: []u8, band, k: int) -> string {
    return fmt.bprintf(buffer, "KHR_gaussian_splatting:SH_DEGREE_%d_COEF_%d", band, k)
}

@(private = "file")
coefficientsInBand :: proc(band: int) -> int {
    return 2 * band + 1
}

// The highest band (0 to 3) whose attributes the primitive all has.
@(private = "file")
primitiveShDegree :: proc(primitive: gltf2.Mesh_Primitive) -> int {
    buffer: [96]u8
    degree: int
    for band in 1 ..= 3 {
        for k in 0 ..< coefficientsInBand(band) {
            if attributeName(buffer[:], band, k) not_in primitive.attributes { return degree }
        }
        degree = band
    }
    return degree
}

@(private = "file")
nodeLocal :: proc(node: gltf2.Node) -> Mat4 {
    if node.mat != gltf2.Matrix4(1) {
        return Mat4(node.mat)
    }
    translation: [3]f32 = {f32(node.translation.x), f32(node.translation.y), f32(node.translation.z)}
    scale: [3]f32 = {f32(node.scale.x), f32(node.scale.y), f32(node.scale.z)}
    rotation: quaternion128 = quaternion(x = f32(node.rotation.x), y = f32(node.rotation.y), z = f32(node.rotation.z), w = f32(node.rotation.w))
    return linalg.matrix4_translate(translation) * linalg.matrix4_from_quaternion(rotation) * linalg.matrix4_scale(scale)
}

// The rotation of the 3x3 part when its columns are orthogonal (a scale along them is allowed), else not ok.
@(private = "file")
rotationOf :: proc(m: Mat4) -> (r: Mat3, ok: bool) {
    columns: [3][3]f32
    for j in 0 ..< 3 {
        columns[j] = {m[0, j], m[1, j], m[2, j]}
        length: f32 = linalg.length(columns[j])
        if length <= 1e-12 { return }
        columns[j] /= length
    }
    if abs(linalg.dot(columns[0], columns[1])) > 1e-4 || abs(linalg.dot(columns[0], columns[2])) > 1e-4 || abs(linalg.dot(columns[1], columns[2])) > 1e-4 { return }
    for j in 0 ..< 3 {
        for i in 0 ..< 3 {
            r[i, j] = columns[j][i]
        }
    }
    return r, true
}

@(private = "file")
walk :: proc(sink: ^Sink, node_index: int, parent: Mat4, depth: int) {
    data: ^gltf2.Data = sink.data
    if node_index < 0 || node_index >= len(data.nodes) || depth > MAX_DEPTH { return }
    node: gltf2.Node = data.nodes[node_index]
    world: Mat4 = parent * nodeLocal(node)
    if mesh_index, has_mesh := node.mesh.?; has_mesh && int(mesh_index) < len(data.meshes) {
        for primitive in data.meshes[mesh_index].primitives {
            readPrimitive(sink, primitive, world)
        }
    }
    for child in node.children {
        walk(sink, int(child), world, depth + 1)
    }
}

@(private = "file")
readPrimitive :: proc(sink: ^Sink, primitive: gltf2.Mesh_Primitive, world: Mat4) {
    is_splats, known, linear := primitiveInfo(primitive)
    if !is_splats { return }
    if !known {
        sink.failed = true
        return
    }
    data: ^gltf2.Data = sink.data
    positions, has_position := models3d.AccessorViewMake(data, int(primitive.attributes["POSITION"] or_else max(u32)))
    rotations, has_rotation := models3d.AccessorViewMake(data, int(primitive.attributes["KHR_gaussian_splatting:ROTATION"] or_else max(u32)))
    scales, has_scale := models3d.AccessorViewMake(data, int(primitive.attributes["KHR_gaussian_splatting:SCALE"] or_else max(u32)))
    opacities, has_opacity := models3d.AccessorViewMake(data, int(primitive.attributes["KHR_gaussian_splatting:OPACITY"] or_else max(u32)))
    colors, has_color := models3d.AccessorViewMake(data, int(primitive.attributes["KHR_gaussian_splatting:SH_DEGREE_0_COEF_0"] or_else max(u32)))
    if !(has_position && has_rotation && has_scale && has_opacity && has_color) || positions.components != 3 || rotations.components != 4 || scales.components != 3 || colors.components != 3 {
        sink.failed = true
        return
    }
    count: int = min(positions.count, rotations.count, scales.count, opacities.count, colors.count)
    first: int = sink.wanted
    sink.wanted += count
    rotation, is_rotation := rotationOf(world)
    if !is_rotation {
        sink.rotated, sink.sheared = true, true
    } else if !sink.have_rotation {
        sink.rotation, sink.have_rotation = rotation, true
    } else {
        for i in 0 ..< 3 {
            for j in 0 ..< 3 {
                if abs(rotation[i, j] - sink.rotation[i, j]) > 1e-4 { sink.rotated = true }
            }
        }
    }
    if sink.out == nil { return }

    // The bands this call writes: all of them or none, `sink.sh_degree` was fixed by the caller from every primitive.
    per: int = splats.ShPerSplat(sink.sh_degree)
    band_views: [15]models3d.AccessorView
    band_count: int
    buffer: [96]u8
    if per > 0 && len(sink.sh) >= (first + count) * per {
        ok: bool = true
        for band in 1 ..= sink.sh_degree {
            for k in 0 ..< coefficientsInBand(band) {
                index: u32 = primitive.attributes[attributeName(buffer[:], band, k)] or_else max(u32)
                band_views[band_count], ok = models3d.AccessorViewMake(data, int(index))
                if !ok { sink.failed = true; return }
                band_count += 1
            }
        }
    } else {
        per = 0
    }

    // turned differently from the first primitive: read in the scene's own directions, so the frame stays the caller's
    turn: ShMatrix
    if sink.bake && per > 0 { turn = splats.ShRotationMake(rotation, sink.sh_degree) }
    a: Mat3 = Mat3{
        world[0, 0], world[0, 1], world[0, 2],
        world[1, 0], world[1, 1], world[1, 2],
        world[2, 0], world[2, 1], world[2, 2],
    }
    for i in 0 ..< count {
        if first + i >= len(sink.out) { break }
        p, r, s, c: [4]f32
        models3d.AccessorViewReadFloats(&positions, i, p[:3])
        models3d.AccessorViewReadFloats(&rotations, i, r[:])
        models3d.AccessorViewReadFloats(&scales, i, s[:3])
        o: [1]f32
        models3d.AccessorViewReadFloats(&opacities, i, o[:])
        models3d.AccessorViewReadFloats(&colors, i, c[:3])

        rgb: [3]u8
        for j in 0 ..< 3 {
            value: f32 = math.clamp(c[j] * SH_C0 + 0.5, 0, 1)
            // `Splat.color` holds the display value, like `PlyDecode`
            if linear { value = value <= 0.0031308 ? value * 12.92 : 1.055 * math.pow(value, 1.0 / 2.4) - 0.055 }
            rgb[j] = u8(math.round(value * 255))
        }
        alpha: u8 = u8(math.round(math.clamp(o[0], 0, 1) * 255))
        // SplatMake takes the quaternion as w x y z
        splat: splats.Splat = splats.SplatMake(p[:3], s[:3], {rgb.r, rgb.g, rgb.b, alpha}, {r[3], r[0], r[1], r[2]})
        position: [3]f32 = a * [3]f32{p[0], p[1], p[2]} + [3]f32{world[0, 3], world[1, 3], world[2, 3]}
        splat.position = position
        for j in 0 ..< 3 {
            splat.axes[j] = a * splat.axes[j]
        }
        splats.SplatSetNormal(&splat)
        splat.id = u32(first + i)
        sink.out[first + i] = splat

        if per > 0 {
            // channel after channel, each with the coefficients of band 1, 2, 3 in order (the order of the .ply)
            dimension: int = per / 3
            channels: [3][15]f32
            for k in 0 ..< band_count {
                coefficient: [3]f32
                models3d.AccessorViewReadFloats(&band_views[k], i, coefficient[:])
                for channel in 0 ..< 3 { channels[channel][k] = coefficient[channel] }
            }
            for channel in 0 ..< 3 {
                if sink.bake { splats.ShRotateChannel(&turn, channels[channel][:], sink.sh_degree) }
                for k in 0 ..< band_count {
                    sink.sh[(first + i) * per + channel * dimension + k] = f16(channels[channel][k])
                }
            }
        }
    }
    sink.written = min(sink.wanted, len(sink.out))
}

@(private = "file")
roots :: proc(sink: ^Sink) {
    data: ^gltf2.Data = sink.data
    identity: Mat4 = Mat4(1)
    scene_index: int = int(data.scene.? or_else 0)
    if scene_index < len(data.scenes) {
        for node in data.scenes[scene_index].nodes {
            walk(sink, int(node), identity, 0)
        }
        return
    }
    // no scene: every node nobody lists as a child
    for i in 0 ..< len(data.nodes) {
        is_child: bool
        for other in data.nodes {
            for child in other.children {
                if int(child) == i { is_child = true }
            }
        }
        if !is_child { walk(sink, i, identity, 0) }
    }
}

// How many splats the scene holds (and whether the file can be read: false for a splat primitive with another kernel or colour space, or
// one that lacks an attribute).
GltfSplatsCount :: proc(data: ^gltf2.Data) -> (count: int, ok: bool) {
    sink: Sink = {data = data}
    roots(&sink)
    return sink.wanted, !sink.failed
}

// The rotation that the nodes gave the splats (all of them the same one: identity for an unrotated scene), for the harmonics: call
// `splats.ShFrameRotate(&frame, rotation)` after the decode, as after `SplatsRotate`. Identity when nodes turn splats differently (the decode turns the
// coefficients itself then), not ok when a node shears them.
GltfSplatsRotation :: proc(data: ^gltf2.Data) -> (rotation: matrix[3, 3]f32, ok: bool) {
    sink: Sink = {data = data}
    roots(&sink)
    if sink.failed || sink.sheared { return }
    // turned differently: the decode baked every turn into the coefficients, nothing is left for the frame
    if sink.rotated || !sink.have_rotation { return Mat3(1), true }
    return sink.rotation, true
}

// The bands (0 to 3) that `GltfSplatsDecode` can write: the ones every splat primitive carries, 0 when a node shears the splats.
GltfSplatsShDegree :: proc(data: ^gltf2.Data) -> int {
    sink: Sink = {data = data}
    roots(&sink)
    if sink.sheared || sink.failed { return 0 }
    degree: int = 3
    found: bool
    for mesh in data.meshes {
        for primitive in mesh.primitives {
            if is_splats, _, _ := primitiveInfo(primitive); is_splats {
                found = true
                degree = min(degree, primitiveShDegree(primitive))
            }
        }
    }
    return degree if found else 0
}

// Decodes the scene into `out` (`GltfSplatsCount` long; `id` = place in the file) and, when `sh` is given, the harmonics of `degree` bands in
// the layout of `sh.odin` (`sh` is `ShPerSplat(degree) * count` long; `degree` comes from `GltfSplatsShDegree`, 0 writes none). The frame is
// glTF's: mirror z afterwards. Returns the splats written.
GltfSplatsDecode :: proc(data: ^gltf2.Data, out: []splats.Splat, sh: []f16 = nil, degree: int = 0) -> (n: int, ok: bool) {
    if len(out) == 0 { return 0, true }
    sink: Sink = {data = data, out = out, sh = sh, sh_degree = degree if len(sh) > 0 else 0}
    if sink.sh_degree > 0 {
        // a first walk tells whether the turns differ, before any primitive is written
        probe: Sink = {data = data}
        roots(&probe)
        sink.bake = probe.rotated && !probe.sheared
    }
    roots(&sink)
    return sink.written, !sink.failed && sink.written == sink.wanted
}
