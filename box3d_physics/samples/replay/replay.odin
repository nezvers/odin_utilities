// Port of box3d/samples/sample_replay.cpp: plays back a .b3rec recording with the keyframe player of Box3D (RegisterReplay "Replay" / "Viewer").
//
// The player owns the replayed world, the base sample world stays empty. Picking only reads the world (a drag joint would make the replay diverge).
//
// not ported: the file menu and the file dialog (the recording is the constant REPLAY_FILE, `-define:BOX3D_REPLAY_FILE=path`; without it the sample
// shows a status line and runs on an empty world), the Load popup with the keyframe pre-generation progress bar (the ring fills while playing,
// as after a restart in C++), the Outline window (scene tree) and the whole-recording query search index (a query is picked with a slider of the
// current frame instead), joint selection, the contact list of the detail pane, the Z-up view, the silhouette outline of the selection (the AABB of the
// selected shape is drawn), the replay worker count slider (the host world runs one worker) and the Timeline tab of the metrics drawer (the
// transport, speed, loop, sub-step and scrubber are in the controls panel).
package box3d_sample_replay

import b3 "vendor:box3d"
import b3o "../.."
import "core:fmt"
import "core:math"
import "core:os"

REPLAY_FILE :: #config(BOX3D_REPLAY_FILE, "")

// Defaults of the C++ context (replayKeyframeBudgetMB, replayKeyframeMinInterval)
KEYFRAME_BUDGET_MB :: 512
KEYFRAME_MIN_INTERVAL :: 16
WORKER_COUNT :: 1

// The C++ detail pane lists every shape of a body; a body of a recording has far fewer than this
MAX_BODY_SHAPES :: 256

@(init)
register_replay :: proc "contextless" () {
    b3o.RegisterSample({category = "Replay", name = "Viewer", custom_mouse = true, create = replay_create, step = replay_step, render = replay_render, controls = replay_controls, keyboard = replay_keyboard, mouse_down = replay_mouse_down, destroy = replay_destroy, custom_step = true})
}

SelectionKind :: enum {
    None,
    Shape,
}

@(private = "file")
player: ^b3.RecPlayer
// player owned world we draw and pick; separate from the empty base world
@(private = "file")
replay_world: b3.WorldId
// cached at load for the readout and the camera framing
@(private = "file")
info: b3.RecPlayerInfo
@(private = "file")
status: string
@(private = "file")
speed_index: i32
@(private = "file")
frame_accumulator: f32
@(private = "file")
loop: bool
// single step parks at a frame's pre-integration pose when it spawns bodies
@(private = "file")
sub_step_on_create: bool
@(private = "file")
draw_all_queries: bool
@(private = "file")
follow_selection: bool
@(private = "file")
scrub_frame: i32
// selection by creation ordinal so it survives a backward seek that rebuilds the world
@(private = "file")
sel_kind: SelectionKind
@(private = "file")
sel_body_ordinal: int
@(private = "file")
sel_slot: int
// the pinned query of the current frame, -1 for none
@(private = "file")
sel_query: i32
@(private = "file")
shape_buffer: [MAX_BODY_SHAPES]b3.ShapeId

@(private = "file")
SPEED_NAMES := [5]string{"0.25x", "0.5x", "1x", "2x", "4x"}
@(private = "file")
SPEED_VALUES := [5]f32{0.25, 0.5, 1, 2, 4}

@(private = "file")
BODY_TYPE_NAMES := #partial [b3.BodyType]string {
    .staticBody = "static",
    .kinematicBody = "kinematic",
    .dynamicBody = "dynamic",
}

replay_create :: proc(ctx: ^b3o.SampleContext) {
    player = nil
    replay_world = b3.nullWorldId
    info = {}
    speed_index = 2
    frame_accumulator = 0
    loop = false
    sub_step_on_create = false
    draw_all_queries = false
    follow_selection = false
    scrub_frame = 0
    sel_kind = .None
    sel_body_ordinal = -1
    sel_slot = -1
    sel_query = -1
    status = ""

    if !ctx.restart {
        b3o.SetView(ctx, 30, 22, 14, {0, 2, 0})
    }

    when REPLAY_FILE != "" {
        create_player(ctx)
        if player != nil {
            ctx.pause = true
        }
    } else {
        status = "Open recording from Replay menu (set BOX3D_REPLAY_FILE)"
    }
}

