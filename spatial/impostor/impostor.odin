package impostor

import "core:math"

// Octahedral impostors: a far plant is one picture of the plant seen from the camera's side. The picture is chosen from a grid of views baked ahead of time (`impostor_bake.odin`), the
// views fill a square atlas by a hemi octahedral fold of the upper hemisphere, and the three nearest views are blended. This file is the math the draw and the bake share: the fold, the
// choice and blend of views, the billboard quad, the distance where a mesh hands over to its card. Nothing allocates; every proc is a pure function of its arguments.
//
// Design from null3D's `packages/impostors` (octahedral.ts, cards.wgsl, hand-over.ts), rewritten for caller storage. Differences on purpose: no GPU shader, a CPU reference reader
// (`AtlasReadBlend`) in its place; the bake runs on the caller's triangles. Limits: only the upper hemisphere is baked (a far plant is never seen from below); no parallax from the stored
// depth (null3D measured no fault at card distances); no wind (a baked view is still); the view straight above reads upright only for the object's +x axis (no `topTurn`).

vec3 :: [3]f32

// The views of an atlas: `cols` x `rows` cells, row 0 on top. A cell is a view, so the grid is as square as the view count allows.
Grid :: struct {
    cols: int,
    rows: int,
}

// The squarest grid that holds `views` views (25 -> 5 x 5, 12 -> 4 x 3): every cell is a real view.
GridMake :: proc(views: int) -> Grid {
    assert(views >= 1, "an impostor needs at least one view")
    cols: int = int(math.ceil(math.sqrt(f32(views))))
    return {cols, (views + cols - 1) / cols}
}

GridViews :: proc(grid: Grid) -> int { return grid.cols * grid.rows }

// Where a direction lands on the folded square, both axes in [-1, 1]; straight up is (0, 0), the horizon is the outer diamond. A direction below the horizon is read as on it.
// `direction` points from the plant to the viewer, y up.
ViewPlace :: proc(direction: vec3) -> [2]f32 {
    sum: f32 = abs(direction.x) + max(direction.y, 0) + abs(direction.z)
    if sum < 1e-9 { return {0, 0} }
    px: f32 = direction.x / sum
    pz: f32 = direction.z / sum
    return {px + pz, px - pz}
}

@(private)
nearestIndex :: proc(a: f32, n: int) -> int {
    return clamp(int(math.round((a * 0.5 + 0.5) * f32(n - 1))), 0, n - 1)
}

// The view nearest to a direction, as the frame number `row * cols + col`
FrameOf :: proc(grid: Grid, direction: vec3) -> int {
    place: [2]f32 = ViewPlace(direction)
    return nearestIndex(place.y, grid.rows) * grid.cols + nearestIndex(place.x, grid.cols)
}

// The direction a frame is baked from (unit length, pointing at the viewer). A lone column or row sits on the horizon, a 1 x 1 grid looks from +z.
FrameDirection :: proc(grid: Grid, frame: int) -> vec3 {
    assert(frame >= 0 && frame < GridViews(grid), "frame outside the grid")
    col: int = frame % grid.cols
    row: int = frame / grid.cols
    u: f32 = 1
    v: f32 = -1
    if grid.cols > 1 { u = f32(col) / f32(grid.cols - 1) * 2 - 1 }
    if grid.rows > 1 { v = f32(row) / f32(grid.rows - 1) * 2 - 1 }
    x: f32 = (u + v) * 0.5
    z: f32 = (u - v) * 0.5
    d: vec3 = {x, 1 - abs(x) - abs(z), z}
    return d / math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
}

// Three views and their weights (they sum to 1): the corners of the triangle of the view grid that holds the direction. The weights are continuous across the shared edges.
Blend :: struct {
    frames:  [3]int,
    weights: [3]f32,
}

BlendAt :: proc(grid: Grid, direction: vec3) -> Blend {
    place: [2]f32 = ViewPlace(direction)
    at: [2]f32 = {(place.x * 0.5 + 0.5) * f32(grid.cols - 1), (place.y * 0.5 + 0.5) * f32(grid.rows - 1)}
    base: [2]int = {int(math.floor(at.x)), int(math.floor(at.y))}
    f: [2]f32 = {at.x - f32(base.x), at.y - f32(base.y)}
    cells: [3][2]int
    w: [3]f32
    if f.x + f.y <= 1 {
        cells = {base, base + {1, 0}, base + {0, 1}}
        w = {1 - f.x - f.y, f.x, f.y}
    } else {
        cells = {base + {1, 0}, base + {0, 1}, base + {1, 1}}
        w = {1 - f.y, 1 - f.x, f.x + f.y - 1}
    }
    result: Blend
    for i in 0 ..< 3 {
        col: int = clamp(cells[i].x, 0, grid.cols - 1)
        row: int = clamp(cells[i].y, 0, grid.rows - 1)
        result.frames[i] = row * grid.cols + col
        result.weights[i] = w[i]
    }
    return result
}

