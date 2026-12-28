package box3d_odin

// Framework agnostic port of the Box3D samples application (box3d/samples/sample.cpp, main.cpp, host/camera.cpp).
// A Sample is a set of callbacks that is registered once (usually with @(init)); SampleHost runs the selected one: world creation, stepping, mouse
// grab, camera, debug drawing, the browser and controls panels. The demo of each framework fills `Input`, provides a `Backend` for the panels and
// draws what `draw_list` holds (kit/).
//
// The C++ classes become a file of callbacks with file private globals for the members (see samples/). The C++ `Step()` that every sample
// overrides is `step` (before the world is stepped) and `render` (after it was stepped and drawn); a sample that replaces the base `Step()` sets
// `custom_step` and calls `SampleStep` itself.

import "core:fmt"
import "core:math"
import b3 "box3d"
import rlight "../rendering/lighting"

MAX_SAMPLES :: 256
SCREEN_TEXT_LINES :: 48
TEXT_LENGTH :: 96

Sample :: struct {
    category: string,
    name: string,
    // Build bodies. The host has created an empty world (`ctx.world`) and, on a restart (`ctx.restart`), kept the camera. Use CameraSetView.
    create: proc(ctx: ^SampleContext),
    // Before the world step of the frame, `dt` is the time step that will be simulated (0 when paused)
    step: proc(ctx: ^SampleContext, dt: f32),
    // After the world was stepped and drawn: extra drawing and text lines
    render: proc(ctx: ^SampleContext),
    // Controls of the right panel
    controls: proc(ctx: ^SampleContext),
    keyboard: proc(ctx: ^SampleContext, key: Key),
    mouse_down: proc(ctx: ^SampleContext, point: Vec2, button: MouseButton),
    mouse_up: proc(ctx: ^SampleContext, point: Vec2, button: MouseButton),
    mouse_move: proc(ctx: ^SampleContext, point: Vec2),
    // Before the world is destroyed
    destroy: proc(ctx: ^SampleContext),
    // The sample's `step` replaces the base Step: it calls SampleStep(ctx) (or steps the world itself)
    custom_step: bool,
    // The sample's mouse_down replaces the base MouseDown: no grab joint and no shot (CapsulePlane, Cast ... override it without calling the base)
    custom_mouse: bool,
}

// What a character sample asks for each frame (MoverInput of sample.h). `throttle` x is forward, y is right.
MoverInput :: struct {
    forward: Vec3,
    right: Vec3,
    throttle: Vec2,
    jump: bool,
    sprint: bool,
    walk: bool,
}

SampleContext :: struct {
    world: b3.WorldId,
    camera: Camera,
    input: ^Input,
    ui: ^Ui,
    debug_draw: b3.DebugDraw,

    hertz: f32,
    sub_steps: i32,
    restitution_iterations: i32,
    recycle_distance: f32,
    worker_count: i32,                      // threads of the world step, 1 is single threaded (a change restarts the sample)
    enable_sse2_fallback: bool,
    restart_requested: bool,                // the Workers slider was let go: HostFrame restarts the sample
    pause: bool,
    single_step: int,
    enable_sleep: bool,
    enable_warm_starting: bool,
    enable_continuous: bool,
    enable_restitution_propagation: bool,
    restart: bool,                          // the sample is created again (R): keep the camera
    step_count: int,
    did_step: bool,
    profile: ProfileHistory,
    selected_body: b3.BodyId,   // plain click or grab; drawn with an outline
    show_profile: bool,         // key I

    // mouse grab (Sample::MouseDown with Ctrl)
    mouse_body: b3.BodyId,
    mouse_joint: b3.JointId,
    mouse_point: Vec3,
    mouse_fraction: f32,
    mouse_force_scale: f32,
    launch_speed_scale: f32,
    lock_ground: b3.BodyId,                 // the static body of LockMotion, made when it is first needed

    third_person: bool,
    // pick under the cursor (the surface readout of the C++ samples)
    triangle_index: i32,
    user_material_id: u64,

    text: [SCREEN_TEXT_LINES][TEXT_LENGTH]byte,
    text_length: [SCREEN_TEXT_LINES]int,
    text_count: int,

    home_pivot: Vec3,
    home_yaw: f32,
    home_pitch: f32,
    home_radius: f32,
}

SampleRegistry :: struct {
    samples: [MAX_SAMPLES]Sample,
    count: int,
}

registry: SampleRegistry

// Usually called from an @(init) proc of a sample file. Kept sorted by category, then name, as SortSamples of the C++ main.cpp does:
// the @(init) procs run in the package order of the compiler, which moves when an import changes somewhere else (rendering/model_io did
// that on 2026-12-22). Some samples change settings that stay for the next ones (an issue sets 50 hertz, robustness 16 sub-steps), so the
// order changed what every later sample did, and the stored pictures with it.
RegisterSample :: proc "contextless" (sample: Sample) {
    if registry.count >= MAX_SAMPLES { return }
    at: int = registry.count
    for at > 0 && sampleBefore(sample, registry.samples[at - 1]) {
        registry.samples[at] = registry.samples[at - 1]
        at -= 1
    }
    registry.samples[at] = sample
    registry.count += 1
}