replay_destroy :: proc(ctx: ^b3o.SampleContext) {
    // the player owns a world with debug shapes: it goes before the base world of the host
    close_player()
}

@(private = "file")
close_player :: proc() {
    if player != nil {
        b3.RecPlayer_Destroy(player)
        player = nil
    }
    replay_world = b3.nullWorldId
    sel_kind = .None
    sel_body_ordinal = -1
    sel_slot = -1
    sel_query = -1
}

// Load REPLAY_FILE into a fresh player and adopt its world. Sets `status` on any failure: missing file, bad header, or deserialization error.
@(private = "file")
create_player :: proc(ctx: ^b3o.SampleContext) {
    close_player()

    if len(REPLAY_FILE) == 0 {
        status = "Open recording from Replay menu"
        return
    }

    // The player copies the bytes, so the recording can be freed right away
    data, read_error := os.read_entire_file(REPLAY_FILE, context.allocator)
    if read_error == nil && len(data) > 0 {
        player = b3.RecPlayer_Create(raw_data(data), i32(len(data)), WORKER_COUNT)
    }
    delete(data)

    frame_accumulator = 0

    if player == nil {
        info = {}
        status = "failed to open file"
        return
    }

    // Honor the keyframe policy before any stepping captures keyframes.
    b3.RecPlayer_SetKeyframePolicy(player, KEYFRAME_BUDGET_MB * 1024 * 1024, KEYFRAME_MIN_INTERVAL)

    // Wire the renderer's debug-shape callbacks into the player's world. Without them the replay world has no mesh handles and draws nothing.
    // This rebuilds the world and rewinds to frame 0, so adopt the world id afterward.
    def_template: b3.WorldDef = b3.DefaultWorldDef()
    b3o.DebugShapesAttach(&def_template)
    b3.RecPlayer_SetDebugShapeCallbacks(player, def_template.createDebugShape, def_template.destroyDebugShape, def_template.userDebugShapeContext)

    replay_world = b3.RecPlayer_GetWorldId(player)
    info = b3.RecPlayer_GetInfo(player)
    status = "loaded"

    // Frame the recorded motion on a fresh open. A restart keeps the user's current camera.
    if !ctx.restart {
        frame_recording(ctx)
    }
}

// Fit the view to the recorded bounds. An empty extent means an older recording with no bounds record, so leave the default view.
@(private = "file")
frame_recording :: proc(ctx: ^b3o.SampleContext) {
    if player == nil {
        return
    }

    extent: b3.Vec3 = info.bounds.upperBound - info.bounds.lowerBound
    if extent.x > 0 || extent.y > 0 || extent.z > 0 {
        center: b3.Vec3 = b3.AABB_Center(info.bounds)
        // distance at which the bounding sphere fits the vertical field of view (a 0.75 margin like the C++ Frame call)
        radius: f32 = b3.Length(0.5 * extent) / (0.75 * math.sin(0.5 * ctx.camera.fov))
        b3o.SetView(ctx, ctx.home_yaw, ctx.home_pitch, min(radius, 0.75 * b3o.CAMERA_MAX_DISTANCE), center)
    }
}

// Advance one recorded step and keep the world pointer current (stable forward, refreshed cheaply). Staged first parks at a frame's
// pre-integration pose when it spawns bodies, so the creation transform is drawn before the solver moves them; the next advance runs the step.
@(private = "file")
advance_one :: proc(staged: bool) {
    if staged {
        b3.RecPlayer_SubStepFrame(player)
    } else {
        _ = b3.RecPlayer_StepFrame(player)
    }
    replay_world = b3.RecPlayer_GetWorldId(player)
}

