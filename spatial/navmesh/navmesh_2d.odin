package navmesh

import geo "../geometry3d"

// Navigation in two dimensions, as Godot's NavigationRegion2D / NavigationPolygon give it, built on the 3D baker: the floor is the rectangle of the level at
// height 0, every obstacle (a rectangle of a collision grid or quadtree, a run of solid tiles, a convex polygon) is an `Obstruction` that the baker cuts out after
// growing it by the agent radius. The mesh is an ordinary `NavMesh` with y = 0 (2D point (x, y) is the 3D point (x, 0, y)), so every query, the map, joints, the
// agent follower and the avoidance work on it; `NavMeshPath2D` and `NavMeshClosestPoint2D` only convert the points. Sources for the 2D libraries are in
// `navmesh/sources` (grid_collision2d, quadtree, solid tile runs).
//
// Limits: obstacles are convex (a concave shape is several); the floor is one rectangle (holes are obstacles); no sloped or layered floors (that is what 3D is for).

Vec2f :: [2]f32

MAX_OBSTACLE_CORNERS :: 8

// The caller's room for the obstacles of one bake
Obstacles2D :: struct {
    corners:      [][MAX_OBSTACLE_CORNERS]vec3,
    counts:       []int,
    carves:       []bool,
    obstructions: []Obstruction,
    count:        int,
    overflow:     bool,
}

Obstacles2DMake :: proc(max_obstacles: int, allocator := context.allocator) -> Obstacles2D {
    return Obstacles2D{
        corners      = make([][MAX_OBSTACLE_CORNERS]vec3, max_obstacles, allocator),
        counts       = make([]int, max_obstacles, allocator),
        carves       = make([]bool, max_obstacles, allocator),
        obstructions = make([]Obstruction, max_obstacles, allocator),
    }
}

Obstacles2DFree :: proc(obstacles: Obstacles2D, allocator := context.allocator) {
    delete(obstacles.corners, allocator)
    delete(obstacles.counts, allocator)
    delete(obstacles.carves, allocator)
    delete(obstacles.obstructions, allocator)
}

Obstacles2DClear :: proc(obstacles: ^Obstacles2D) {
    obstacles.count = 0
    obstacles.overflow = false
}

// A convex polygon, counter clockwise or not (the baker accepts both) with at most MAX_OBSTACLE_CORNERS corners. `carve` cuts it after the agent radius was
// applied (a door as wide as the agent that must stay open), else the area round it is eroded like any wall.
Obstacles2DAddPolygon :: proc(obstacles: ^Obstacles2D, points: []Vec2f, carve: bool = false) -> bool {
    if len(points) < 3 || len(points) > MAX_OBSTACLE_CORNERS || obstacles.count >= len(obstacles.corners) {
        obstacles.overflow = true
        return false
    }
    i: int = obstacles.count
    // the baker wants the outline counter clockwise in (x, z): a clockwise one is turned round
    area: f32 = 0
    for p, k in points {
        q: Vec2f = points[(k + 1) % len(points)]
        area += p.x * q.y - q.x * p.y
    }
    for k in 0 ..< len(points) {
        p: Vec2f = points[k if area >= 0 else len(points) - 1 - k]
        obstacles.corners[i][k] = {p.x, 0, p.y}
    }
    obstacles.counts[i] = len(points)
    obstacles.carves[i] = carve
    obstacles.count += 1
    return true
}

Obstacles2DAddRect :: proc(obstacles: ^Obstacles2D, low, high: Vec2f, carve: bool = false) -> bool {
    return Obstacles2DAddPolygon(obstacles, []Vec2f{low, {low.x, high.y}, high, {high.x, low.y}}, carve)
}

// Bake the rectangle `low` to `high` as the floor with the obstacles cut out. The mesh is made again (`append` keeps what is there, as for 3D).
NavMesh2DBake :: proc(mesh: ^NavMesh, config: BakeConfig, low, high: Vec2f, obstacles: ^Obstacles2D, scratch: []byte, progress: ^BakeStep = nil, append: bool = false) -> BakeError {
    floor: [2]geo.Triangle = {
        {{low.x, 0, low.y}, {low.x, 0, high.y}, {high.x, 0, low.y}},
        {{high.x, 0, high.y}, {high.x, 0, low.y}, {low.x, 0, high.y}},
    }
    cfg: BakeConfig = config
    cfg.agent_height = min(cfg.agent_height, 1.5)
    for i in 0 ..< obstacles.count {
        obstacles.obstructions[i] = Obstruction{outline = obstacles.corners[i][:obstacles.counts[i]], elevation = -1, height = 3, carve = obstacles.carves[i]}
    }
    return NavMeshBake(mesh, cfg, floor[:], obstacles.obstructions[:obstacles.count], scratch, progress, append)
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