// strcmp order of the C++ CompareSamples: category, then name, byte by byte
@(private="file")
sampleBefore :: proc "contextless" (a: Sample, b: Sample) -> bool {
    if a.category != b.category { return a.category < b.category }
    return a.name < b.name
}

SampleCount :: proc() -> int {
    return registry.count
}

GetSample :: proc(index: int) -> ^Sample {
    return &registry.samples[index]
}

// Place the view and remember it for Home. Like Camera::SetView; a sample calls it only when `ctx.restart` is false.
SetView :: proc(ctx: ^SampleContext, yaw_degrees, pitch_degrees, radius: f32, pivot: Vec3) {
    CameraSetView(&ctx.camera, yaw_degrees, pitch_degrees, radius, pivot)
    ctx.home_pivot = pivot
    ctx.home_yaw = yaw_degrees
    ctx.home_pitch = pitch_degrees
    ctx.home_radius = radius
}

// Text drawn at the top of the view: DrawTextLine of the C++ samples. Call it every frame from `render`.
DrawTextLine :: proc(ctx: ^SampleContext, format: string, args: ..any) {
    if ctx.text_count >= SCREEN_TEXT_LINES { return }
    text: string = fmt.bprintf(ctx.text[ctx.text_count][:TEXT_LENGTH - 1], format, ..args)
    ctx.text_length[ctx.text_count] = len(text)
    ctx.text_count += 1
}

// The browser has no threads, and its Box3D object is built without SIMD, so Workers and SSE2 fallback are not offered there
WORKERS_AVAILABLE :: ODIN_ARCH != .wasm32 && ODIN_ARCH != .wasm64p32

// The world of a sample: an empty one, made again (CreateWorld of the C++ Sample); `capacity` reserves space for many bodies
SampleCreateWorld :: proc(ctx: ^SampleContext, capacity: ^b3.Capacity = nil) {
    if b3.World_IsValid(ctx.world) {
        b3.DestroyWorld(ctx.world)
    }
    ctx.mouse_body = {}
    ctx.mouse_joint = {}
    ctx.mouse_point = {}
    ctx.lock_ground = b3.nullBodyId

    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = u32(clamp(ctx.worker_count, 1, b3.MAX_WORKERS))
    world_def.enableSleep = ctx.enable_sleep
    DebugShapesAttach(&world_def)
    if capacity != nil {
        world_def.capacity = capacity^
    }
    ctx.world = b3.CreateWorld(world_def)
    b3.World_SetContactRecycleDistance(ctx.world, ctx.recycle_distance)
}

// ------------------------------------------------------------------------------------------------
// Helpers of the base class
// ------------------------------------------------------------------------------------------------

// A static box of half extent `extent` and half height 1, its top at y = 0 (AddGroundBox)
AddGroundBox :: proc(ctx: ^SampleContext, extent: f32) -> b3.BodyId {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "ground"
    body_def.position = {0, -1, 0}
    ground: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    hull: b3.BoxHull = b3.MakeBoxHull(extent, 1, extent)
    shape: b3.ShapeId = b3.CreateHullShape(ground, shape_def, &hull.base)
    // drawn with the procedural grid material
    SetGroundShape(shape)
    return ground
}

MotionRotation :: enum {
    FREE_ROTATION,
    SPIN_X,
    SPIN_Y,
    SPIN_Z,
    FIXED_ROTATION,
}

// Locks in world axes, built from a motion lock joint and body fixed rotation
MotionLockFlags :: struct {
    linear_x: bool,
    linear_y: bool,
    linear_z: bool,
    rotation: MotionRotation,
}

// Holds the body to a static body with a motion lock joint at its center of mass: call it after the shapes of the body exist
CreateMotionLock :: proc(ground: b3.BodyId, body: b3.BodyId, flags: MotionLockFlags) -> b3.JointId {
    b3.Body_SetFixedRotation(body, flags.rotation == .FIXED_ROTATION)

    joint_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
    joint_def.lockLinearX = flags.linear_x
    joint_def.lockLinearY = flags.linear_y
    joint_def.lockLinearZ = flags.linear_z

    frame_q: b3.Quat = b3.Quat_identity
    if flags.rotation == .SPIN_X || flags.rotation == .SPIN_Y || flags.rotation == .SPIN_Z {
        joint_def.lockAngularXY = true
        if flags.rotation == .SPIN_X {
            frame_q = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.5 * b3.PI)
            joint_def.lockLinearX = flags.linear_z
            joint_def.lockLinearZ = flags.linear_x
        } else if flags.rotation == .SPIN_Y {
            frame_q = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)
            joint_def.lockLinearY = flags.linear_z
            joint_def.lockLinearZ = flags.linear_y
        }
    }

    if !joint_def.lockLinearX && !joint_def.lockLinearY && !joint_def.lockLinearZ && !joint_def.lockAngularXY {
        return b3.nullJointId
    }

    joint_def.base.bodyIdA = ground
    joint_def.base.bodyIdB = body
    joint_def.base.localFrameA.q = b3.InvMulQuat(b3.Body_GetRotation(ground), frame_q)
    joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground, b3.Body_GetWorldCenter(body))
    joint_def.base.localFrameB.q = b3.InvMulQuat(b3.Body_GetRotation(body), frame_q)
    joint_def.base.localFrameB.p = b3.Body_GetLocalCenter(body)
    return b3.CreateMotionLockJoint(b3.Body_GetWorld(body), joint_def)
}