// Jump to a recorded frame. Rewinds through the nearest keyframe, so a backward hop costs the re-simulation from there.
@(private = "file")
seek_to :: proc(frame: i32) {
    b3.RecPlayer_SeekFrame(player, frame)
    replay_world = b3.RecPlayer_GetWorldId(player)
    frame_accumulator = 0
}

// `,` steps backward. Forward is the global single step on `.` so it works in every sample. Shift moves five frames. Esc drops the selection.
replay_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if player == nil || b3o.InputControl(ctx.input) || b3o.InputAlt(ctx.input) {
        return
    }

    #partial switch key {
    case .ESCAPE:
        sel_kind = .None
    case .COMMA:
        back: i32 = 5 if b3o.InputShift(ctx.input) else 1
        seek_to(b3.RecPlayer_GetFrame(player) - back)
        ctx.pause = true
    }
}

// The step of the C++ sample replaces the base Step(): playback, then the replay world is drawn
replay_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if player == nil {
        // an empty base world, stepped and drawn as the base class does
        b3o.SampleStep(ctx)
        return
    }

    if ctx.single_step > 0 {
        // Stepping takes over from playback, like the transport buttons.
        ctx.single_step = max(0, ctx.single_step - 1)
        ctx.pause = true
        if !b3.RecPlayer_IsAtEnd(player) {
            advance_one(sub_step_on_create)
        }
        frame_accumulator = 0
    } else if !ctx.pause {
        // Speed scales recorded steps per display frame.
        frame_accumulator += SPEED_VALUES[speed_index]
        for frame_accumulator >= 1 {
            frame_accumulator -= 1
            if b3.RecPlayer_IsAtEnd(player) {
                if loop {
                    b3.RecPlayer_Restart(player)
                    replay_world = b3.RecPlayer_GetWorldId(player)
                } else {
                    frame_accumulator = 0
                    break
                }
            }
            advance_one(false)
        }
    }

    // Keep the info panel "step N" line on the replay frame.
    ctx.step_count = int(b3.RecPlayer_GetFrame(player))

    if b3.IS_NULL(replay_world) {
        return
    }

    // Retarget after the frame advances so the follow reads the pose about to be drawn
    if follow_selection {
        position: b3.Pos
        if follow_target(&position) {
            ctx.camera.pivot = position
        }
    }

    // Draw the replay world through the same debug draw the live samples use
    ctx.debug_draw.drawingBounds = {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}
    b3.World_Draw(replay_world, &ctx.debug_draw, b3.DEFAULT_MASK_BITS)

    // Overlay query geometry and recorded hits on top of the world. The toggle draws every recorded query, otherwise just the selected one.
    query_count: i32 = b3.RecPlayer_GetFrameQueryCount(player)
    if sel_query >= query_count {
        sel_query = -1
    }
    if draw_all_queries {
        // Draw all, emphasizing the selected one so it stands out from the crowd.
        b3.RecPlayer_DrawFrameQueries(player, &ctx.debug_draw, -1, sel_query)
    } else if sel_query >= 0 {
        b3.RecPlayer_DrawFrameQueries(player, &ctx.debug_draw, sel_query, sel_query)
    }
}

replay_render :: proc(ctx: ^b3o.SampleContext) {
    if player == nil {
        // nothing is replayed: an empty scene still shows the axes and the ground grid
        b3o.DrawGroundGrid(10)
        b3o.DrawAxes(b3.Transform{b3.Vec3_zero, b3.Quat_identity}, 2)
        b3o.DrawTextLine(ctx, "%s", status)
        return
    }

    // The silhouette outline of C++ is replaced by the box of the selected shape
    if sel_kind == .Shape {
        shape: b3.ShapeId = selected_shape()
        if b3.Shape_IsValid(shape) {
            b3o.DrawBounds(b3.Shape_GetAABB(shape), 0, b3o.MakeColor(.Yellow))
        }
    }
}

