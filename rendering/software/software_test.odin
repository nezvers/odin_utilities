#+build !js
package render_software

import "core:testing"
import rcam "../camera"
import rmesh "../mesh"
import rtex "../texture"

// the box of the vertices (the tests need no mesh library)
meshBounds :: proc(vertices: []rmesh.Vertex) -> (lo: Vec3, hi: Vec3) {
    lo, hi = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
    for v in vertices {
        lo = {min(lo.x, v.position.x), min(lo.y, v.position.y), min(lo.z, v.position.z)}
        hi = {max(hi.x, v.position.x), max(hi.y, v.position.y), max(hi.z, v.position.z)}
    }
    return
}

@(test)
RenderQuadTest :: proc(t: ^testing.T) {
    vertices: [4]rmesh.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}},
        {position = {-1, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = rcam.CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := meshBounds(vertices[:])
    rcam.CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    Render(&target, camera, {smooth = true}, vertices[:], indices[:], scratch[:])
    // the centre is the quad (not the background), the corner is the background
    centre: int = (32 * 64 + 32) * 4
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "the quad covers the centre")
    testing.expect_value(t, [4]u8{pixels[0], pixels[1], pixels[2], pixels[3]}, BACKGROUND)
    testing.expect(t, depth[32 * 64 + 32] > 0 && depth[32 * 64 + 32] < max(f32))

    // a camera that looks from behind shows the same quad lit from the other side (two sided)
    camera.yaw = 3.14159
    Render(&target, camera, {smooth = false, wireframe = true}, vertices[:], indices[:], scratch[:])
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "visible from behind")
}

@(test)
RenderPartsTest :: proc(t: ^testing.T) {
    // two triangles side by side, one red and one blue
    vertices: [6]rmesh.Vertex = {
        {position = {-2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, 1, 0}, normal = {0, 0, 1}},
        {position = {0.2, -1, 0}, normal = {0, 0, 1}}, {position = {2, -1, 0}, normal = {0, 0, 1}}, {position = {2, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 3, 4, 5}
    parts: [2]rmesh.Part = {{index_offset = 0, index_count = 3, color = {1, 0, 0, 1}}, {index_offset = 3, index_count = 3, color = {0, 0, 1, 1}}}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = rcam.CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := meshBounds(vertices[:])
    rcam.CameraFrame(&camera, lo, hi)
    scratch: [6]Projected
    RenderParts(&target, camera, {smooth = true}, vertices[:], indices[:], parts[:], scratch[:])
    // a pixel inside each triangle: the left one is red, the right one blue
    left: int = (44 * 64 + 12) * 4
    right: int = (44 * 64 + 52) * 4
    testing.expect(t, pixels[left] > pixels[left + 2], "the first part is red")
    testing.expect(t, pixels[right + 2] > pixels[right], "the second part is blue")
}

@(test)
TexturedRenderTest :: proc(t: ^testing.T) {
    // a quad whose texture is red on the left half and blue on the right half
    vertices: [4]rmesh.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}}, {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}}, {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [1]rmesh.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}, image = 1}}
    texels: [8 * 4]u8
    for i in 0 ..< 8 { texels[i * 4], texels[i * 4 + 2], texels[i * 4 + 3] = (255 if i < 4 else 0), (0 if i < 4 else 255), 255 }
    textures: [1]rtex.Texture = {{width = 8, height = 1, pixels = texels[:]}}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = rcam.CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := meshBounds(vertices[:])
    rcam.CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    RenderParts(&target, camera, {}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    left: int = (32 * 64 + 24) * 4
    right: int = (32 * 64 + 40) * 4
    testing.expect(t, pixels[left] > 60 && pixels[left + 2] == 0, "the left half is red")
    testing.expect(t, pixels[right + 2] > 60 && pixels[right] == 0, "the right half is blue")
}