// Motion lock against one shared static body at the origin, made on first use
LockMotion :: proc(ctx: ^SampleContext, body: b3.BodyId, flags: MotionLockFlags) -> b3.JointId {
    if b3.IS_NULL(ctx.lock_ground) {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "lock ground"
        ctx.lock_ground = b3.CreateBody(ctx.world, body_def)
    }
    return CreateMotionLock(ctx.lock_ground, body, flags)
}

// WASD, space, shift and control, active in third person only so the free camera keeps its keys (GetMoverInput)
GetMoverInput :: proc(ctx: ^SampleContext) -> MoverInput {
    result: MoverInput
    result.forward = -ctx.camera.forward
    result.right = ctx.camera.right
    result.forward.y = 0
    result.forward = Vec3Normalize(result.forward)
    if !ctx.third_person { return result }
    input: ^Input = ctx.input
    if input.key_down[.W] { result.throttle.x += 1 }
    if input.key_down[.S] { result.throttle.x -= 1 }
    if input.key_down[.A] { result.throttle.y -= 1 }
    if input.key_down[.D] { result.throttle.y += 1 }
    result.jump = input.key_down[.SPACE]
    result.sprint = InputShift(input)
    result.walk = InputControl(input)
    return result
}

ToggleThirdPerson :: proc(ctx: ^SampleContext) {
    ctx.third_person = !ctx.third_person
}

CastClosestContext :: struct {
    shape_id: b3.ShapeId,
    point: Vec3,
    normal: Vec3,
    fraction: f32,
    material_id: u64,
    child_index: i32,
    triangle_index: i32,
    hit: bool,
}

CastClosestCallback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    ray: ^CastClosestContext = cast(^CastClosestContext)user_context
    ray.shape_id = shape_id
    ray.point = point
    ray.normal = normal
    ray.fraction = fraction
    ray.material_id = material_id
    ray.child_index = child_index
    ray.triangle_index = triangle_index
    ray.hit = true
    return fraction
}

MechanicalEnergy :: struct {
    linear: f32,
    angular: f32,
    potential: f32,
}

MechanicalEnergyTotal :: proc(energy: MechanicalEnergy) -> f32 {
    return energy.linear + energy.angular + energy.potential
}

// Kinetic and gravitational potential energy summed over the bodies: the restitution samples use the total as the invariant that may only decrease
MeasureEnergy :: proc(world: b3.WorldId, bodies: []b3.BodyId) -> MechanicalEnergy {
    gravity: Vec3 = b3.World_GetGravity(world)
    energy: MechanicalEnergy
    for body in bodies {
        mass_data: b3.MassData = b3.Body_GetMassData(body)
        v: Vec3 = b3.Body_GetLinearVelocity(body)
        // the inertia tensor is in the body frame: bring the angular velocity back to it
        w: Vec3 = b3.InvRotateVector(b3.Body_GetRotation(body), b3.Body_GetAngularVelocity(body))
        energy.linear += 0.5 * mass_data.mass * b3.Dot(v, v)
        energy.angular += 0.5 * b3.Dot(w, mass_data.inertia * w)
        energy.potential -= mass_data.mass * b3.Dot(gravity, b3.Body_GetWorldCenter(body))
    }
    return energy
}

// ------------------------------------------------------------------------------------------------
// Host
// ------------------------------------------------------------------------------------------------

BROWSER_WIDTH :: 230
CONTROLS_WIDTH :: 260
RENDER_PANEL_HEIGHT :: 530      // the Render settings panel, left of the controls when open

SampleHost :: struct {
    backend: Backend,
    input: Input,
    ui: Ui,
    ctx: SampleContext,
    selected: int,
    screen: Vec2,
    browser_scroll: f32,
    margin_top: f32,        // keeps the controls panel below demo buttons
    show_ui: bool,
    show_text: bool,        // the sample's text lines (DrawTextLine); the status line stays
    draw_options: DrawPanelOptions,
    render: RenderPanel,
}

