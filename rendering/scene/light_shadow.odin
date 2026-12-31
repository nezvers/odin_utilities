package render_scene

// Shadows from a few point and spot lights. A light with `Light.shadow` set asks for them; the frame gives them to the nearest ones within a
// budget of LIGHT_SHADOW_VIEWS_MAX depth views (a spot takes one perspective view along its axis, a point light six, one for each face of
// a cube), each LIGHT_SHADOW_SIZE texels square in one depth map of LIGHT_SHADOW_COLUMNS views a row (the sun keeps its own map). The
// views, their matrices and which light owns which go into the lights row of the sky atlas after the lights themselves, so the shaders
// read them with the same texel fetches:
//   LIGHT_SHADOW_TEXEL0 + 4 v .. + 3   view v: the rows of its world to clip matrix
//   LIGHT_SHADOW_INDEX0 + l / 4        four lights a texel (xyzw by l % 4): the light's first view + 1, 0 for none
// A point light's faces follow each other in the order +x -x +y -y +z -z (`LIGHT_FACE_AXES`); the shader takes the face of the largest
// axis of the light to the pixel. Drawing the views and reading them is the drawers' (TODO.md).

import "core:math"

LIGHT_SHADOW_VIEWS_MAX :: 8
LIGHT_SHADOW_SIZE :: 1024
LIGHT_SHADOW_COLUMNS :: 4
LIGHT_SHADOW_NEAR :: 0.05
LIGHT_SHADOW_CUBE_FOV :: 91.0 * math.PI / 180   // a little over a right angle, so the filter at a face's edge finds depth in the next one
LIGHT_SHADOW_TEXEL0 :: LIGHTS_TEXELS
LIGHT_SHADOW_INDEX0 :: LIGHT_SHADOW_TEXEL0 + 4 * LIGHT_SHADOW_VIEWS_MAX
LIGHT_SHADOW_TEXELS :: 4 * LIGHT_SHADOW_VIEWS_MAX + LIGHTS_MAX / 4
#assert(LIGHT_SHADOW_TEXEL0 + LIGHT_SHADOW_TEXELS <= SKY_WIDTH)

LIGHT_FACE_AXES :: [6]Vec3{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}}

// A fingerprint of what the views show: each view's matrix, axis and angle, every opaque instance of the scene and `extra` (the caller's own
// casters, such as models). Equal keys mean the views would come out the same, so a drawer keeps last frame's depth; never 0 (0 means none).
LightShadowKey :: proc(scene: ^Scene, s: LightShadows, extra: u64) -> u64 {
    h: u64 = 0xcbf29ce484222325
    mix :: proc "contextless" (h: u64, word: u64) -> u64 {
        x: u64 = (h ~ word) * 0x100000001b3
        return x ~ (x >> 29)
    }
    for v in 0 ..< s.count {
        view: LightShadowView = s.views[v]
        words: [^]u64 = cast([^]u64)&view
        for i in 0 ..< size_of(LightShadowView) / 8 { h = mix(h, words[i]) }
    }
    for kind in Kind {
        opaque, _ := SceneInstances(scene, kind)
        h = mix(h, u64(len(opaque)))
        words: [^]u64 = cast([^]u64)raw_data(opaque)
        for i in 0 ..< len(opaque) * size_of(Instance) / 8 { h = mix(h, words[i]) }
    }
    h = mix(h, extra)
    return h if h != 0 else 1
}

LightShadowView :: struct {
    clip:  matrix[4, 4]f32,   // world to clip (OpenGL depth range)
    light: int,
    face:  int,               // 0 for a spot
    axis:  Vec3,              // the way the view looks
    fov:   f32,               // its full angle (radians)
}

LightShadows :: struct {
    views:     [LIGHT_SHADOW_VIEWS_MAX]LightShadowView,
    count:     int,
    first:     [LIGHTS_MAX]int,   // a light's first view, -1 without
}

