// Port of box3d/samples/sample_manifold.cpp: GhostOracle
package box3d_sample_manifold

import "core:fmt"
import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

// Separated poses judged against the union of the triangles, see shared/ghost_oracle.odin. Pose N of a scene is the pose N the MeshGhostOracle unit
// test runs, so a failure index from the test replays here.

ORACLE_SEARCH_COUNT :: 5000
ORACLE_OWNED_COLOR :: b3.HexColor.LimeGreen
ORACLE_DOMINATED_COLOR :: b3.HexColor.DimGray
// Indexed by OracleVerdict
ORACLE_VERDICT_COLORS: [shared.OracleVerdict]b3.HexColor = {
    .Face = .DodgerBlue,
    .Feature = .Cyan,
    .Shared = .Silver,
    .Ghost = .Red,
}

Oracle :: struct {
    mesh: ^b3.MeshData,
    scene: i32,
    pose_index: i32,
    handle_ghosts: bool,
    valid: bool,
    pose: shared.OraclePose,

    scanned: bool,
    scan: shared.OracleScan,

    searching: bool,
    search_ghost: bool,
    search_start: int,
    search_index: int,
    search_pose: shared.OraclePose,
    status_buffer: [128]u8,
    status: string,
}

oracle: Oracle

oracle_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 25, 5, {0, 0.2, 0})
    }

    oracle = {}
    oracle.handle_ghosts = true
    oracle_load_scene(.Flat)
}

oracle_destroy :: proc(ctx: ^b3o.SampleContext) {
    if oracle.mesh != nil {
        b3.DestroyMesh(oracle.mesh)
        oracle.mesh = nil
    }
}

oracle_load_scene :: proc(scene: shared.OracleScene) {
    if oracle.mesh != nil {
        b3.DestroyMesh(oracle.mesh)
    }

    oracle.scene = i32(scene)
    oracle.mesh = shared.CreateOracleMesh(scene)
    oracle.scanned = false
    oracle.searching = false
    oracle_evaluate()
}

oracle_evaluate :: proc() {
    oracle.valid = shared.EvaluateOraclePose(&oracle.pose, oracle.mesh, shared.OracleScene(oracle.scene), int(oracle.pose_index))
}

oracle_shown :: proc() -> ^shared.OracleResult {
    return &oracle.pose.handled if oracle.handle_ghosts else &oracle.pose.raw
}

oracle_set_status :: proc(format: string, args: ..any) {
    oracle.status = fmt.bprintf(oracle.status_buffer[:], format, ..args)
}

oracle_start_search :: proc(ghost_search: bool) {
    oracle.searching = true
    oracle.search_ghost = ghost_search
    oracle.search_start = int(oracle.pose_index)
    oracle.search_index = int(oracle.pose_index) + 1
}

// A pose costs up to 21 GJK sweeps of the mesh and most searches find nothing, so the search takes a time slice per frame
oracle_update_search :: proc() {
    ticks: u64 = b3.GetTicks()
    end: int = oracle.search_start + ORACLE_SEARCH_COUNT
    for oracle.search_index <= end && b3.GetMilliseconds(ticks) < 8 {
        index: int = oracle.search_index
        oracle.search_index += 1

        if !shared.EvaluateOraclePose(&oracle.search_pose, oracle.mesh, shared.OracleScene(oracle.scene), index) { continue }

        result: ^shared.OracleResult = &oracle.search_pose.handled if oracle.handle_ghosts else &oracle.search_pose.raw
        found: bool = result.ghost_count > 0 if oracle.search_ghost else shared.IsOracleCullingMiss(&oracle.search_pose)
        if found {
            oracle.pose = oracle.search_pose
            oracle.pose_index = i32(index)
            oracle.valid = true
            oracle.searching = false
            oracle_set_status("found pose %d", index)
            return
        }
    }

    if oracle.search_index > end {
        oracle.searching = false
        oracle_set_status("none in poses %d to %d", oracle.search_start + 1, end)
    } else {
        oracle_set_status("searching poses %d to %d, at %d", oracle.search_start + 1, end, oracle.search_index)
    }
}

oracle_cancel_search :: proc() {
    oracle.searching = false
    oracle.status = ""
}

oracle_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if oracle.searching {
        oracle_update_search()
    }
}

// FrameSelection: the camera looks at the box of the pose
oracle_frame :: proc(ctx: ^b3o.SampleContext) {
    if !oracle.valid { return }
    bounds: b3.AABB = b3.ComputeHullAABB(&oracle.pose.box.base, oracle.pose.transform)
    center: b3.Vec3 = 0.5 * (bounds.lowerBound + bounds.upperBound)
    extent: b3.Vec3 = 0.5 * (bounds.upperBound - bounds.lowerBound)
    ctx.camera.pivot = center
    b3o.CameraSetOrbit(&ctx.camera, ctx.camera.yaw, ctx.camera.pitch, max(3 * b3.Length(extent), 0.5))
}