// The Render settings panel (the GPU scene only), opened from the controls. The sun and the turbidity are edited here and given to
// `gpu_render` when the slider is let go: each new value bakes the IBL again (GpuIblUpdate, about 70 ms).
RenderPanel :: struct {
    open:          bool,
    shadow:        i32,         // GpuShadowMode
    sun_azimuth:   f32,         // degrees from +x toward +z
    sun_elevation: f32,         // degrees above the horizon
    turbidity:     f32,
    ao_quality:    i32,         // rlight.GtaoQuality
    ao_resolution: i32,         // GpuAoResolution
}

DrawPanelOptions :: struct {
    shapes: bool,
}

// Backend first; `screen` is the size of the window
HostInit :: proc(host: ^SampleHost, backend: Backend, screen: Vec2, selected: int = 0) {
    host^ = {}
    host.backend = backend
    host.screen = screen
    host.show_ui = true
    host.show_text = true
    host.selected = selected
    UiInit(&host.ui, &host.backend, &host.input)
    HostRenderReset(host)

    ctx: ^SampleContext = &host.ctx
    ctx.input = &host.input
    ctx.ui = &host.ui
    CameraInit(&ctx.camera, screen)
    DebugDrawInit(&ctx.debug_draw)
    ctx.hertz = 60
    ctx.sub_steps = 4
    ctx.restitution_iterations = 2
    ctx.recycle_distance = 0.05
    ctx.worker_count = 1
    ctx.enable_sleep = true
    ctx.enable_warm_starting = true
    ctx.enable_continuous = true
    ctx.mouse_force_scale = 100
    ctx.launch_speed_scale = 1
    ctx.triangle_index = -1
}

HostShutdown :: proc(host: ^SampleHost) {
    if SampleCount() > 0 {
        destroySampleWorld(&host.ctx, GetSample(host.selected))
    }
}

// Select a sample and build it; with `restart` the camera is kept
HostSelect :: proc(host: ^SampleHost, index: int, restart: bool = false) {
    if SampleCount() == 0 { return }
    ctx: ^SampleContext = &host.ctx
    if b3.World_IsValid(ctx.world) {
        destroySampleWorld(ctx, GetSample(host.selected))
    }
    host.selected = (index + SampleCount()) % SampleCount()
    createSampleWorld(ctx, GetSample(host.selected), restart)
}

@(private="file")
destroySampleWorld :: proc(ctx: ^SampleContext, sample: ^Sample) {
    if !b3.World_IsValid(ctx.world) { return }
    if sample.destroy != nil { sample.destroy(ctx) }
    b3.DestroyWorld(ctx.world)
    ctx.world = {}
    ctx.mouse_body = {}
    ctx.mouse_joint = {}
    ctx.selected_body = {}
}

@(private="file")
createSampleWorld :: proc(ctx: ^SampleContext, sample: ^Sample, restart: bool) {
    ctx.step_count = 0
    ctx.did_step = false
    ctx.profile = {}
    ctx.single_step = 0
    ctx.pause = false
    ctx.restart = restart
    ctx.third_person = false
    ctx.triangle_index = -1
    ctx.user_material_id = 0
    if !restart {
        // a fresh view; the sample sets its own
        SetView(ctx, 35, 25, 25, {})
    }
    SampleCreateWorld(ctx)
    RandomReset()
    if sample.create != nil { sample.create(ctx) }
    ctx.restart = false
}

// One frame: input, simulation and drawing into `draw_list` (draw.odin), then HostPanels for the UI. Fill host.input and host.screen before calling.
HostFrame :: proc(host: ^SampleHost, dt: f32) {
    if SampleCount() == 0 { return }
    ctx: ^SampleContext = &host.ctx
    input: ^Input = &host.input
    if !b3.World_IsValid(ctx.world) {
        HostSelect(host, host.selected)
    } else if ctx.restart_requested {
        HostSelect(host, host.selected, true)
    }
    ctx.restart_requested = false
    sample: ^Sample = GetSample(host.selected)

    ctx.camera.size = host.screen
    CameraUpdate(&ctx.camera)
    ctx.text_count = 0

    over_ui: bool = host.show_ui && (input.mouse.x < BROWSER_WIDTH || input.mouse.x > host.screen.x - CONTROLS_WIDTH)
    if host.show_ui && host.render.open && gpu_scene.enabled && RectContains(hostRenderRect(host), input.mouse) { over_ui = true }

    hostInput(host, sample, over_ui)
    // the input may have selected another sample (a key): the rest of the frame is for the new one
    sample = GetSample(host.selected)

    DrawBegin(&ctx.camera)
    if sample.custom_step {
        if sample.step != nil { sample.step(ctx, timeStepOf(ctx)) }
    } else {
        time_step: f32 = timeStepOf(ctx)
        if sample.step != nil { sample.step(ctx, time_step) }
        SampleStep(ctx)
    }
    if sample.render != nil { sample.render(ctx) }
    DrawSort()
}