// Selection resolution. The selection is stored as creation ordinals so it survives a backward seek that rebuilds the world. Each frame the
// ordinal maps back to a live id, or to null when that object does not exist at the current frame.
@(private = "file")
selected_body :: proc() -> b3.BodyId {
    if player == nil || sel_body_ordinal < 0 {
        return b3.nullBodyId
    }
    return b3.RecPlayer_GetBodyId(player, i32(sel_body_ordinal))
}

// Every shape on a body, up to MAX_BODY_SHAPES
@(private = "file")
body_shapes :: proc(body: b3.BodyId) -> []b3.ShapeId {
    count: i32 = min(b3.Body_GetShapeCount(body), MAX_BODY_SHAPES)
    if count <= 0 {
        return nil
    }
    _ = b3.Body_GetShapes(body, raw_data(shape_buffer[:]), count)
    return shape_buffer[:count]
}

@(private = "file")
selected_shape :: proc() -> b3.ShapeId {
    body: b3.BodyId = selected_body()
    if sel_kind != .Shape || !b3.Body_IsValid(body) {
        return b3.nullShapeId
    }
    shapes: []b3.ShapeId = body_shapes(body)
    if sel_slot >= 0 && sel_slot < len(shapes) {
        return shapes[sel_slot]
    }
    return b3.nullShapeId
}

@(private = "file")
find_body_ordinal :: proc(body: b3.BodyId) -> int {
    count: i32 = b3.RecPlayer_GetBodyCount(player)
    for i in 0 ..< count {
        if b3.RecPlayer_GetBodyId(player, i) == body {
            return int(i)
        }
    }
    return -1
}

// Map a picked shape back to its body ordinal and shape slot. A null shape clears the selection.
@(private = "file")
select_shape :: proc(shape: b3.ShapeId) {
    if b3.IS_NULL(shape) {
        sel_kind = .None
        return
    }
    body: b3.BodyId = b3.Shape_GetBody(shape)
    ordinal: int = find_body_ordinal(body)
    if ordinal < 0 {
        sel_kind = .None
        return
    }
    shapes: []b3.ShapeId = body_shapes(body)
    slot: int = -1
    for candidate, i in shapes {
        if candidate == shape {
            slot = i
            break
        }
    }
    sel_kind = .Shape
    sel_body_ordinal = ordinal
    sel_slot = slot
}

// Where the follow cam should sit this frame: the body's center of mass. False when the selection resolves to nothing at this frame
@(private = "file")
follow_target :: proc(position: ^b3.Pos) -> bool {
    if player == nil {
        return false
    }

    if sel_kind == .None {
        // a pinned query tracks the center of its recorded bounds
        if sel_query >= 0 {
            aabb: b3.AABB = b3.RecPlayer_GetFrameQuery(player, sel_query).aabb
            if b3.IsValidAABB(aabb) {
                position^ = b3.ToPos(b3.AABB_Center(aabb))
                return true
            }
        }
        return false
    }

    body: b3.BodyId = selected_body()
    if !b3.Body_IsValid(body) {
        return false
    }

    position^ = b3.Body_GetWorldCenter(body)
    return true
}

// Left click selects a shape to inspect by its creation ordinal, so the selection survives a backward seek that rebuilds the world. Picking only
// reads the world, it never creates the drag joint the base sample does, so the replay is not mutated.
replay_mouse_down :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    if button != .LEFT || b3.IS_NULL(replay_world) || player == nil {
        return
    }
    if b3o.InputShift(ctx.input) || b3o.InputControl(ctx.input) || b3o.InputAlt(ctx.input) {
        return
    }

    origin, direction := b3o.CameraPickRay(&ctx.camera, point)
    result: b3.RayResult = b3.World_CastRayClosest(replay_world, origin, direction * 2000, b3.DefaultQueryFilter())
    select_shape(result.shapeId if result.hit else b3.nullShapeId)
}

// ------------------------------------------------------------------------------------------------
// Controls: info panel, transport and detail
// ------------------------------------------------------------------------------------------------

