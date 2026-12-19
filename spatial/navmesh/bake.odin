package navmesh

import "core:math"
import "core:mem"
import geo "../geometry3d"

// The baker: triangles in, a NavMesh out. Godot's NavigationMesh holds the settings (here `BakeConfig`, same names and defaults) and its generator runs the
// Recast steps in this order; `BakeStep` is the message the editor shows while it works.

BakeConfig :: struct {
    partition:               PartitionType, // sample_partition_type
    cell_size:               f32,
    cell_height:             f32,
    border_size:             f32,  // a margin that is rasterized but not contoured, for tiles
    agent_height:            f32,
    agent_radius:            f32,
    agent_max_climb:         f32,
    agent_max_slope:         f32,  // degrees
    region_min_size:         f32,
    region_merge_size:       f32,
    edge_max_length:         f32,
    edge_max_error:          f32,
    vertices_per_polygon:    int,
    detail_sample_distance:  f32,  // in cells; 6 like Godot
    detail_sample_max_error: f32,  // in cell heights
    filter_low_hanging_obstacles:      bool,
    filter_ledge_spans:                bool,
    filter_walkable_low_height_spans:  bool,
    // filter_baking_aabb: when it has a volume, only this box (moved by the offset) is baked instead of the box around all triangles
    baking_box:              geo.Box,
    baking_box_offset:       vec3,
    // What no `NavigationMesh` has because Godot grows its arrays: the limits of this baker. 0 asks for a value from the grid.
    max_cells:               int, // Godot refuses grids of more than 30 000 000 cells; the default here is 16 000 000
    max_spans:               int, // the span pool, default 4 per cell
}

// The defaults of Godot's NavigationMesh
BakeConfigDefault :: proc() -> BakeConfig {
    return BakeConfig{
        partition = .WATERSHED,
        cell_size = 0.25, cell_height = 0.25,
        agent_height = 1.5, agent_radius = 0.5, agent_max_climb = 0.25, agent_max_slope = 45,
        region_min_size = 2, region_merge_size = 20,
        edge_max_length = 12, edge_max_error = 1.3,
        vertices_per_polygon = 6,
        detail_sample_distance = 6, detail_sample_max_error = 1,
    }
}

// A shape that is not walkable, projected onto the ground (Godot's ProjectedObstruction): `carve` cuts it out after the agent radius was applied, so a
// door that is exactly as wide as the carve stays open; without it the area is eroded like any wall
Obstruction :: struct {
    outline:   []vec3, // a polygon (convex or not, not self crossing), x and z count
    elevation: f32,
    height:    f32,
    carve:     bool,
    invert:    bool, // the area OUTSIDE the outline is the obstruction (the walkable outline of a level)
}

// The step the baker is on (Godot's NavMeshBakeState), written to `progress` when the caller gives one, so another thread or the next frame can show it
BakeStep :: enum {
    NONE,
    CONFIGURATION,
    CALC_GRID_SIZE,
    CREATE_HEIGHTFIELD,
    MARK_WALKABLE_TRIANGLES,
    CONSTRUCT_COMPACT_HEIGHTFIELD,
    ERODE_WALKABLE_AREA,
    SAMPLE_PARTITIONING,
    CREATING_CONTOURS,
    CREATING_POLYMESH,
    CONVERTING_NATIVE_NAVMESH,
    FINISHED,
}

BAKE_STEP_MESSAGES: [BakeStep]string = {
    .NONE = "",
    .CONFIGURATION = "Setting up configuration...",
    .CALC_GRID_SIZE = "Calculating grid size...",
    .CREATE_HEIGHTFIELD = "Creating heightfield...",
    .MARK_WALKABLE_TRIANGLES = "Marking walkable triangles...",
    .CONSTRUCT_COMPACT_HEIGHTFIELD = "Constructing compact heightfield...",
    .ERODE_WALKABLE_AREA = "Eroding walkable area...",
    .SAMPLE_PARTITIONING = "Sample partitioning...",
    .CREATING_CONTOURS = "Creating contours...",
    .CREATING_POLYMESH = "Creating polymesh...",
    .CONVERTING_NATIVE_NAVMESH = "Converting to native navigation mesh...",
    .FINISHED = "Baking finished.",
}

// What a failed bake says, for a status line (Godot shows the state and the error in the editor next to the bake button)
BakeErrorMessage :: proc(error: BakeError) -> string {
    switch error {
    case .NONE:
        return "Baking finished."
    case .NO_GEOMETRY:
        return "Nothing to walk on: no geometry, or it is all covered or too steep."
    case .GRID_TOO_BIG:
        return "The area is too big for this cell size: use a bigger cell or bake in tiles."
    case .OUT_OF_MEMORY:
        return "The scratch memory is too small for this area."
    case .OUT_OF_SPANS:
        return "Too many voxel spans: a bigger cell size or a smaller area."
    case .MESH_FULL:
        return "The mesh storage is full."
    case .BAD_CONFIG:
        return "The bake settings are not valid."
    case .SOURCE_FULL:
        return "The triangle buffer is full: more triangles than its room."
    case .CANCELLED:
        return "The bake was cancelled."
    }
    return ""
}