// The panels and the text lines, drawn through the Backend: call it after the 3D of the frame (the draw list) was drawn, so they are on top
HostPanels :: proc(host: ^SampleHost) {
    if SampleCount() == 0 { return }
    if host.show_ui {
        hostUi(host, GetSample(host.selected))
    }
    hostText(host)
    if host.show_ui && host.ctx.show_profile && SampleHasProfile(GetSample(host.selected)) {
        ProfilePanel(&host.backend, &host.ctx.profile, BROWSER_WIDTH + 8, host.screen.y - 30)
    }
}

// The time step of this frame (0 when paused): the pause and the single step counter are used up by SampleStep
@(private="file")
timeStepOf :: proc(ctx: ^SampleContext) -> f32 {
    if !ctx.pause || ctx.single_step > 0 {
        return 1.0 / ctx.hertz if ctx.hertz > 0 else 0
    }
    return 0
}

// The base Step of the C++ sample: the mouse joint follows the cursor, the world is stepped when not paused and drawn
SampleStep :: proc(ctx: ^SampleContext) {
    time_step: f32 = timeStepOf(ctx)
    if !ctx.pause || ctx.single_step > 0 {
        ctx.single_step = max(0, ctx.single_step - 1)
    }
    ctx.did_step = false

    if b3.IS_NON_NULL(ctx.mouse_joint) && !b3.Joint_IsValid(ctx.mouse_joint) {
        // the world or the attached body was destroyed
        ctx.mouse_joint = {}
        if b3.IS_NON_NULL(ctx.mouse_body) {
            b3.DestroyBody(ctx.mouse_body)
            ctx.mouse_body = {}
        }
    }
    if b3.IS_NON_NULL(ctx.mouse_body) && time_step > 0 {
        b3.Body_SetTargetTransform(ctx.mouse_body, {p = ctx.mouse_point, q = b3.Quat_identity}, time_step, true)
    }

    b3.World_EnableSleeping(ctx.world, ctx.enable_sleep)
    b3.World_EnableWarmStarting(ctx.world, ctx.enable_warm_starting)
    b3.World_EnableContinuous(ctx.world, ctx.enable_continuous)
    when WORKERS_AVAILABLE {
        b3.World_EnableSSE2Fallback(ctx.world, ctx.enable_sse2_fallback)
    }
    b3.World_SetRestitutionIterations(ctx.world, ctx.restitution_iterations)
    b3.World_EnableRestitutionPropagation(ctx.world, ctx.enable_restitution_propagation)

    if time_step > 0 {
        b3.World_Step(ctx.world, time_step, ctx.sub_steps)
        ctx.step_count += 1
        ctx.did_step = true
        ProfileRecord(&ctx.profile, b3.World_GetProfile(ctx.world))
    }

    // the surface under the cursor (the readout of some samples)
    ctx.triangle_index = -1
    ctx.user_material_id = 0
    if !ctx.third_person {
        origin, direction := CameraPickRay(&ctx.camera, ctx.input.mouse)
        filter: b3.QueryFilter = b3.DefaultQueryFilter()
        filter.name = "pick"
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, origin, direction * 2000, filter)
        if result.hit {
            if b3.Shape_GetType(result.shapeId) == .meshShape { ctx.triangle_index = result.triangleIndex }
            ctx.user_material_id = result.userMaterialId
        }
    }

    if b3.IS_NON_NULL(ctx.selected_body) && !b3.Body_IsValid(ctx.selected_body) { ctx.selected_body = {} }
    // the drawer rings the selected body's shapes as the official samples (their highlight outline); without one its bounds are boxed
    gpu_selected_body = ctx.selected_body
    ctx.debug_draw.drawingBounds = {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}
    b3.World_Draw(ctx.world, &ctx.debug_draw, b3.DEFAULT_MASK_BITS)
    gpu_selected_body = {}
    if b3.IS_NON_NULL(ctx.selected_body) && !(gpu_scene.enabled && gpu_outline) {
        DrawBounds(b3.Body_ComputeAABB(ctx.selected_body), 0.02, MakeColor(.Orange))
    }
}