// Which of the three views gives the coverage (the cut out shape) of a pixel: blending the coverage and cutting it keeps one view's outline and then jumps, so each pixel takes the
// alpha of one view, chosen with interleaved gradient noise by the weights. Returns 0, 1 or 2.
AlphaPick :: proc(blend: Blend, x, y: int) -> int {
    t: f32 = fract(52.9829189 * fract(f32(x) * 0.06711056 + f32(y) * 0.00583715))
    if t < blend.weights[0] { return 0 }
    if t < blend.weights[0] + blend.weights[1] { return 1 }
    return 2
}

@(private)
fract :: proc(a: f32) -> f32 { return a - math.floor(a) }

// A unit vector of the full sphere in two numbers in [-1, 1] (octahedral code), for the normals of the surface atlas. The sign of zero counts as plus: with a sign that gives 0 for 0
// the back pole lands on the front pole's cell (null3D found that one).
OctEncode :: proc(n: vec3) -> [2]f32 {
    s: f32 = abs(n.x) + abs(n.y) + abs(n.z)
    if s < 1e-9 { return {0, 0} }
    p: [2]f32 = {n.x / s, n.y / s}
    if n.z >= 0 { return p }
    return {(1 - abs(p.y)) * signPlus(p.x), (1 - abs(p.x)) * signPlus(p.y)}
}

OctDecode :: proc(code: [2]f32) -> vec3 {
    n: vec3 = {code.x, code.y, 1 - abs(code.x) - abs(code.y)}
    if n.z < 0 {
        n.x = (1 - abs(code.y)) * signPlus(code.x)
        n.y = (1 - abs(code.x)) * signPlus(code.y)
    }
    length: f32 = math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
    if length < 1e-9 { return {0, 0, 1} }
    return n / length
}

@(private)
signPlus :: proc(a: f32) -> f32 { return a < 0 ? -1 : 1 }

// The camera of a view: `right` and `up` of the picture for a viewer in `direction`. World up stays up in the picture; straight above there is no upright, the picture is laid with the
// object's +x axis up. The bake and the billboard use this one function, so a card faces the way its view was baked.
ViewAxes :: proc(direction: vec3) -> (right, up: vec3) {
    u: vec3 = {-direction.y * direction.x, 1 - direction.y * direction.y, -direction.y * direction.z}
    length: f32 = math.sqrt(u.x * u.x + u.y * u.y + u.z * u.z)
    if length < 1e-4 {
        u = {1 - direction.x * direction.x, -direction.x * direction.y, -direction.x * direction.z}
        length = math.sqrt(u.x * u.x + u.y * u.y + u.z * u.z)
    }
    up = u / length
    right = cross(up, direction)
    return
}

@(private)
cross :: proc(a, b: vec3) -> vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// A vector of a plant's own frame turned into the world for a plant turned by `turn` (its local +x ends at (cos turn, 0, -sin turn)); `Turned(d, -turn)` goes back.
Turned :: proc(d: vec3, turn: f32) -> vec3 {
    c: f32 = math.cos(turn)
    s: f32 = math.sin(turn)
    return {c * d.x + s * d.z, d.y, -s * d.x + c * d.z}
}

// The turn of a `foliage` instance that stands up (`up` = +y) with `yaw`: the two libraries turn the plant's own axes differently
TurnOfFoliageYaw :: proc(yaw: f32) -> f32 { return math.PI * 0.5 - yaw }

// What a bake leaves besides the pictures: the card is the box the views were taken of. `offset` is the middle of the bounds in the plant's frame, the picture is `2 * reach` wide
// across and `2 * radius` high, `reach` is the horizontal half width and `radius` the radius of the bounding sphere around `offset`.
Card :: struct {
    offset: vec3,
    reach:  f32,
    radius: f32,
}

// The card of an instance for a viewer at `eye`: which views to read and the four corners of the quad, bottom left, bottom right, top right, top left as seen by the viewer.
Placement :: struct {
    blend:   Blend,
    corners: [4]vec3,
    right:   vec3,           // across the picture, unit
    up:      vec3,           // up the picture, unit
    center:  vec3,           // the middle of the quad in the world
    turn:    f32,            // the plant's turn: the stored normals are turned back by it for light (not by the camera)
    top:     [4]f32,         // `TopTurn`: how the card's uv lands on the picture of the view from straight above (row major 2 x 2)
}