// How many bytes of scratch a bake of `bounds` needs, with room to spare: an arena of this size (`make([]byte, BakeScratchSize(...))`, once at setup) is enough
// for a level of ordinary geometry; `OUT_OF_MEMORY` says when it was not.
BakeScratchSize :: proc(config: BakeConfig, bounds: geo.Box) -> int {
    cells: int = int((bounds.max.x - bounds.min.x) / config.cell_size + 1) * int((bounds.max.z - bounds.min.z) / config.cell_size + 1)
    return cells * 220 + 4 * 1024 * 1024
}

setStep :: proc(progress: ^BakeStep, step: BakeStep) {
    if progress != nil {
        progress^ = step
    }
}

trianglesBounds :: proc(triangles: []geo.Triangle) -> geo.Box {
    box: geo.Box = {{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}
    for t in triangles {
        for p in ([3]vec3{t.a, t.b, t.c}) {
            box.min = {min(box.min.x, p.x), min(box.min.y, p.y), min(box.min.z, p.z)}
            box.max = {max(box.max.x, p.x), max(box.max.y, p.y), max(box.max.z, p.z)}
        }
    }
    return box
}

// Bake `triangles` into `mesh`. The mesh is cleared first, or added to when `append` is set (tiles). `scratch` is the memory of the whole bake and is
// not kept: it can be reused for the next bake as it is.
NavMeshBake :: proc(mesh: ^NavMesh, config: BakeConfig, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil, append: bool = false) -> BakeError {
    setStep(progress, .CONFIGURATION)
    if !append {
        NavMeshClear(mesh)
    }
    if len(triangles) == 0 {
        return .NO_GEOMETRY
    }
    if config.cell_size <= 0 || config.cell_height <= 0 || config.vertices_per_polygon < 3 || config.vertices_per_polygon > MAX_CORNERS {
        return .BAD_CONFIG
    }
    arena: mem.Arena
    mem.arena_init(&arena, scratch)
    allocator: mem.Allocator = mem.arena_allocator(&arena)

    cs: f32 = config.cell_size
    ch: f32 = config.cell_height
    border: int = config.border_size > 0 ? int(math.ceil(config.border_size / cs)) : 0
    walkable_height: int = int(math.ceil(config.agent_height / ch))
    walkable_climb: int = int(math.floor(config.agent_max_climb / ch))
    walkable_radius: int = int(math.ceil(config.agent_radius / cs))
    max_edge_len: int = int(config.edge_max_length / cs)
    min_region_area: int = int(config.region_min_size * config.region_min_size)
    merge_region_area: int = int(config.region_merge_size * config.region_merge_size)

    box: geo.Box = trianglesBounds(triangles)
    volume: vec3 = config.baking_box.max - config.baking_box.min
    if volume.x > 0 && volume.y > 0 && volume.z > 0 {
        box.min = config.baking_box.min + config.baking_box_offset
        box.max = box.min + volume
    }

    setStep(progress, .CALC_GRID_SIZE)
    width: int = int((box.max.x - box.min.x) / cs + 0.5)
    depth: int = int((box.max.z - box.min.z) / cs + 0.5)
    max_cells: int = config.max_cells > 0 ? config.max_cells : 16_000_000
    if width <= 0 || depth <= 0 {
        return .NO_GEOMETRY
    }
    if width * depth > max_cells {
        return .GRID_TOO_BIG
    }
    // the border is part of the grid: the box grows by it on every side
    if border > 0 {
        pad: f32 = f32(border) * cs
        box.min.x -= pad
        box.min.z -= pad
        box.max.x += pad
        box.max.z += pad
        width += border * 2
        depth += border * 2
    }

    setStep(progress, .CREATE_HEIGHTFIELD)
    hf: Heightfield
    max_spans: int = config.max_spans > 0 ? config.max_spans : width * depth * 4
    if !heightfieldInit(&hf, width, depth, box.min, box.max, cs, ch, max_spans, allocator) {
        return .OUT_OF_MEMORY
    }

    setStep(progress, .MARK_WALKABLE_TRIANGLES)
    for t in triangles {
        if !rasterizeTriangle(&hf, t, slopeArea(t, config.agent_max_slope), walkable_climb) {
            return .OUT_OF_SPANS
        }
    }
    heightfieldClearCeilings(&hf)
    if config.filter_low_hanging_obstacles {
        filterLowHangingObstacles(&hf, walkable_climb)
    }
    if config.filter_ledge_spans {
        filterLedgeSpans(&hf, walkable_height, walkable_climb)
    }
    if config.filter_walkable_low_height_spans {
        filterLowHeightSpans(&hf, walkable_height)
    }

    setStep(progress, .CONSTRUCT_COMPACT_HEIGHTFIELD)
    chf: CompactHeightfield
    if err := compactHeightfieldBuild(&chf, &hf, walkable_height, walkable_climb, allocator); err != .NONE {
        return err
    }
    if chf.span_count == 0 {
        return .NO_GEOMETRY
    }
    // obstructions that the agent radius grows (everything but `carve`), before the erosion
    for o in obstructions {
        if !o.carve && len(o.outline) >= 3 {
            compactMarkPolygon(&chf, o.outline, o.elevation, o.elevation + o.height, AREA_NULL, o.invert)
        }
    }

    setStep(progress, .ERODE_WALKABLE_AREA)
    if err := compactErode(&chf, walkable_radius, allocator); err != .NONE {
        return err
    }
    for o in obstructions {
        if o.carve && len(o.outline) >= 3 {
            compactMarkPolygon(&chf, o.outline, o.elevation, o.elevation + o.height, AREA_NULL, o.invert)
        }
    }

    setStep(progress, .SAMPLE_PARTITIONING)
    if err := buildRegions(&chf, config.partition, border, min_region_area, merge_region_area, allocator); err != .NONE {
        return err
    }

    setStep(progress, .CREATING_CONTOURS)
    contours: ContourSet
    if err := buildContours(&contours, &chf, config.edge_max_error, max_edge_len, allocator); err != .NONE {
        return err
    }

    setStep(progress, .CREATING_POLYMESH)
    poly_mesh: PolyMesh
    if err := buildPolyMesh(&poly_mesh, &contours, config.vertices_per_polygon, allocator); err != .NONE {
        return err
    }

    detail: DetailMesh
    if err := buildPolyMeshDetail(&detail, &poly_mesh, &chf, max(cs * config.detail_sample_distance, 0.1), ch * config.detail_sample_max_error, allocator); err != .NONE {
        return err
    }

    setStep(progress, .CONVERTING_NATIVE_NAVMESH)
    if err := detailMeshToNavMesh(mesh, &detail); err != .NONE {
        return err
    }
    setStep(progress, .FINISHED)
    return .NONE
}

// The detail triangles as NavMesh polygons (what Godot does: the big polygons are only the frame for the detail), joined along their shared edges
detailMeshToNavMesh :: proc(mesh: ^NavMesh, detail: ^DetailMesh) -> BakeError {
    for m in detail.meshes {
        for j in 0 ..< int(m[3]) {
            t: [4]u8 = detail.tris[int(m[2]) + j]
            // indices 1 and 2 swapped, the winding Godot wants; AddPolygon turns it again if it is the other way
            points: [3]vec3 = {detail.verts[int(m[0]) + int(t[0])], detail.verts[int(m[0]) + int(t[2])], detail.verts[int(m[0]) + int(t[1])]}
            if NavMeshAddPolygon(mesh, points[:]) == NONE {
                // refused: an array is full, or the triangle has no area seen from above
                if mesh.polygon_count >= len(mesh.polygons) || mesh.corner_count + 3 > len(mesh.corners) || mesh.vertex_count + 3 > len(mesh.vertices) {
                    return .MESH_FULL
                }
            }
        }
    }
    NavMeshLink(mesh)
    return .NONE
}

// Collect the triangles of `source` inside `box` into the caller's `triangles` and bake them. `box` is the area to bake (a tile of a big world, or the whole
// `source.bounds`); a world that has more triangles than fit gives `OUT_OF_SPANS`-like trouble the caller should avoid by a smaller box, so it is its own error.
NavMeshBakeSource :: proc(mesh: ^NavMesh, config: BakeConfig, source: Source, box: geo.Box, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil, append: bool = false) -> BakeError {
    sink: TriangleSink = {triangles = triangles}
    // the agent needs room around the tile: a wall just outside it still blocks the border
    margin: f32 = config.agent_radius + config.border_size + config.cell_size
    wide: geo.Box = {box.min - {margin, 0, margin}, box.max + {margin, 0, margin}}
    SourceCollect(source, wide, &sink)
    if sink.overflow {
        return .SOURCE_FULL
    }
    cfg: BakeConfig = config
    if cfg.baking_box.max.x <= cfg.baking_box.min.x {
        cfg.baking_box = box
        cfg.baking_box_offset = {}
    }
    return NavMeshBake(mesh, cfg, sink.triangles[:sink.count], obstructions, scratch, progress, append)
}