@(private="file")
hostInput :: proc(host: ^SampleHost, sample: ^Sample, over_ui: bool) {
    ctx: ^SampleContext = &host.ctx
    input: ^Input = &host.input
    camera: ^Camera = &ctx.camera

    if input.key_pressed[.R] { HostSelect(host, host.selected, true); return }
    if input.key_pressed[.P] { ctx.pause = !ctx.pause }
    if input.key_pressed[.PERIOD] { ctx.single_step += 5 if InputShift(input) else 1 }
    if input.key_pressed[.LEFT_BRACKET] || input.key_pressed[.PAGE_UP] { HostSelect(host, host.selected - 1); return }
    if input.key_pressed[.RIGHT_BRACKET] || input.key_pressed[.PAGE_DOWN] { HostSelect(host, host.selected + 1); return }
    if input.key_pressed[.TAB] { host.show_ui = !host.show_ui }
    if input.key_pressed[.I] { ctx.show_profile = !ctx.show_profile }
    if input.key_pressed[.HOME] || input.key_pressed[.F] { CameraSetView(camera, ctx.home_yaw, ctx.home_pitch, ctx.home_radius, ctx.home_pivot) }

    // Camera: right button orbits, middle button or shift + right button pans, the wheel zooms. In third person the sample follows its body and the mouse looks.
    if ctx.third_person {
        camera.yaw -= input.mouse_delta.x * 0.2 * math.RAD_PER_DEG
        camera.pitch = clamp(camera.pitch + input.mouse_delta.y * 0.1 * math.RAD_PER_DEG, -85 * math.RAD_PER_DEG, 85 * math.RAD_PER_DEG)
        CameraUpdate(camera)
        if input.wheel != 0 { CameraZoom(camera, input.wheel) }
    } else if !over_ui {
        if input.mouse_down[.MIDDLE] || (input.mouse_down[.RIGHT] && InputShift(input)) {
            CameraPan(camera, input.mouse_delta)
        } else if input.mouse_down[.RIGHT] || (input.mouse_down[.LEFT] && InputAlt(input)) {
            CameraOrbit(camera, input.mouse_delta)
        }
        if input.wheel != 0 { CameraZoom(camera, input.wheel) }
    }

    for key in Key {
        if key != .NONE && input.key_pressed[key] && sample.keyboard != nil {
            sample.keyboard(ctx, key)
        }
    }

    if !ctx.third_person {
        for button in MouseButton {
            if input.mouse_pressed[button] && !over_ui {
                if !sample.custom_mouse { mouseDownDefault(host, button) }
                if sample.mouse_down != nil { sample.mouse_down(ctx, input.mouse, button) }
            }
            if input.mouse_released[button] {
                mouseUpDefault(ctx, button)
                if sample.mouse_up != nil { sample.mouse_up(ctx, input.mouse, button) }
            }
        }
    }
    if input.mouse_delta != {} {
        if b3.IS_NON_NULL(ctx.mouse_joint) {
            origin, direction := CameraPickRay(camera, input.mouse)
            ctx.mouse_point = origin + direction * ctx.mouse_fraction
        }
        if sample.mouse_move != nil { sample.mouse_move(ctx, input.mouse) }
    }
}

// ------------------------------------------------------------------------------------------------
// Mouse grab and launch, port of Sample::MouseDown / MouseUp
// ------------------------------------------------------------------------------------------------

@(private="file")
mouseDownDefault :: proc(host: ^SampleHost, button: MouseButton) {
    ctx: ^SampleContext = &host.ctx
    input: ^Input = &host.input
    if button != .LEFT || InputAlt(input) { return }
    origin, direction := CameraPickRay(&ctx.camera, input.mouse)

    if InputShift(input) {
        // launch a ball (a bullet cylinder with control)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = origin + 2 * direction
        body_def.isBullet = true
        if InputControl(input) {
            body_def.linearVelocity = direction * (10 * ctx.launch_speed_scale)
            body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            hull: ^b3.HullData = b3.CreateCylinder(2, 0.15, 0, 6)
            _ = b3.CreateHullShape(body, shape_def, hull)
            b3.DestroyHull(hull)
        } else {
            body_def.linearVelocity = direction * (20 * ctx.launch_speed_scale)
            body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            shape_def.density *= 4
            _ = b3.CreateSphereShape(body, shape_def, &b3.Sphere{radius = 0.25})
        }
        return
    }

    if b3.Joint_IsValid(ctx.mouse_joint) { return }
    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    filter.name = "grab"
    result: b3.RayResult = b3.World_CastRayClosest(ctx.world, origin, direction * 2000, filter)
    // a plain click selects the body under the cursor (any type), empty space clears
    if !result.hit {
        ctx.selected_body = {}
        return
    }
    body: b3.BodyId = b3.Shape_GetBody(result.shapeId)
    ctx.selected_body = body
    if b3.Body_GetType(body) != .dynamicBody { return }

    ctx.mouse_point = result.point
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .kinematicBody
    body_def.position = ctx.mouse_point
    body_def.enableSleep = false
    ctx.mouse_body = b3.CreateBody(ctx.world, body_def)

    joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
    joint_def.base.bodyIdA = ctx.mouse_body
    joint_def.base.bodyIdB = body
    joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(body, result.point)
    joint_def.linearHertz = 7.5
    joint_def.linearDampingRatio = 1

    mass_data: b3.MassData = b3.Body_GetMassData(body)
    gravity: f32 = b3.Length(b3.World_GetGravity(ctx.world))
    mg: f32 = mass_data.mass * gravity
    joint_def.maxSpringForce = ctx.mouse_force_scale * mg
    if mass_data.mass > 0 {
        // this acts like angular friction
        trace: f32 = mass_data.inertia[0, 0] + mass_data.inertia[1, 1] + mass_data.inertia[2, 2]
        lever: f32 = math.sqrt(trace / (3 * mass_data.mass))
        joint_def.maxVelocityTorque = 0.5 * lever * mg
    }
    ctx.mouse_joint = b3.CreateMotorJoint(ctx.world, joint_def)
    b3.Body_SetAwake(body, true)
    ctx.mouse_fraction = result.fraction * 2000
}