replay_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui

    if player == nil {
        b3o.UiLabelf(ui, "%s", status)
        return
    }

    b3o.UiCheckbox(ui, "Draw All Queries", &draw_all_queries)
    b3o.UiCheckbox(ui, "Follow Selection", &follow_selection)

    if b3.RecPlayer_HasDiverged(player) {
        b3o.UiText(ui, {255, 80, 80, 255}, "****DIVERGED****")
    }

    frame: i32 = b3.RecPlayer_GetFrame(player)
    phase_tag: string = ""
    if b3.RecPlayer_IsAtEnd(player) {
        phase_tag = "  (end)"
    } else if b3.RecPlayer_IsAtPreStep(player) {
        phase_tag = "  (pre-step)"
    }
    b3o.UiLabelf(ui, "Frame %d / %d%s", frame, info.frameCount, phase_tag)

    transport(ctx, frame)

    b3o.UiCombo(ui, "Speed", &speed_index, SPEED_NAMES[:])
    b3o.UiCheckbox(ui, "Loop", &loop)

    // Single-step parks at a frame's pre-integration pose when it spawns bodies, so a new body shows at its creation transform before the solver
    // moves it. Forward single-step only.
    b3o.UiCheckbox(ui, "Sub-step spawns", &sub_step_on_create)

    mb: f64 = f64(b3.RecPlayer_GetKeyframeBytes(player)) / (1024 * 1024)
    b3o.UiLabelf(ui, "keyframe spacing %d frames, %.1f MB", b3.RecPlayer_GetKeyframeInterval(player), mb)

    // Scrubber seeks both directions; backward uses the keyframe ring.
    scrub_frame = frame
    if b3o.UiSliderInt(ui, "Frame", &scrub_frame, 0, max(info.frameCount, 1)) {
        seek_to(scrub_frame)
        ctx.pause = true
    }

    divergeFrame: i32 = b3.RecPlayer_GetDivergeFrame(player)
    hz: f32 = 1 / info.timeStep if info.timeStep > 0 else 0
    counters: b3.Counters = b3.World_GetCounters(replay_world)
    b3o.UiLabelf(ui, "%.0f Hz, %d sub-steps", hz, info.subStepCount)
    if info.lengthScale > 0 {
        b3o.UiLabelf(ui, "%g units/m", info.lengthScale)
    }
    b3o.UiLabelf(ui, "bodies %d  shapes %d  contacts %d  joints %d", counters.bodyCount, counters.shapeCount, counters.contactCount, counters.jointCount)
    if divergeFrame >= 0 {
        b3o.UiText(ui, {255, 80, 80, 255}, "diverged at frame %d", divergeFrame)
    }

    // the query of this frame to inspect (the C++ outline tree picks it)
    query_count: i32 = b3.RecPlayer_GetFrameQueryCount(player)
    if query_count > 0 {
        shown: i32 = sel_query + 1
        if b3o.UiSliderInt(ui, "Query", &shown, 0, query_count) {
            sel_query = shown - 1
        }
    }

    b3o.UiSpace(ui)
    b3o.UiText(ui, b3o.UI_COLOR_TITLE, "Detail")
    detail(ctx)
}

// Transport row. Play is shown while paused, Pause while playing.
@(private = "file")
transport :: proc(ctx: ^b3o.SampleContext, frame: i32) {
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiButton(ui, "|<  to start") {
        seek_to(0)
    }
    if b3o.UiButton(ui, "<  step back") {
        seek_to(frame - 1)
        ctx.pause = true
    }
    if ctx.pause {
        if b3o.UiButton(ui, "Play") {
            ctx.pause = false
        }
    } else {
        if b3o.UiButton(ui, "Pause") {
            ctx.pause = true
        }
    }
    if b3o.UiButton(ui, ">  step forward") {
        // Staged forward keeps the creation-pose park reachable and resumes it; a plain seek always lands on a whole frame and would skip
        // past the pre-step.
        if sub_step_on_create {
            advance_one(true)
            frame_accumulator = 0
        } else {
            seek_to(frame + 1)
        }
        ctx.pause = true
    }
    if b3o.UiButton(ui, ">|  to end") {
        seek_to(info.frameCount)
    }
}