@(test)
NormalMapTest :: proc(t: ^testing.T) {
    // a flat quad facing the camera; its normal map tilts the normal toward the light (the light comes from the left) on the left half and away on the right half
    vertices: [4]rmesh.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}}, {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}}, {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    texels: [8 * 4]u8
    for i in 0 ..< 8 {
        // x = -0.7 on the left (r = 38), +0.7 on the right (r = 217), y = 0, z = 0.71 (b = 218)
        texels[i * 4], texels[i * 4 + 1], texels[i * 4 + 2], texels[i * 4 + 3] = (38 if i < 4 else 217), 128, 218, 255
    }
    textures: [1]rtex.Texture = {{width = 8, height = 1, pixels = texels[:]}}
    parts: [1]rmesh.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}}}
    parts[0].maps[.Normal] = 1
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = rcam.CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := meshBounds(vertices[:])
    rcam.CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    left: int = (32 * 64 + 24) * 4
    right: int = (32 * 64 + 40) * 4

    RenderParts(&target, camera, {smooth = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    flat_left, flat_right := pixels[left], pixels[right]
    testing.expect_value(t, flat_left, flat_right)

    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    testing.expect(t, pixels[left] > pixels[right] + 20, "the half tilted toward the light is brighter")

    // the same with the frames of the vertices added up
    tangents: [4][2]Vec3
    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:], tangents[:])
    testing.expect(t, pixels[left] > pixels[right] + 20, "also with the frames of the vertices")
    testing.expect(t, tangents[0][0].x > 0 && abs(tangents[0][1].y) > 0, "a frame was made for the vertex")
}

@(test)
BendNormalTest :: proc(t: ^testing.T) {
    n: Vec3 = {0, 0, 1}
    // a flat texel (0.5, 0.5, 1) leaves the normal as it is
    flat := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {127.5, 127.5, 255}, 1)
    testing.expect(t, abs(flat.z - 1) < 1e-3)
    // green up bends toward the bitangent, red toward the tangent
    up := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {127.5, 255, 127.5}, 1)
    testing.expect(t, up.y > 0.9)
    right := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {255, 127.5, 127.5}, 1)
    testing.expect(t, right.x > 0.9)
    // a mirrored bitangent keeps the side that the uvs give
    mirrored := bendNormal(n, {1, 0, 0}, {0, -1, 0}, {127.5, 255, 127.5}, 1)
    testing.expect(t, mirrored.y < -0.9)
}

@(test)
NearClipTest :: proc(t: ^testing.T) {
    // a floor much bigger than the view, seen from just above it: its far corners are behind the eye, and it still fills the lower half of the picture
    vertices: [4]rmesh.Vertex = {
        {position = {-100, 0, -100}, normal = {0, 1, 0}},
        {position = {-100, 0, 100}, normal = {0, 1, 0}},
        {position = {100, 0, 100}, normal = {0, 1, 0}},
        {position = {100, 0, -100}, normal = {0, 1, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = {target = {0, 1, 0}, yaw = 0.3, pitch = 0.15, distance = 2, fov = 1.0}
    scratch: [4]Projected
    Render(&target, camera, {smooth = true}, vertices[:], indices[:], scratch[:])
    bottom: int = (60 * 64 + 32) * 4
    testing.expect(t, pixels[bottom] != BACKGROUND.r || pixels[bottom + 1] != BACKGROUND.g, "the floor is drawn although corners are behind the eye")
    // the depth in front of the lens is real (not the near cut value everywhere)
    testing.expect(t, depth[60 * 64 + 32] < max(f32))
}

@(test)
NearClipFramesTest :: proc(t: ^testing.T) {
    // a floor with a normal map that is much bigger than the view, so its triangles are cut at the near plane: the cut corners get interpolated frames. A map that tilts the
    // normal lights the floor differently than a flat map does, which a zero frame at a cut corner would not (a big triangle averages a map with two halves away)
    vertices: [4]rmesh.Vertex = {
        {position = {-100, 0, -100}, normal = {0, 1, 0}, uv = {0, 0}}, {position = {-100, 0, 100}, normal = {0, 1, 0}, uv = {0, 1}},
        {position = {100, 0, 100}, normal = {0, 1, 0}, uv = {1, 1}}, {position = {100, 0, -100}, normal = {0, 1, 0}, uv = {1, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    texels: [8 * 4]u8
    for i in 0 ..< 8 {
        texels[i * 4], texels[i * 4 + 1], texels[i * 4 + 2], texels[i * 4 + 3] = 217, 128, 218, 255
    }
    textures: [1]rtex.Texture = {{width = 8, height = 1, pixels = texels[:]}}
    parts: [1]rmesh.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}}}
    parts[0].maps[.Normal] = 1
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: rcam.Camera = {yaw = 0, pitch = 0.4, distance = 1, fov = 1.0}
    scratch: [4]Projected
    tangents: [4][2]Vec3
    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:], tangents[:])
    at: int = (60 * 64 + 32) * 4
    testing.expect(t, pixels[at] != BACKGROUND.r, "the floor is drawn")
    tilted: u8 = pixels[at]
    for i in 0 ..< 8 { texels[i * 4] = 128 }
    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:], tangents[:])
    testing.expect(t, abs(int(tilted) - int(pixels[at])) > 20, "the tilted map lights the floor differently than the flat one")
}