@(private="file")
mouseUpDefault :: proc(ctx: ^SampleContext, button: MouseButton) {
    if button != .LEFT { return }
    if b3.Joint_IsValid(ctx.mouse_joint) { b3.DestroyJoint(ctx.mouse_joint, true) }
    if b3.Body_IsValid(ctx.mouse_body) { b3.DestroyBody(ctx.mouse_body) }
    ctx.mouse_joint = b3.nullJointId
    ctx.mouse_body = b3.nullBodyId
    ctx.mouse_fraction = 0
}

// ------------------------------------------------------------------------------------------------
// Panels
// ------------------------------------------------------------------------------------------------

@(private="file")
hostUi :: proc(host: ^SampleHost, sample: ^Sample) {
    ctx: ^SampleContext = &host.ctx
    ui: ^Ui = &host.ui
    input: ^Input = &host.input

    // sample browser
    ui.font_size = 15
    ui.row_height = 21
    browser: Rect = {0, 0, BROWSER_WIDTH, host.screen.y}
    if RectContains(browser, input.mouse) {
        host.browser_scroll = clamp(host.browser_scroll - input.wheel * 42, 0, 100000)
    }
    UiBegin(ui, browser, "Samples ([ ] or page keys)")
    ui.cursor.y -= host.browser_scroll
    last_category: string
    for i in 0 ..< SampleCount() {
        entry: ^Sample = GetSample(i)
        if entry.category != last_category {
            last_category = entry.category
            if ui.cursor.y > 24 && ui.cursor.y < host.screen.y {
                UiLabel(ui, entry.category, UI_COLOR_TITLE)
            } else {
                ui.cursor.y += ui.font_size + 7
            }
        }
        // only widgets that are inside of the panel react
        if ui.cursor.y > 24 && ui.cursor.y < host.screen.y {
            if UiButton(ui, entry.name, i == host.selected) {
                HostSelect(host, i)
                return
            }
        } else {
            ui.cursor.y += ui.row_height + 3
        }
    }

    // controls of the sample and world settings
    controls: Rect = {host.screen.x - CONTROLS_WIDTH, host.margin_top, CONTROLS_WIDTH, host.screen.y - host.margin_top}
    UiBegin(ui, controls, sample.name)
    if sample.controls != nil {
        sample.controls(ctx)
        UiSpace(ui)
    }
    UiLabel(ui, "World", UI_COLOR_TITLE)
    if SampleHasSolverControls(sample) {
        UiSlider(ui, "Hertz", &ctx.hertz, 5, 240)
        UiSliderInt(ui, "Sub-steps", &ctx.sub_steps, 1, 50)
        UiSliderInt(ui, "Bounce iterations", &ctx.restitution_iterations, 0, 8)
        recycle_cm: f32 = 100 * ctx.recycle_distance
        if UiSlider(ui, "Recycle (cm)", &recycle_cm, 0, 10) {
            ctx.recycle_distance = 0.01 * recycle_cm
            b3.World_SetContactRecycleDistance(ctx.world, ctx.recycle_distance)
        }
        UiCheckbox(ui, "Sleep", &ctx.enable_sleep)
        UiCheckbox(ui, "Warm starting", &ctx.enable_warm_starting)
        UiCheckbox(ui, "Continuous", &ctx.enable_continuous)
        UiCheckbox(ui, "Bounce propagation", &ctx.enable_restitution_propagation)
        when WORKERS_AVAILABLE {
            // Box3D starts its own threads when no task callbacks are given. A thread pool is rebuilt with the world, so the
            // world is made again when the slider is let go, not on every step of the drag.
            _ = UiSliderInt(ui, "Workers", &ctx.worker_count, 1, b3.MAX_WORKERS)
            if UiSliderReleased(ui, &ctx.worker_count) {
                ctx.restart_requested = true
            }
            if b3.IsAVX2Available() {
                UiCheckbox(ui, "SSE2 fallback", &ctx.enable_sse2_fallback)
            }
        }
    }
    if SampleHasProfile(sample) {
        UiCheckbox(ui, "Profile (I)", &ctx.show_profile)
    }
    UiCheckbox(ui, "Pause (P) / step (.)", &ctx.pause)
    UiLabel(ui, "Draw", UI_COLOR_TITLE)
    UiCheckbox(ui, "Shapes", &ctx.debug_draw.drawShapes)
    UiCheckbox(ui, "Joints", &ctx.debug_draw.drawJoints)
    UiCheckbox(ui, "Joint extras", &ctx.debug_draw.drawJointExtras)
    UiCheckbox(ui, "AABBs", &ctx.debug_draw.drawBounds)
    UiCheckbox(ui, "Contact points", &ctx.debug_draw.drawContacts)
    UiCheckbox(ui, "Contact normals", &ctx.debug_draw.drawContactNormals)
    UiCheckbox(ui, "Mass", &ctx.debug_draw.drawMass)
    if gpu_scene.enabled {
        UiCheckbox(ui, "Render settings", &host.render.open)
    }
    UiSpace(ui)
    UiLabel(ui, "RMB orbit, MMB pan, wheel zoom, F home")
    UiLabel(ui, "LMB grab, shift+LMB shoot, R restart")
    UiLabel(ui, "Tab hide UI")
    if gpu_scene.enabled && host.render.open {
        hostRenderUi(host)
    }
}

