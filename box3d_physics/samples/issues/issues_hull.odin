// Port of the HullCrash and ThinSlabHull samples of box3d/samples/sample_issues.cpp
package box3d_sample_issues

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

// ------------------------------------------------------------------------------------------------
// Hull Crash
// ------------------------------------------------------------------------------------------------

// bad hull SM_Waterfall_MED_Wide_01
@(private = "file")
waterfall_points := [?]b3.Vec3{
    {0.100183107, -498.925385, -1275.39966}, {0.100183107, -498.925415, 0.125000000},
    {0.100183107, 486.343750, 0.125000000}, {0.100183107, 486.343719, -1275.39966},
    {-395.117462, 486.343781, -1462.43750}, {-395.117462, 486.343750, -96.7426758},
    {-395.117462, -498.925415, -96.7424469}, {-395.117462, -498.925446, -1462.52612},
    {-186.979691, 486.294891, -1462.47949}, {-298.250000, 486.294891, 0.125000000},
    {-395.121216, 486.294891, -1462.52612}, {-186.984360, -498.913361, -1462.48413},
    {-298.250000, -498.913361, 0.125000000},
}

@(private = "file")
quad_points := [?]b3.Vec3{
    {100.000000, -142.292389, 130.826111}, {99.5354385, -71.3011093, 130.826111},
    {99.5930862, -80.1112213, -100.000000}, {100.000000, -142.292389, -100.000000},
    {99.5930862, -80.1112213, 130.826111},
}

@(private = "file")
thin_box_points := [?]b3.Vec3{
    {-11.3861933, -24.2451687, -12.0037909}, {-11.3889809, -24.2466526, -11.9013014},
    {-11.3804407, -24.3151531, -12.0046492}, {-11.3832273, -24.3166409, -11.9021587},
    {-14.4396200, -24.3636723, -12.1324549}, {-14.4432650, -24.3655701, -12.0299988},
    {-14.4356947, -24.4337788, -12.1336164}, {-14.4393377, -24.4356804, -12.0311594},
}

// Inline point sets are scaled from centimeters. A source with no points is a file in data/hulls.
@(private = "file")
HullSource :: struct {
    name: string,
    points: []b3.Vec3,
    scale: f32,
}

@(private = "file") HULL_SOURCE_NAMES: [4]string = {"waterfall", "quad", "thin box", "axe.txt"}

@(private = "file") hull_points: [dynamic]b3.Vec3
@(private = "file") hull_hull: ^b3.HullData
@(private = "file") hull_source_index: i32
@(private = "file") hull_max_vertex_count: i32

@(private = "file")
hull_source :: proc(index: i32) -> HullSource {
    switch index {
    case 0: return {"waterfall", waterfall_points[:], 0.01}
    case 1: return {"quad", quad_points[:], 0.01}
    case 2: return {"thin box", thin_box_points[:], 0.01}
    }
    return {"axe.txt", nil, 1}
}

hull_crash_create :: proc(ctx: ^b3o.SampleContext) {
    hull_hull = nil
    hull_source_index = 3
    hull_max_vertex_count = b3.MAX_HULL_VERTICES
    hull_points = make([dynamic]b3.Vec3)

    hull_crash_load_points()
    hull_crash_create_hull()

    if !ctx.restart {
        hull_crash_frame_view(ctx)
    }
}

hull_crash_destroy :: proc(ctx: ^b3o.SampleContext) {
    if hull_hull != nil {
        b3.DestroyHull(hull_hull)
        hull_hull = nil
    }
    delete(hull_points)
    hull_points = nil
}

@(private = "file")
hull_crash_load_points :: proc() {
    source: HullSource = hull_source(hull_source_index)
    if source.points != nil {
        clear(&hull_points)
        append(&hull_points, ..source.points)
    } else {
        buffer: [128]u8
        path: string = shared.HullPath(source.name, buffer[:])
        _ = shared.LoadHullPoints(path, &hull_points)
    }

    for &point in hull_points {
        point = source.scale * point
    }

    // The reported failure used the point count as the limit
    hull_max_vertex_count = clamp(i32(len(hull_points)), 4, b3.MAX_HULL_VERTICES)
}

@(private = "file")
hull_crash_create_hull :: proc() {
    if hull_hull != nil {
        b3.DestroyHull(hull_hull)
        hull_hull = nil
    }

    count: i32 = i32(len(hull_points))
    if count >= 4 {
        hull_hull = b3.CreateHull(raw_data(hull_points), count, hull_max_vertex_count)
    }
}

@(private = "file")
hull_crash_frame_view :: proc(ctx: ^b3o.SampleContext) {
    if len(hull_points) == 0 {
        return
    }

    bounds: b3.AABB = b3.MakeAABB(hull_points[:], 0)
    radius: f32 = b3.Length(b3.AABB_Extents(bounds))
    b3o.SetView(ctx, 0, 15, max(3 * radius, 1), b3.AABB_Center(bounds))
}