@(private = "file")
detail :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui

    if sel_kind == .None && sel_query < 0 {
        b3o.UiLabel(ui, "Click a shape in the view.")
        if b3.IS_NON_NULL(replay_world) {
            g: b3.Vec3 = b3.World_GetGravity(replay_world)
            b3o.UiLabelf(ui, "gravity (%.2f, %.2f, %.2f)", g.x, g.y, g.z)
        }
        return
    }

    if sel_query >= 0 {
        query_detail(ctx)
    }

    if sel_kind == .None {
        return
    }

    body: b3.BodyId = selected_body()
    if !b3.Body_IsValid(body) {
        b3o.UiLabel(ui, "Not present at this frame.")
        return
    }

    body_detail(ctx, body)
    shape: b3.ShapeId = selected_shape()
    if b3.Shape_IsValid(shape) {
        shape_detail(ctx, shape)
    }
}

@(private = "file")
body_detail :: proc(ctx: ^b3o.SampleContext, body: b3.BodyId) {
    ui: ^b3o.Ui = ctx.ui

    name: cstring = b3.Body_GetName(body)
    xf: b3.WorldTransform = b3.Body_GetTransform(body)
    v: b3.Vec3 = b3.Body_GetLinearVelocity(body)
    w: b3.Vec3 = b3.Body_GetAngularVelocity(body)
    spin, _ := b3.GetAxisAngle(xf.q)

    b3o.UiText(ui, b3o.UI_COLOR_TITLE, "Body")
    b3o.UiLabelf(ui, "id      %d", body.index1)
    b3o.UiLabelf(ui, "name    %s", name if name != nil && name != "" else "(none)")
    b3o.UiLabelf(ui, "type    %s", BODY_TYPE_NAMES[b3.Body_GetType(body)])
    b3o.UiLabelf(ui, "pos     (%.3f, %.3f, %.3f)", xf.p.x, xf.p.y, xf.p.z)
    b3o.UiLabelf(ui, "spin    %.1f deg", spin * b3.RAD_TO_DEG)
    b3o.UiLabelf(ui, "vel     (%.3f, %.3f, %.3f)", v.x, v.y, v.z)
    b3o.UiLabelf(ui, "omega   (%.3f, %.3f, %.3f)", w.x, w.y, w.z)
    b3o.UiLabelf(ui, "speed   %.3f  spin rate %.3f", b3.Length(v), b3.Length(w))
    b3o.UiLabelf(ui, "mass    %.4g kg", b3.Body_GetMass(body))
    b3o.UiLabelf(ui, "awake   %s", "yes" if b3.Body_IsAwake(body) else "no")
    b3o.UiLabelf(ui, "enabled %s", "yes" if b3.Body_IsEnabled(body) else "no")
    b3o.UiLabelf(ui, "bullet  %s", "yes" if b3.Body_IsBullet(body) else "no")
    b3o.UiLabelf(ui, "gravity scale %.2f", b3.Body_GetGravityScale(body))
    b3o.UiLabelf(ui, "shapes %d  joints %d", b3.Body_GetShapeCount(body), b3.Body_GetJointCount(body))
}

@(private = "file")
shape_type_name :: proc(type: b3.ShapeType) -> string {
    #partial switch type {
    case .sphereShape: return "sphere"
    case .capsuleShape: return "capsule"
    case .hullShape: return "hull"
    case .meshShape: return "mesh"
    case .heightShape: return "height field"
    case .compoundShape: return "compound"
    }
    return "?"
}