// `position` is where the plant stands, `scale` its size factor, `turn` its yaw (see `Turned`). The card faces the viewer around the vertical axis, so a viewer above sees it lean
// away, as the view baked from above.
Place :: proc(card: Card, grid: Grid, position: vec3, scale, turn: f32, eye: vec3) -> Placement {
    local: vec3 = Turned(card.offset, turn)
    center: vec3 = position + local * scale
    to_eye: vec3 = eye - center
    length: f32 = math.sqrt(to_eye.x * to_eye.x + to_eye.y * to_eye.y + to_eye.z * to_eye.z)
    if length < 1e-6 { to_eye = {0, 0, 1}; length = 1 }
    direction: vec3 = to_eye / length
    right, up := ViewAxes(direction)
    result: Placement
    result.blend = BlendAt(grid, Turned(direction, -turn))
    result.right = right
    result.up = up
    result.center = center
    result.turn = turn
    result.top = TopTurn(card, right, up, turn)
    r: vec3 = right * (card.reach * scale)
    u: vec3 = up * (card.radius * scale)
    result.corners = {center - r - u, center + r - u, center + r + u, center - r + u}
    return result
}

// The view from straight above has no upright: its picture is laid with the plant's +x up and +z to the right (`ViewAxes`), while a card is level with its up leaning away from the viewer.
// So a card that reads that view has to turn its uv about the middle of the picture: `uv_picture = 0.5 + T * (uv - 0.5)` (v down, T row major {t00, t01, t10, t11}), then clamp to the
// picture. T is the card's right and up (given in the world) seen in the plant's frame, from above, with the picture's width over its height between the two axes (null3D `topTurn`).
TopTurn :: proc(card: Card, right, up: vec3, turn: f32) -> [4]f32 {
    r: vec3 = Turned(right, -turn)
    u: vec3 = Turned(up, -turn)
    aspect: f32 = card.radius / max(card.reach, 1e-6)
    return {r.z, -u.z * aspect, -r.x / aspect, u.x}
}

// `uv` of a card (0..1, v down) in the picture of the view from straight above
TopUv :: proc(top: [4]f32, uv: [2]f32) -> [2]f32 {
    d: [2]f32 = uv - 0.5
    return {clamp(0.5 + top[0] * d.x + top[1] * d.y, 0, 1), clamp(0.5 + top[2] * d.x + top[3] * d.y, 0, 1)}
}

// The frame of the view from straight above: the middle of the grid, which exists when both sides are odd and more than one (-1 otherwise, then no view is upright-less)
TopFrame :: proc(grid: Grid) -> int {
    if grid.cols < 3 || grid.rows < 3 || grid.cols % 2 == 0 || grid.rows % 2 == 0 { return -1 }
    return (grid.rows / 2) * grid.cols + grid.cols / 2
}

// ---- hand over from the mesh to the card

// The distance at which a plant of `height` metres is `pixels` tall on a screen of `render_height` pixels with a vertical field of view `fov` (radians): the card takes over there.
HandOverDistance :: proc(height, pixels, fov, render_height: f32) -> f32 {
    return height * render_height / (2 * math.tan(fov * 0.5) * pixels)
}

// The share of a switch distance where a fade lasts, as null3D's EDGE_BAND
EDGE_BAND :: 0.08

// Plants of one layer do not all switch at one distance, or a frame would swap every plant at once: `groups` switch distances straddle `distance` by `spread` of it. `key` is any stable
// number of the plant (its cell hash); the same plant always gets the same distance.
HandOverSwitch :: proc(distance: f32, key: u32, groups: int = 4, spread: f32 = 0.06) -> f32 {
    if groups <= 1 { return distance }
    k: int = int(key % u32(groups))
    return distance * (1 + spread * (f32(k) / f32(groups - 1) * 2 - 1))
}

// How visible the mesh and the card are at `distance` for the switch distance `limit` (from `HandOverSwitch`); `reach` is the half diagonal of the card in metres. The mesh is whole up
// to `limit / 1.08` and gone at `limit`; the card starts where its nearest edge could first be seen without the mesh, and is whole after the same band. The fades of the two do not
// overlap, so with a dither each pixel draws exactly one of them (if both faded over the same range a third of a crown would show the background, null3D's `impostor-handover` test).
HandOverFade :: proc(distance, limit, reach: f32) -> (mesh, card: f32) {
    mesh_start: f32 = limit / (1 + EDGE_BAND)
    mesh = 1 - clamp((distance - mesh_start) / (limit - mesh_start), 0, 1)
    card_start: f32 = max(0, (mesh_start - reach) / (1 + EDGE_BAND))
    card_end: f32 = card_start * (1 + EDGE_BAND)
    if card_end <= card_start { card = distance >= card_start ? 1 : 0 } else {
        card = clamp((distance - card_start) / (card_end - card_start), 0, 1)
    }
    return
}