hull_crash_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiCombo(ctx.ui, "Source", &hull_source_index, HULL_SOURCE_NAMES[:]) {
        hull_crash_load_points()
        hull_crash_create_hull()
        hull_crash_frame_view(ctx)
    }

    if b3o.UiSliderInt(ctx.ui, "Max Vertices", &hull_max_vertex_count, 4, b3.MAX_HULL_VERTICES) {
        hull_crash_create_hull()
    }
}

hull_crash_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "points = %d", len(hull_points))

    if hull_hull != nil {
        b3o.DrawTextLine(ctx, "hull: vertices = %d, edges = %d, faces = %d", hull_hull.vertexCount, hull_hull.edgeCount / 2, hull_hull.faceCount)
        b3o.DrawHull(b3.Transform_identity, hull_hull, b3o.MakeColor(.Yellow))
    } else {
        b3o.DrawTextLine(ctx, "hull creation failed")
        for point in hull_points {
            b3o.DrawPoint(point, 5, b3o.MakeColor(.White))
        }
    }

    b3o.DrawAxes(b3.Transform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Thin Slab Hull
// ------------------------------------------------------------------------------------------------
// Issue #225: hull of random points in a thin slab used to hang. Thin input may now fail and return null.

SLAB_POINT_COUNT :: 400

@(private = "file") slab_points: [SLAB_POINT_COUNT]b3.Vec3
@(private = "file") slab_hull: ^b3.HullData
@(private = "file") slab_point_set: i32
@(private = "file") slab_thickness: f32
// the C++ slider is logarithmic: this is its value as log10 of the thickness in centimeters
@(private = "file") slab_thickness_log: f32
@(private = "file") slab_max_vertex_count: i32

thin_slab_create :: proc(ctx: ^b3o.SampleContext) {
    slab_hull = nil
    slab_point_set = 0
    slab_thickness = 0.05
    slab_thickness_log = math.log10(100 * slab_thickness)
    slab_max_vertex_count = 32

    thin_slab_create_hull()

    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 20, b3.Vec3_zero)
    }
}

thin_slab_destroy :: proc(ctx: ^b3o.SampleContext) {
    if slab_hull != nil {
        b3.DestroyHull(slab_hull)
        slab_hull = nil
    }
}

@(private = "file")
slab_random :: proc(state: ^u32) -> f32 {
    state^ = state^ * 1664525 + 1013904223
    return f32(state^ >> 8) / 16777216
}

@(private = "file")
thin_slab_create_hull :: proc() {
    if slab_hull != nil {
        b3.DestroyHull(slab_hull)
        slab_hull = nil
    }

    // Point set zero is the one from the issue
    state: u32 = 12345 + u32(slab_point_set)
    for i in 0 ..< SLAB_POINT_COUNT {
        slab_points[i].x = slab_random(&state) * 10 - 5
        slab_points[i].y = (slab_random(&state) - 0.5) * slab_thickness
        slab_points[i].z = slab_random(&state) * 10 - 5
    }

    slab_hull = b3.CreateHull(raw_data(slab_points[:]), SLAB_POINT_COUNT, slab_max_vertex_count)
}

thin_slab_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSliderInt(ctx.ui, "Point Set", &slab_point_set, 0, 99) {
        thin_slab_create_hull()
    }

    // 0.01 cm .. 100 cm as 10^-2 .. 10^2
    if b3o.UiSlider(ctx.ui, "Thickness log10(cm)", &slab_thickness_log, -2, 2) {
        slab_thickness = 0.01 * math.pow(f32(10), slab_thickness_log)
        thin_slab_create_hull()
    }
    b3o.UiLabelf(ctx.ui, "thickness %.2f cm", 100 * slab_thickness)

    if b3o.UiSliderInt(ctx.ui, "Max Vertices", &slab_max_vertex_count, 4, b3.MAX_HULL_VERTICES) {
        thin_slab_create_hull()
    }
}

thin_slab_render :: proc(ctx: ^b3o.SampleContext) {
    if slab_hull != nil {
        b3o.DrawTextLine(ctx, "hull: vertices = %d, edges = %d, faces = %d", slab_hull.vertexCount, slab_hull.edgeCount / 2, slab_hull.faceCount)
    } else {
        b3o.DrawTextLine(ctx, "hull creation failed")
    }

    b3o.DrawGroundGrid(20)

    if slab_hull != nil {
        b3o.DrawHull(b3.Transform_identity, slab_hull, b3o.MakeColor(.Yellow))
    }

    point_color: b3.HexColor = .White if slab_hull != nil else .Red
    for i in 0 ..< SLAB_POINT_COUNT {
        b3o.DrawPoint(slab_points[i], 5, b3o.MakeColor(point_color))
    }

    b3o.DrawAxes(b3.Transform_identity, 1)
}