@(private="file")
hostRenderRect :: proc(host: ^SampleHost) -> Rect {
    return {host.screen.x - 2 * CONTROLS_WIDTH - 4, host.margin_top, CONTROLS_WIDTH, RENDER_PANEL_HEIGHT}
}

// The official samples' Render menu: shadows, IBL, exposure, sun strength, plus the Render Settings of their renderer (saturation,
// turbidity, the sun direction)
@(private="file")
hostRenderUi :: proc(host: ^SampleHost) {
    ui: ^Ui = &host.ui
    panel: ^RenderPanel = &host.render
    // a list (UiCombo) would close itself here: a press outside the controls panel closes its open list
    UiBegin(ui, hostRenderRect(host), "Render settings")
    if UiSelect(ui, {"No shadow", "Simple", "Cascaded"}, &panel.shadow) {
        gpu_shadow_mode = GpuShadowMode(panel.shadow)
    }
    UiCheckbox(ui, "IBL", &gpu_render.ibl)
    UiCheckbox(ui, "Ambient occlusion", &gpu_render.ao)
    if UiSelect(ui, {"Medium", "High", "Ultra"}, &panel.ao_quality) {
        gpu_render.ao_quality = rlight.GtaoQuality(panel.ao_quality)
    }
    if UiSelect(ui, {"AO resolution: auto", "Full resolution", "Half resolution"}, &panel.ao_resolution) {
        gpu_render.ao_resolution = GpuAoResolution(panel.ao_resolution)
    }
    UiCheckbox(ui, "Hull edges", &gpu_render.hull_edges)
    UiCheckbox(ui, "Edge convexity", &gpu_render.edge_convexity)
    UiSlider(ui, "Edge alpha", &gpu_render.edge_alpha, 0, 4)
    UiSlider(ui, "Exposure", &gpu_render.exposure, -8, 4)
    UiSlider(ui, "Sun", &gpu_render.sun_strength, 0, 1)
    UiSlider(ui, "Saturation", &gpu_render.saturation, 0, 2)
    _ = UiSlider(ui, "Sun azimuth", &panel.sun_azimuth, -180, 180)
    _ = UiSlider(ui, "Sun elevation", &panel.sun_elevation, 1, 90)
    if UiSliderReleased(ui, &panel.sun_azimuth) || UiSliderReleased(ui, &panel.sun_elevation) {
        gpu_render.sun_dir = GpuSunDirection(panel.sun_azimuth, panel.sun_elevation)
    }
    _ = UiSlider(ui, "Turbidity", &panel.turbidity, 2, 10)
    if UiSliderReleased(ui, &panel.turbidity) {
        gpu_render.turbidity = panel.turbidity
    }
    if UiButton(ui, "Reset render settings") {
        HostRenderReset(host)
        panel.open = true
    }
}

// The render settings back to their start values (the panel closed)
HostRenderReset :: proc(host: ^SampleHost) {
    gpu_render = GPU_RENDER_DEFAULT
    gpu_shadow_mode = GPU_SHADOW_DEFAULT
    host.render = {shadow = i32(gpu_shadow_mode), turbidity = gpu_render.turbidity, ao_quality = i32(gpu_render.ao_quality), ao_resolution = i32(gpu_render.ao_resolution)}
    host.render.sun_azimuth, host.render.sun_elevation = GpuSunAngles(gpu_render.sun_dir)
}

@(private="file")
hostText :: proc(host: ^SampleHost) {
    ctx: ^SampleContext = &host.ctx
    x: f32 = (BROWSER_WIDTH + 8) if host.show_ui else 8
    y: f32 = 6
    for i in 0 ..< ctx.text_count {
        if !host.show_text { break }
        host.backend.text(string(ctx.text[i][:ctx.text_length[i]]), {x, y}, 16, {255, 255, 255, 255})
        y += 19
    }
    buffer: [96]byte
    counters: b3.Counters = b3.World_GetCounters(ctx.world)
    status: string = fmt.bprintf(buffer[:], "bodies %d  step %d%s", counters.bodyCount, ctx.step_count, "  PAUSED" if ctx.pause else "")
    host.backend.text(status, {x, host.screen.y - 22}, 14, {200, 200, 200, 255})
}