// A 4 x 4 ordered dither: does the pixel (x, y) draw at `visibility` (0..1)? `phase` (a hash of the plant) shifts the pattern so two sources of one plant do not drop the same pixels.
DitherKeep :: proc(visibility: f32, x, y: int, phase: u32 = 0) -> bool {
    @(static, rodata)
    bayer := [16]u8{0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}
    index: int = (x + int(phase)) & 3 + ((y + int(phase >> 2)) & 3) * 4
    return visibility > (f32(bayer[index]) + 0.5) / 16
}

// ---- cards for an instanced draw

// A near plant drawn as its real mesh: the 3x4 transform as 12 floats row by row (`foliage.InstanceTransform`), the height of the card's centre above its origin (the card measures its
// distance from there, so mesh and card agree) and the plant's hand over distance and dither phase (`CardQuad.limit`, `.phase`). A glue's mesh shader fades the mesh out by the mesh
// side of `HandOverFade` while the card, drawn from the same distance rule, fades in.
MeshInstance :: struct {
    rows:   [12]f32,
    centre: f32,
    limit:  f32,
    phase:  f32,
}

// A far plant: where it stands, its size factor and its turn (see `Turned`, `TurnOfFoliageYaw`)
CardInstance :: struct {
    position: vec3,
    scale:    f32,
    turn:     f32,
    key:      u32,    // any stable number of the plant (its cell hash): picks its hand over group and the phase of its dither
}

// The quad of a card as three vectors: `right` and `up` are the half extents, so the corners are `center +- right +- up`. A unit quad from -1 to 1 under the matrix with columns
// `right`, `up`, `cross(right, up)` and `center` is the card.
CardQuad :: struct {
    center: vec3,
    right:  vec3,
    up:     vec3,
    turn:   f32,       // the plant's turn: a shader that blends the three views needs it to read the viewer in the plant's frame
    limit:  f32,       // the distance where the mesh is gone (`HandOverSwitch` of the plant), 0: no hand over, the card is always whole
    phase:  f32,       // 0..15, the shift of the plant's dither pattern
}

// Lays out the quads of `instances` seen from `eye` and groups them by the view each one reads (the nearest of its three, the single view mode: a draw without a shader that blends
// three views draws one picture per card). `out` takes every quad ordered by view, `starts` (at least `GridViews + 1` long) says where each view's run begins: the quads of view
// `f` are `out[starts[f]:starts[f+1]]`, one instanced draw per view with that view's picture. `hand_over` (0: off) is the distance where the meshes of the plants are gone: a quad
// carries its plant's switch distance and dither phase for a shader that fades the card in (`HandOverFade`). Two passes over the instances, no allocation. Returns the number of quads.
CardsBucket :: proc(card: Card, grid: Grid, instances: []CardInstance, eye: vec3, out: []CardQuad, starts: []int, hand_over: f32 = 0) -> int {
    views: int = GridViews(grid)
    assert(len(starts) >= views + 1 && len(out) >= len(instances), "starts needs one more than the views, out one quad per instance")
    for i in 0 ..= views { starts[i] = 0 }
    for instance in instances {
        starts[nearestFrame(Place(card, grid, instance.position, instance.scale, instance.turn, eye).blend) + 1] += 1
    }
    for i in 1 ..= views { starts[i] += starts[i - 1] }
    // fill with starts[f] as the write cursor of f, then the cursors are the ends: shift them back by one view
    for instance in instances {
        placed: Placement = Place(card, grid, instance.position, instance.scale, instance.turn, eye)
        frame: int = nearestFrame(placed.blend)
        r: vec3 = placed.right * (card.reach * instance.scale)
        u: vec3 = placed.up * (card.radius * instance.scale)
        limit: f32 = HandOverSwitch(hand_over, instance.key) if hand_over > 0 else 0
        out[starts[frame]] = {center = placed.center, right = r, up = u, turn = instance.turn, limit = limit, phase = f32(instance.key & 15)}
        starts[frame] += 1
    }
    for i := views; i > 0; i -= 1 { starts[i] = starts[i - 1] }
    starts[0] = 0
    return len(instances)
}

@(private)
nearestFrame :: proc(blend: Blend) -> int {
    best: int = 0
    for i in 1 ..< 3 { if blend.weights[i] > blend.weights[best] { best = i } }
    return blend.frames[best]
}

// The uv rectangle of a view in the atlas, (u0, v0, u1, v1) with v0 at the top row: what a quad of that view maps to
FrameUv :: proc(grid: Grid, frame: int) -> [4]f32 {
    col: f32 = f32(frame % grid.cols)
    row: f32 = f32(frame / grid.cols)
    return {col / f32(grid.cols), row / f32(grid.rows), (col + 1) / f32(grid.cols), (row + 1) / f32(grid.rows)}
}