@(private = "file")
shape_detail :: proc(ctx: ^b3o.SampleContext, shape: b3.ShapeId) {
    ui: ^b3o.Ui = ctx.ui

    b3o.UiText(ui, b3o.UI_COLOR_TITLE, "Shape")
    b3o.UiLabelf(ui, "id      %d", shape.index1)
    b3o.UiLabelf(ui, "type    %s", shape_type_name(b3.Shape_GetType(shape)))
    f: b3.Filter = b3.Shape_GetFilter(shape)
    b3o.UiLabelf(ui, "category 0x%016x", f.categoryBits)
    b3o.UiLabelf(ui, "mask     0x%016x", f.maskBits)
    b3o.UiLabelf(ui, "group    %d", f.groupIndex)
    b3o.UiLabelf(ui, "density  %.3g", b3.Shape_GetDensity(shape))
    b3o.UiLabelf(ui, "friction %.3g", b3.Shape_GetFriction(shape))
    b3o.UiLabelf(ui, "restitution %.3g", b3.Shape_GetRestitution(shape))
    b3o.UiLabelf(ui, "sensor   %s", "yes" if b3.Shape_IsSensor(shape) else "no")
    mat: b3.SurfaceMaterial = b3.Shape_GetSurfaceMaterial(shape)
    b3o.UiLabelf(ui, "custom color 0x%06x", mat.customColor)
    aabb: b3.AABB = b3.Shape_GetAABB(shape)
    b3o.UiLabelf(ui, "aabb (%.2f, %.2f, %.2f)", aabb.lowerBound.x, aabb.lowerBound.y, aabb.lowerBound.z)
    b3o.UiLabelf(ui, "     (%.2f, %.2f, %.2f)", aabb.upperBound.x, aabb.upperBound.y, aabb.upperBound.z)
}

@(private = "file")
query_type_name :: proc(type: b3.RecQueryType) -> string {
    #partial switch type {
    case .OverlapAABB: return "overlap AABB"
    case .OverlapShape: return "overlap shape"
    case .CastRay: return "cast ray"
    case .CastShape: return "cast shape"
    case .CastRayClosest: return "cast ray closest"
    case .CastMover: return "cast mover"
    case .CollideMover: return "collide mover"
    }
    return "?"
}

// Detail for the pinned recorded query: type, filter, origin, sweep, and the recorded hit shapes.
@(private = "file")
query_detail :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui

    q: b3.RecQueryInfo = b3.RecPlayer_GetFrameQuery(player, sel_query)
    b3o.UiText(ui, b3o.UI_COLOR_TITLE, "Query")
    if q.name != nil {
        b3o.UiLabelf(ui, "label    %s", q.name)
    }
    if q.id != 0 {
        b3o.UiLabelf(ui, "id       %d", q.id)
    }
    b3o.UiLabelf(ui, "type     %s", query_type_name(q.type))
    b3o.UiLabelf(ui, "category 0x%016x", q.filter.categoryBits)
    b3o.UiLabelf(ui, "mask     0x%016x", q.filter.maskBits)
    if q.type != .OverlapAABB {
        b3o.UiLabelf(ui, "origin   (%.2f, %.2f, %.2f)", q.origin.x, q.origin.y, q.origin.z)
    }
    // Translation is the ray or sweep vector. Overlaps and collide-mover leave it zero.
    #partial switch q.type {
    case .CastRay, .CastRayClosest, .CastShape, .CastMover:
        b3o.UiLabelf(ui, "sweep    (%.2f, %.2f, %.2f)", q.translation.x, q.translation.y, q.translation.z)
    }
    b3o.UiLabelf(ui, "hits     %d", q.hitCount)

    // Hit shape ids as one list so a many-hit query stays compact
    line: [256]byte
    length: int = 0
    for h in 0 ..< q.hitCount {
        if length >= len(line) - 12 { break }
        hit: b3.RecQueryHit = b3.RecPlayer_GetFrameQueryHit(player, sel_query, h)
        text: string = fmt.bprintf(line[length:], "%d ", hit.shape.index1)
        length += len(text)
    }
    if q.hitCount > 0 {
        b3o.UiLabelf(ui, "hit shapes: %s", string(line[:length]))
    }
}