oracle_render :: proc(ctx: ^b3o.SampleContext) {
    result: ^shared.OracleResult = oracle_shown()
    reference: ^shared.OracleReference = &oracle.pose.reference

    b3o.DrawTextLine(ctx, "%s, pose %d, ghost handling %s", shared.ORACLE_SCENE_NAMES[shared.OracleScene(oracle.scene)], oracle.pose_index, "on" if oracle.handle_ghosts else "off")
    if !oracle.valid {
        b3o.DrawTextLine(ctx, "no separated pose at this index")
    } else {
        b3o.DrawTextLine(ctx, "distance %.2f mm", 1000 * reference.distance)
        b3o.DrawTextLine(ctx, "ghost manifolds %d", result.ghost_count)
        if result.missed {
            culling_miss: bool = oracle.handle_ghosts && shared.IsOracleCullingMiss(&oracle.pose)
            b3o.DrawTextLine(ctx, "closest pair missed%s", ", by ghost handling" if culling_miss else "")
        }
    }

    if oracle.scanned {
        b3o.DrawTextLine(ctx, "scan of %d poses: %d separated, ghost poses %d unhandled and %d handled, %d misses by handling", shared.ORACLE_SCAN_POSES, oracle.scan.valid_count, oracle.scan.raw_ghost_poses, oracle.scan.ghost_poses, oracle.scan.missed_poses)
    }

    if len(oracle.status) > 0 {
        b3o.DrawTextLine(ctx, "%s", oracle.status)
    }

    vertices: [^]b3.Vec3 = b3.GetMeshVertices(oracle.mesh)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(oracle.mesh)
    for i in 0 ..< int(oracle.mesh.triangleCount) {
        a: b3.Vec3 = vertices[triangles[i].index1]
        b: b3.Vec3 = vertices[triangles[i].index2]
        c: b3.Vec3 = vertices[triangles[i].index3]
        b3o.DrawTriangle(b3.WorldTransform_identity, a, b, c, b3o.MakeColor(.DarkSlateGray))

        corners: [3]b3.Vec3 = {a, b, c}
        for k in 0 ..< 3 {
            b3o.DrawLine(corners[k], corners[k + 1 if k < 2 else 0], b3o.MakeColor(.Gray))
        }
    }

    b3o.DrawAxes(b3.WorldTransform_identity, 0.25)

    if !oracle.valid { return }

    b3o.DrawHull(oracle.pose.transform, &oracle.pose.box.base, b3o.MakeColor(.Green))

    speculative_distance: f32 = b3.SPECULATIVE_DISTANCE()
    for i in 0 ..< reference.pair_count {
        pair: ^shared.OraclePair = &reference.pairs[i]
        if pair.distance > speculative_distance { continue }

        if pair.owned {
            b3o.DrawLineEx(pair.mesh_point, pair.hull_point, b3o.MakeColor(ORACLE_OWNED_COLOR), 3, .Pixels, .Dim)
            b3o.DrawPoint(pair.mesh_point, 8, b3o.MakeColor(ORACLE_OWNED_COLOR))
        } else {
            b3o.DrawLine(pair.mesh_point, pair.hull_point, b3o.MakeColor(ORACLE_DOMINATED_COLOR))
        }
    }

    b3o.DrawPoint(reference.closest_mesh_point, 12, b3o.MakeColor(.White))

    length: f32 = 0.15 * b3.GetLengthUnitsPerMeter()
    for i in 0 ..< result.point_count {
        point: ^shared.OraclePoint = &result.points[i]
        origin: b3.Vec3 = point.mesh_point
        color: b3o.Vec4 = b3o.MakeColor(ORACLE_VERDICT_COLORS[point.verdict])
        b3o.DrawArrow(origin, origin + length * point.normal, color)
        b3o.DrawPoint(origin, 8, color)
        b3o.DrawString3D(origin, color, "  t%d %.1f mm", point.triangle_index, 1000 * point.separation)
    }
}

hex_to_ui :: proc(hex: b3.HexColor) -> b3o.Color {
    v: u32 = u32(hex)
    return {u8(v >> 16), u8(v >> 8), u8(v), 255}
}

oracle_controls :: proc(ctx: ^b3o.SampleContext) {
    scene: i32 = oracle.scene
    names: [shared.ORACLE_SCENE_COUNT]string
    for s in shared.OracleScene {
        names[int(s)] = shared.ORACLE_SCENE_NAMES[s]
    }
    if b3o.UiCombo(ctx.ui, "Scene", &scene, names[:]) {
        oracle.status = ""
        oracle_load_scene(shared.OracleScene(scene))
    }

    if b3o.UiInputInt(ctx.ui, "Pose", &oracle.pose_index) {
        oracle.pose_index = max(oracle.pose_index, 0)
        oracle_cancel_search()
        oracle_evaluate()
    }

    // The search judges the shown result, so it does not survive a switch
    if b3o.UiCheckbox(ctx.ui, "Ghost Handling", &oracle.handle_ghosts) {
        oracle_cancel_search()
    }

    if oracle.searching {
        if b3o.UiButton(ctx.ui, "Cancel Search") {
            oracle_cancel_search()
        }
    } else {
        if b3o.UiButton(ctx.ui, "Next Ghost") {
            oracle_start_search(true)
        }
        if b3o.UiButton(ctx.ui, "Next Miss") {
            oracle_start_search(false)
        }
    }

    if b3o.UiButton(ctx.ui, "Scan") {
        oracle.scan = shared.ScanGhostOracle(oracle.mesh, shared.OracleScene(oracle.scene), shared.ORACLE_SCAN_POSES)
        oracle.scanned = true
    }
    if b3o.UiButton(ctx.ui, "Frame") {
        oracle_frame(ctx)
    }

    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_OWNED_COLOR), "union contact")
    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_DOMINATED_COLOR), "dominated pair")
    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_VERDICT_COLORS[.Face]), "face")
    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_VERDICT_COLORS[.Feature]), "edge or vertex")
    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_VERDICT_COLORS[.Shared]), "shared")
    b3o.UiText(ctx.ui, hex_to_ui(ORACLE_VERDICT_COLORS[.Ghost]), "ghost")
}