// A perspective view from `eye` along `axis` with the full angle `fov` (radians) out to `far`
LightViewMatrix :: proc "contextless" (eye, axis: Vec3, fov, far: f32) -> matrix[4, 4]f32 {
    f: Vec3 = normalize(axis)
    hint: Vec3 = {0, 1, 0}
    if abs(f.y) > 0.99 { hint = {0, 0, 1} }
    r: Vec3 = normalize(cross(f, hint))
    u: Vec3 = cross(r, f)
    view: matrix[4, 4]f32 = {
        r.x, r.y, r.z, -dot(r, eye),
        u.x, u.y, u.z, -dot(u, eye),
        -f.x, -f.y, -f.z, dot(f, eye),
        0, 0, 0, 1,
    }
    near: f32 = LIGHT_SHADOW_NEAR
    s: f32 = 1 / math.tan(fov * 0.5)
    proj: matrix[4, 4]f32 = {
        s, 0, 0, 0,
        0, s, 0, 0,
        0, 0, (far + near) / (near - far), 2 * far * near / (near - far),
        0, 0, -1, 0,
    }
    return proj * view
}

// The views of the frame's lights that ask for shadows: the ones nearest to the eye first, while the budget lasts
LightShadowFit :: proc "contextless" (frame: Frame) -> (shadows: LightShadows) {
    for i in 0 ..< LIGHTS_MAX { shadows.first[i] = -1 }
    order: [LIGHTS_MAX]int
    dist: [LIGHTS_MAX]f32
    n: int
    for i in 0 ..< frame.light_count {
        l: Light = frame.lights[i]
        if !l.shadow || l.range <= 0 { continue }
        d: Vec3 = l.position - frame.eye
        key: f32 = dot(d, d)
        at: int = n
        for at > 0 && dist[at - 1] > key {
            order[at], dist[at] = order[at - 1], dist[at - 1]
            at -= 1
        }
        order[at], dist[at] = i, key
        n += 1
    }
    axes: [6]Vec3 = LIGHT_FACE_AXES
    for k in 0 ..< n {
        i: int = order[k]
        l: Light = frame.lights[i]
        spot: bool = l.outer > 0
        need: int = 1 if spot else 6
        if shadows.count + need > LIGHT_SHADOW_VIEWS_MAX { continue }
        shadows.first[i] = shadows.count
        if spot {
            fov: f32 = min(2 * l.outer + 0.05, 160 * math.PI / 180)
            shadows.views[shadows.count] = {clip = LightViewMatrix(l.position, l.direction, fov, l.range), light = i, axis = l.direction, fov = fov}
            shadows.count += 1
        } else {
            for face in 0 ..< 6 {
                shadows.views[shadows.count] = {clip = LightViewMatrix(l.position, axes[face], LIGHT_SHADOW_CUBE_FOV, l.range), light = i, face = face, axis = axes[face], fov = LIGHT_SHADOW_CUBE_FOV}
                shadows.count += 1
            }
        }
    }
    return
}

// The "up" that LightViewMatrix uses for a view along `axis`: the layer's camera takes it to build the same basis
LightViewUp :: proc "contextless" (axis: Vec3) -> Vec3 {
    return {0, 0, 1} if abs(normalize(axis).y) > 0.99 else {0, 1, 0}
}

// The view of a view index in the depth map, as its first texel
LightShadowOrigin :: proc "contextless" (view: int) -> [2]int {
    return {(view % LIGHT_SHADOW_COLUMNS) * LIGHT_SHADOW_SIZE, (view / LIGHT_SHADOW_COLUMNS) * LIGHT_SHADOW_SIZE}
}

// The texels after the lights in the lights row (LIGHT_SHADOW_TEXEL0): the views' matrices and the lights' first views
LightShadowTexels :: proc "contextless" (shadows: LightShadows) -> (texels: [LIGHT_SHADOW_TEXELS][4]f32) {
    for v in 0 ..< shadows.count {
        m: matrix[4, 4]f32 = shadows.views[v].clip
        for row in 0 ..< 4 { texels[4 * v + row] = {m[row, 0], m[row, 1], m[row, 2], m[row, 3]} }
    }
    for i in 0 ..< LIGHTS_MAX {
        if shadows.first[i] >= 0 { texels[4 * LIGHT_SHADOW_VIEWS_MAX + i / 4][i % 4] = f32(shadows.first[i] + 1) }
    }
    return
}
