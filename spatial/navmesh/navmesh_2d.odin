package navmesh

import geo "../geometry3d"

// Navigation in two dimensions, as Godot's NavigationRegion2D / NavigationPolygon give it, built on the 3D baker: the floor is the rectangle of the level at
// height 0, every obstacle (a rectangle of a collision grid or quadtree, a run of solid tiles, any polygon) is an `Obstruction` that the baker cuts out after
// growing it by the agent radius. The mesh is an ordinary `NavMesh` with y = 0 (2D point (x, y) is the 3D point (x, 0, y)), so every query, the map, joints, the
// agent follower and the avoidance work on it; `NavMeshPath2D` and `NavMeshClosestPoint2D` only convert the points. Sources for the 2D libraries are in
// `navmesh/sources` (grid_collision2d, quadtree, solid tile runs).
//
// Limits: outlines must not cross themselves; no sloped or layered floors (that is what 3D is for). A hole in the floor is an obstacle; the outline of the walkable
// area (`Obstacles2DSetFloor`, NavigationPolygon's outer outline) may be concave, the area outside it is eroded like any wall.

Vec2f :: [2]f32

// The caller's room for the outlines of one bake: every outline (obstacle or floor) is a run in one pool of corners
Obstacles2D :: struct {
    points:       []vec3,
    starts:       []int,
    counts:       []int,
    carves:       []bool,
    obstructions: []Obstruction,
    point_count:  int,
    count:        int,
    floor_start:  int,
    floor_count:  int, // 0 = no outline: the rectangle given to `NavMesh2DBake` is the floor
    overflow:     bool,
}

Obstacles2DMake :: proc(max_obstacles: int, max_points: int = 0, allocator := context.allocator) -> Obstacles2D {
    points: int = max_points if max_points > 0 else (max_obstacles + 1) * 8
    return Obstacles2D{
        points       = make([]vec3, points, allocator),
        starts       = make([]int, max_obstacles, allocator),
        counts       = make([]int, max_obstacles, allocator),
        carves       = make([]bool, max_obstacles, allocator),
        obstructions = make([]Obstruction, max_obstacles + 1, allocator), // the last one is the floor outline
    }
}

Obstacles2DFree :: proc(obstacles: Obstacles2D, allocator := context.allocator) {
    delete(obstacles.points, allocator)
    delete(obstacles.starts, allocator)
    delete(obstacles.counts, allocator)
    delete(obstacles.carves, allocator)
    delete(obstacles.obstructions, allocator)
}

Obstacles2DClear :: proc(obstacles: ^Obstacles2D) {
    obstacles.count = 0
    obstacles.point_count = 0
    obstacles.floor_count = 0
    obstacles.overflow = false
}

pushOutline :: proc(obstacles: ^Obstacles2D, points: []Vec2f) -> (start: int, ok: bool) {
    if len(points) < 3 || obstacles.point_count + len(points) > len(obstacles.points) {
        obstacles.overflow = true
        return 0, false
    }
    start = obstacles.point_count
    for p, k in points {
        obstacles.points[start + k] = {p.x, 0, p.y}
    }
    obstacles.point_count += len(points)
    return start, true
}

// A polygon, convex or not (the baker tests cell centres against it, even-odd), that must not cross itself. `carve` cuts it after the agent radius was applied (a
// door as wide as the agent that must stay open), else the area round it is eroded like any wall. A hole of a NavigationPolygon is this.
Obstacles2DAddPolygon :: proc(obstacles: ^Obstacles2D, points: []Vec2f, carve: bool = false) -> bool {
    if obstacles.count >= len(obstacles.starts) {
        obstacles.overflow = true
        return false
    }
    start, ok := pushOutline(obstacles, points)
    if !ok {
        return false
    }
    i: int = obstacles.count
    obstacles.starts[i], obstacles.counts[i], obstacles.carves[i] = start, len(points), carve
    obstacles.count += 1
    return true
}

Obstacles2DAddRect :: proc(obstacles: ^Obstacles2D, low, high: Vec2f, carve: bool = false) -> bool {
    return Obstacles2DAddPolygon(obstacles, []Vec2f{low, {low.x, high.y}, high, {high.x, low.y}}, carve)
}

// The outline of the walkable area (Godot's outer outline): the floor is its bounding box, everything outside the outline is a wall. Holes are obstacles.
Obstacles2DSetFloor :: proc(obstacles: ^Obstacles2D, points: []Vec2f) -> bool {
    start, ok := pushOutline(obstacles, points)
    if ok {
        obstacles.floor_start, obstacles.floor_count = start, len(points)
    }
    return ok
}

// Bake the rectangle `low` to `high` (or the bounding box of the floor outline, when one was set) as the floor with the obstacles cut out. As the 3D bake, the
// mesh gets the polygons appended with `append`.
NavMesh2DBake :: proc(mesh: ^NavMesh, config: BakeConfig, low, high: Vec2f, obstacles: ^Obstacles2D, scratch: []byte, progress: ^BakeStep = nil, append: bool = false) -> BakeError {
    lo, hi: Vec2f = low, high
    if obstacles.floor_count > 0 {
        lo = {obstacles.points[obstacles.floor_start].x, obstacles.points[obstacles.floor_start].z}
        hi = lo
        for p in obstacles.points[obstacles.floor_start:][:obstacles.floor_count] {
            lo = {min(lo.x, p.x), min(lo.y, p.z)}
            hi = {max(hi.x, p.x), max(hi.y, p.z)}
        }
    }
    floor: [2]geo.Triangle = {
        {{lo.x, 0, lo.y}, {lo.x, 0, hi.y}, {hi.x, 0, lo.y}},
        {{hi.x, 0, hi.y}, {hi.x, 0, lo.y}, {lo.x, 0, hi.y}},
    }
    cfg: BakeConfig = config
    cfg.agent_height = min(cfg.agent_height, 1.5)
    for i in 0 ..< obstacles.count {
        obstacles.obstructions[i] = Obstruction{outline = obstacles.points[obstacles.starts[i]:][:obstacles.counts[i]], elevation = -1, height = 3, carve = obstacles.carves[i]}
    }
    n: int = obstacles.count
    if obstacles.floor_count > 0 {
        obstacles.obstructions[n] = Obstruction{outline = obstacles.points[obstacles.floor_start:][:obstacles.floor_count], elevation = -1, height = 3, invert = true}
        n += 1
    }
    return NavMeshBake(mesh, cfg, floor[:], obstacles.obstructions[:n], scratch, progress, append)
}

// A path between two 2D points. `buffer` is room for the 3D path (as long as `out`), the points come back as (x, z) pairs.
NavMeshPath2D :: proc(mesh: ^NavMesh, storage: ^PathStorage, from, to: Vec2f, out: []Vec2f, buffer: []vec3, query: PathQuery = {layers = LAYERS_ALL}) -> PathResult {
    n: int = min(len(out), len(buffer))
    result: PathResult = NavMeshPath(mesh, storage, {from.x, 0, from.y}, {to.x, 0, to.y}, buffer[:n], query)
    for i in 0 ..< result.count {
        out[i] = {buffer[i].x, buffer[i].z}
    }
    return result
}

NavMeshClosestPoint2D :: proc(mesh: ^NavMesh, p: Vec2f, layers: u32 = LAYERS_ALL) -> (point: Vec2f, found: bool) {
    c: ClosestPoint = NavMeshClosestPoint(mesh, {p.x, 0, p.y}, layers)
    return {c.point.x, c.point.z}, c.polygon != NONE
}