@(test)
PerspectiveUvTest :: proc(t: ^testing.T) {
    // the middle of the screen between a corner at depth 1 and one at depth 3 is a quarter of the way along the surface, not half
    va: rmesh.Vertex = {uv = {0, 0}}
    vb: rmesh.Vertex = {uv = {1, 0}}
    vc: rmesh.Vertex = {uv = {0, 1}}
    a: Projected = {x = 0, y = 0, z = 1}
    b: Projected = {x = 10, y = 0, z = 3}
    c: Projected = {x = 0, y = 10, z = 1}
    uv := uvAt(va, vb, vc, a, b, c, 1.0 / 100, 5, 0)
    testing.expect(t, abs(uv.x - 0.25) < 1e-4 && abs(uv.y) < 1e-4)
}

// A floor of 4 x 4 and a square of 1 x 1 floating 1 above its middle, the sun straight above: the floor is dark under the square and lit beside it, the square
// itself is lit (no self shadow from the bias and the normal offset), and the picture with the map is darker only where the square hides the sun
@(test)
ShadowTest :: proc(t: ^testing.T) {
    up: Vec3 = {0, 1, 0}
    vertices: [8]rmesh.Vertex = {
        {position = {-2, 0, -2}, normal = up}, {position = {2, 0, -2}, normal = up}, {position = {2, 0, 2}, normal = up}, {position = {-2, 0, 2}, normal = up},
        {position = {-0.5, 1, -0.5}, normal = up}, {position = {0.5, 1, -0.5}, normal = up}, {position = {0.5, 1, 0.5}, normal = up}, {position = {-0.5, 1, 0.5}, normal = up},
    }
    indices: [12]u32 = {0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7}
    shadow: ShadowMap = {size = 256, depth = make([]f32, 256 * 256)}
    defer delete(shadow.depth)
    sun: Vec3 = {0, 1, 0}
    ShadowMapRender(&shadow, sun, vertices[:], indices[:])
    testing.expect(t, ShadowLight(&shadow, {0, 0, 0}, up, 1) < 0.01, "the floor under the square is in shadow")
    testing.expect(t, ShadowLight(&shadow, {1.5, 0, 1.5}, up, 1) > 0.99, "the floor beside it is lit")
    testing.expect(t, ShadowLight(&shadow, {0, 1, 0}, up, 1) > 0.99, "the square is not shadowed by itself")
    testing.expect(t, ShadowLight(&shadow, {0.2, 1, -0.3}, up, 1) > 0.99)
    // across the shadow's edge the filtered compare gives a share between 0 and 1
    edge: f32 = ShadowLight(&shadow, {0.5 + shadow.texel * 0.25, 0, 0}, up, 1)
    testing.expect(t, edge > 0.05 && edge < 0.95, "the edge is filtered")
    testing.expect_value(t, ShadowLight(&shadow, {0, 0, 0}, -up, -1), 1)

    pixels, plain_pixels: [96 * 96 * 4]u8
    depth: [96 * 96]f32
    camera: rcam.Camera = {target = {0, 0.3, 0}, yaw = 0.5, pitch = 0.9, distance = 7, fov = 0.8}
    scratch: [8]Projected
    plain: Target = {width = 96, height = 96, pixels = plain_pixels[:], depth = depth[:]}
    RenderParts(&plain, camera, {smooth = true, light = sun}, vertices[:], indices[:], nil, scratch[:])
    target: Target = {width = 96, height = 96, pixels = pixels[:], depth = depth[:]}
    RenderParts(&target, camera, {smooth = true, light = sun}, vertices[:], indices[:], nil, scratch[:], shadow = &shadow)
    darker, lighter: int
    for i in 0 ..< 96 * 96 {
        if int(pixels[i * 4]) < int(plain_pixels[i * 4]) - 40 { darker += 1 }
        if pixels[i * 4] > plain_pixels[i * 4] { lighter += 1 }
    }
    testing.expect(t, darker > 100, "the shadow shows in the picture")
    testing.expect_value(t, lighter, 0)
}
