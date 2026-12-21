// Port of box3d/samples/sample_vehicle.cpp
package box3d_sample_vehicle

import "core:math"
import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

// A horse drawn wagon on tire joints. Each wheel casts a disc at the ground and, where it finds some,
// holds a tire joint between that ground body and the chassis. The front axle is a turntable that
// swings about the kingbolt. The horse stands on the ground between the shafts, which hinge at the
// front gear and rest on its back. It pulls with a capped force at the kingbolt along the shafts. Its
// body is a capsule held up by its legs and tied to the front gear by the shafts, so it and the wheel
// rails slide around the trees in the grove behind and to the right of the start.
//
// W/S change gait, A/D steer, Space brakes. With the gait at halt the brake is on. S at halt backs the
// wagon. T toggles a camera that follows the wagon.
//
// The wagon itself lives in shared/wagon.odin so the vehicle unit tests run the same code.

@(init)
register_vehicle :: proc "contextless" () {
    b3o.RegisterSample({category = "Vehicle", name = "Wagon", create = wagon_create, step = wagon_step, render = wagon_render, controls = wagon_controls, keyboard = wagon_keyboard, destroy = wagon_destroy})
}

WAGON_BIT :: u64(0x4000000000000000)

// Rolling ground south of the start. Two crossed waves on a plateau that ramps up from the flat
// ground at its border, so the wagon can drive on and off anywhere.
WAVE_LENGTH_X :: f32(60)
WAVE_LENGTH_Z :: f32(30)
WAVE_CELL :: f32(0.5)
WAVE_AMPLITUDE :: f32(1.2)
WAVE_X_COUNT :: int(WAVE_LENGTH_X / WAVE_CELL)
WAVE_Z_COUNT :: int(WAVE_LENGTH_Z / WAVE_CELL)

// Sections of the controls panel that open and close (ImGui::CollapsingHeader)
Section :: enum {
    Suspension,
    Tires,
    Steering,
    AntiRoll,
    Draft,
    Gaits,
    Horse,
    Hull,
}

@(private = "file") wagon: shared.Wagon
@(private = "file") tuning: shared.WagonTuning
@(private = "file") gait: shared.WagonGait
@(private = "file") steer_input: f32
@(private = "file") mass: f32
@(private = "file") horse_mass: f32
@(private = "file") hull: shared.WagonHull
@(private = "file") front_wheel_hull: ^b3.HullData
@(private = "file") rear_wheel_hull: ^b3.HullData
@(private = "file") wave_mesh: ^b3.MeshData
@(private = "file") section_open: [Section]bool

// The terrain is built once per sample creation from these fixed buffers (the C++ uses std::vector)
@(private = "file") wave_vertices: [(WAVE_X_COUNT + 1) * (WAVE_Z_COUNT + 1)]b3.Vec3
@(private = "file") wave_indices: [6 * WAVE_X_COUNT * WAVE_Z_COUNT]i32

// ImGui sliders edit a copy in degrees; the UI keys a drag by the address of the value, so each slider keeps its own slot
@(private = "file") degree_slots: [16]f32

wagon_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 20, 12, {0, 1, 0})
    }

    tuning = shared.GetDefaultWagonTuning()
    gait = .Halt
    steer_input = 0
    mass = 700
    horse_mass = shared.GetDefaultWagonDef().horseMass
    hull = shared.GetDefaultWagonHull()
    wave_mesh = nil
    section_open = {}

    b3o.AddGroundBox(ctx, 200)
    create_slopes(ctx)
    create_curb(ctx)
    create_rock_field(ctx)
    create_loose_boxes(ctx)
    create_wave_terrain(ctx)
    create_logs(ctx)
    create_trees(ctx)

    create_wagon_body(ctx, {0, 0.1, 0}, b3.Quat_identity)

    // Cylinders along their y axis, which the wheel transform turns onto the axle
    front: ^shared.WagonWheel = &wagon.wheels[.FrontLeft]
    rear: ^shared.WagonWheel = &wagon.wheels[.RearLeft]
    front_wheel_hull = b3.CreateCylinder(2 * front.halfWidth, front.radius, -front.halfWidth, 16)
    rear_wheel_hull = b3.CreateCylinder(2 * rear.halfWidth, rear.radius, -rear.halfWidth, 16)
}

wagon_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(front_wheel_hull)
    b3.DestroyHull(rear_wheel_hull)
    b3.DestroyMesh(wave_mesh)
    front_wheel_hull = nil
    rear_wheel_hull = nil
    wave_mesh = nil

    if ctx.third_person {
        b3o.ToggleThirdPerson(ctx)
    }
}

create_wagon_body :: proc(ctx: ^b3o.SampleContext, position: b3.Pos, rotation: b3.Quat) {
    def: shared.WagonDef = shared.GetDefaultWagonDef()
    def.position = position
    def.rotation = rotation
    def.mass = mass
    def.horseMass = horse_mass
    def.hull = hull
    def.categoryBits = WAGON_BIT
    def.tuning = tuning
    wagon = shared.CreateWagon(ctx.world, &def)
}

// Ramps up to a plateau and back down, side by side. A 10 percent grade, then steeper up to 45 degrees.
create_slopes :: proc(ctx: ^b3o.SampleContext) {
    degrees: f32 = b3.PI / 180
    angles: [5]f32 = {math.atan(f32(0.1)), 15 * degrees, 25 * degrees, 35 * degrees, 45 * degrees}
    for angle, i in angles {
        create_slope(ctx, angle, 20 + 14 * f32(i))
    }
}

create_slope :: proc(ctx: ^b3o.SampleContext, angle: f32, z: f32) {
    rise: f32 = 4
    run: f32 = rise / math.tan(angle)
    half_slope: f32 = 0.5 * math.sqrt(run * run + rise * rise)
    half_depth: f32 = 0.5
    half_width: f32 = 6
    plateau: f32 = 20
    start: f32 = 25

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // The slab's top face runs from the ground to the plateau
    up: b3.Vec3 = {-math.sin(angle), math.cos(angle), 0}
    slab: b3.BoxHull = b3.MakeBoxHull(half_slope, half_depth, half_width)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "slope up"
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle)
        center: b3.Vec3 = b3.Vec3{start + 0.5 * run, 0.5 * rise, z} - half_depth * up
        body_def.position = center
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &slab.base)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "plateau"
        body_def.position = {start + run + 0.5 * plateau, 0.5 * rise, z}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        box: b3.BoxHull = b3.MakeBoxHull(0.5 * plateau, 0.5 * rise, half_width)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }

    {
        down_up: b3.Vec3 = {math.sin(angle), math.cos(angle), 0}
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "slope down"
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, -angle)
        center: b3.Vec3 = b3.Vec3{start + 1.5 * run + plateau, 0.5 * rise, z} - half_depth * down_up
        body_def.position = center
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &slab.base)
    }
}

// A 10 cm step up across the road
create_curb :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "curb"
    body_def.position = {15, 0.05, -15}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(10, 0.05, 6)
    _ = b3.CreateHullShape(body_id, shape_def, &box.base)
}

// Small static rocks, about the size a wagon wheel rolls over
create_rock_field :: proc(ctx: ^b3o.SampleContext) {
    rng: b3o.Rng = b3o.RngInit(42)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    for _ in 0 ..< 80 {
        x: f32 = b3o.RngFloatRange(&rng, -45, -25)
        z: f32 = b3o.RngFloatRange(&rng, -6, 6)
        size: f32 = b3o.RngFloatRange(&rng, 0.06, 0.14)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "rock"
        body_def.position = {x, 0.25 * size, z}
        // the arguments of the C++ call are evaluated in an unspecified order; left to right here
        ax: f32 = b3o.RngFloatRange(&rng, -1, 1)
        ay: f32 = b3o.RngFloatRange(&rng, -1, 1) + 1.5
        az: f32 = b3o.RngFloatRange(&rng, -1, 1)
        axis: b3.Vec3 = b3.Normalize({ax, ay, az})
        body_def.rotation = b3.MakeQuatFromAxisAngle(axis, b3o.RngFloatRange(&rng, -b3.PI, b3.PI))
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(size, 0.5 * size, 0.8 * size)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }
}

// Light crates a wheel can rest on or push aside
create_loose_boxes :: proc(ctx: ^b3o.SampleContext) {
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 150
    box: b3.BoxHull = b3.MakeBoxHull(0.4, 0.1, 0.4)

    for i in 0 ..< 4 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.name = "crate"
        body_def.position = {8 + 2.5 * f32(i), 0.1, 0.725 if (i & 1) != 0 else -0.725}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }
}

wave_height :: proc(u, v: f32) -> f32 {
    ramp: f32 = 5
    rx: f32 = clamp(min(u, WAVE_LENGTH_X - u) / ramp, 0, 1)
    rz: f32 = clamp(min(v, WAVE_LENGTH_Z - v) / ramp, 0, 1)
    edge: f32 = rx * rx * (3 - 2 * rx) * rz * rz * (3 - 2 * rz)

    two_pi: f32 = 2 * b3.PI
    swell: f32 = math.sin(two_pi * u / 26) * math.sin(two_pi * v / 18)
    chop: f32 = math.sin(two_pi * (u / 11 + v / 14))
    return WAVE_AMPLITUDE * edge * (0.5 + 0.3 * swell + 0.2 * chop)
}

create_wave_terrain :: proc(ctx: ^b3o.SampleContext) {
    vertex_count: int = 0
    for ix in 0 ..= WAVE_X_COUNT {
        for iz in 0 ..= WAVE_Z_COUNT {
            u: f32 = WAVE_CELL * f32(ix)
            v: f32 = WAVE_CELL * f32(iz)
            wave_vertices[vertex_count] = {u, wave_height(u, v), v}
            vertex_count += 1
        }
    }

    index_count: int = 0
    for ix in 0 ..< WAVE_X_COUNT {
        for iz in 0 ..< WAVE_Z_COUNT {
            i00: i32 = i32(ix * (WAVE_Z_COUNT + 1) + iz)
            i01: i32 = i00 + 1
            i10: i32 = i00 + i32(WAVE_Z_COUNT) + 1
            i11: i32 = i10 + 1
            quad: [6]i32 = {i00, i01, i10, i10, i01, i11}
            for index in quad {
                wave_indices[index_count] = index
                index_count += 1
            }
        }
    }

    mesh_def: b3.MeshDef
    mesh_def.vertices = &wave_vertices[0]
    mesh_def.indices = &wave_indices[0]
    mesh_def.vertexCount = i32(vertex_count)
    mesh_def.triangleCount = i32(index_count / 3)
    mesh_def.useMedianSplit = true
    wave_mesh = b3.CreateMesh(mesh_def, nil, 0)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "waves"
    body_def.position = {-30, 0, -65}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(body_id, shape_def, wave_mesh, b3.Vec3_one)

    // Rocks on the same body, each centered on the surface so about half of it is buried
    rng: b3o.Rng = b3o.RngInit(7)
    for _ in 0 ..< 75 {
        u: f32 = b3o.RngFloatRange(&rng, 6, WAVE_LENGTH_X - 6)
        v: f32 = b3o.RngFloatRange(&rng, 6, WAVE_LENGTH_Z - 6)
        size: f32 = b3o.RngFloatRange(&rng, 0.1, 0.35)

        // About a third are boulders at twice the size
        if b3o.RngFloatRange(&rng, 0, 1) < 0.3 {
            size *= 2
        }
        radii: b3.Vec3 = {size, b3o.RngFloatRange(&rng, 0.5, 0.9) * size, b3o.RngFloatRange(&rng, 0.6, 1.0) * size}

        points: [16]b3.Vec3
        for j in 0 ..< 16 {
            d: b3.Vec3 = b3.Normalize(b3o.RngVec3Uniform(&rng, -1, 1))
            points[j] = {radii.x * d.x, radii.y * d.y, radii.z * d.z}
        }

        rock_hull: ^b3.HullData = b3.CreateHull(&points[0], 16, 16)
        if rock_hull == nil {
            continue
        }

        axis: b3.Vec3 = b3.Normalize(b3o.RngVec3Uniform(&rng, -1, 1))
        rotation: b3.Quat = b3.MakeQuatFromAxisAngle(axis, b3o.RngFloatRange(&rng, -0.4, 0.4))
        rotation = b3.MulQuat(b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, b3o.RngFloatRange(&rng, -b3.PI, b3.PI)), rotation)
        transform: b3.Transform = {{u, wave_height(u, v), v}, rotation}

        _ = b3.CreateTransformedHullShape(body_id, shape_def, rock_hull, transform, b3.Vec3_one)
        b3.DestroyHull(rock_hull)
    }
}

// Felled logs left across the road ahead of the crates, thin trimmings up to trunks
create_logs :: proc(ctx: ^b3o.SampleContext) {
    rng: b3o.Rng = b3o.RngInit(11)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    for i in 0 ..< 10 {
        radius: f32 = b3o.RngFloatRange(&rng, 0.06, 0.22)
        half_length: f32 = b3o.RngFloatRange(&rng, 1.5, 3.0)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "log"
        x: f32 = 30 + 3 * f32(i) + b3o.RngFloatRange(&rng, -0.5, 0.5)
        z: f32 = b3o.RngFloatRange(&rng, -0.8, 0.8)
        body_def.position = {x, radius, z}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, b3o.RngFloatRange(&rng, -0.35, 0.35))
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        capsule: b3.Capsule = {{0, 0, -half_length}, {0, 0, half_length}, radius}
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
    }
}

// A grove behind and to the right of the start, spaced so the wagon can weave through but brushes trunks
create_trees :: proc(ctx: ^b3o.SampleContext) {
    rng: b3o.Rng = b3o.RngInit(23)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    spacing: f32 = 5
    for ix in 0 ..< 8 {
        for iz in 0 ..< 6 {
            x: f32 = -38 + spacing * f32(ix) + b3o.RngFloatRange(&rng, -1.5, 1.5)
            z: f32 = 14 + spacing * f32(iz) + b3o.RngFloatRange(&rng, -1.5, 1.5)
            radius: f32 = b3o.RngFloatRange(&rng, 0.15, 0.4)

            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.name = "tree"
            body_def.position = {x, 0, z}
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

            tree_hull: ^b3.HullData = b3.CreateCylinder(8, radius, 0, 12)
            _ = b3.CreateHullShape(body_id, shape_def, tree_hull)
            b3.DestroyHull(tree_hull)
        }
    }
}

wagon_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }

    if ctx.third_person {
        if key == .W {
            gait = shared.WagonGait(min(int(gait) + 1, int(max(shared.WagonGait))))
        } else if key == .S {
            gait = shared.WagonGait(max(int(gait) - 1, int(shared.WagonGait.Back)))
        }
    } else {
        gait = .Halt
    }
}

// A slider that edits an angle stored in radians and shown in degrees
@(private = "file")
slider_degrees :: proc(ctx: ^b3o.SampleContext, slot: int, label: string, radians: ^f32, lower, upper: f32) -> bool {
    degrees: f32 = 180 / b3.PI
    degree_slots[slot] = radians^ * degrees
    if b3o.UiSlider(ctx.ui, label, &degree_slots[slot], lower, upper) {
        radians^ = degree_slots[slot] / degrees
        return true
    }
    return false
}

// The header button of a collapsible section; returns whether the section is open
@(private = "file")
section_header :: proc(ctx: ^b3o.SampleContext, section: Section, label: string) -> bool {
    if b3o.UiButton(ctx.ui, label, section_open[section]) {
        section_open[section] = !section_open[section]
    }
    return section_open[section]
}

wagon_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    changed: bool = false
    rebuild: bool = false

    gait_value: i32 = i32(gait)
    gait_names: [shared.WagonGait]string = shared.WAGON_GAIT_NAMES
    gait_items: [len(shared.WagonGait)]string
    for name, g in gait_names {
        gait_items[int(g)] = name
    }
    if b3o.UiCombo(ui, "Gait", &gait_value, gait_items[:]) {
        gait = shared.WagonGait(gait_value)
    }

    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }

    if section_header(ctx, .Suspension, "Suspension") {
        // The wheel mounts are placed from the travel, so a new travel rebuilds the wagon
        rebuild |= b3o.UiSlider(ui, "Travel (m)", &tuning.suspensionTravel, 0.01, 0.4)
        changed |= b3o.UiSlider(ui, "Rest Length (m)", &tuning.suspensionRestLength, 0, 0.5)
        changed |= b3o.UiSlider(ui, "Spring Hertz", &tuning.suspensionHertz, 0.5, 10)
        changed |= b3o.UiSlider(ui, "Rebound Damping", &tuning.suspensionDampingRatio, 0, 2)
        changed |= b3o.UiSlider(ui, "Bump Damping", &tuning.bumpDampingRatio, 0, 2)
        changed |= b3o.UiSlider(ui, "Max Spring Force (W)", &tuning.maxSuspensionForce, 0.1, 4)
        changed |= b3o.UiSlider(ui, "Stop Hertz", &tuning.bumpStopHertz, 0, 30)
        changed |= b3o.UiSlider(ui, "Stop Damping", &tuning.bumpStopDampingRatio, 0, 2)
    }

    if section_header(ctx, .Tires, "Tires") {
        changed |= b3o.UiSlider(ui, "Lateral Friction", &tuning.lateralFriction, 0, 1.5)
        changed |= b3o.UiSlider(ui, "Rolling Friction", &tuning.rollingFriction, 0, 1.5)
        changed |= b3o.UiSlider(ui, "Rolling Resistance", &tuning.rollingResistance, 0, 0.2)
        changed |= b3o.UiSlider(ui, "Brake Force (W)", &tuning.brakeForce, 0, 1)
        changed |= b3o.UiSlider(ui, "Tire Force Height (m)", &tuning.tireForceHeight, 0, 0.6)
        changed |= slider_degrees(ctx, 0, "Max Ground Angle (deg)", &tuning.maxGroundAngle, 10, 89)
    }

    if section_header(ctx, .Steering, "Steering") {
        changed |= slider_degrees(ctx, 1, "Steer Rate (deg/s)", &tuning.steerRate, 5, 180)
        changed |= slider_degrees(ctx, 2, "Cramp Limit (deg)", &tuning.maxSteer, 5, 80)
        changed |= b3o.UiSlider(ui, "Max Lateral Accel (g)", &tuning.maxLateralAcceleration, 0.05, 2)
    }

    if section_header(ctx, .AntiRoll, "Anti Roll") {
        changed |= b3o.UiSlider(ui, "Anti Roll Torque (W*T)", &tuning.maxRollTorque, 0, 4)
        changed |= b3o.UiSlider(ui, "Anti Roll Hertz", &tuning.rollHertz, 0.1, 10)
        changed |= b3o.UiSlider(ui, "Anti Roll Damping", &tuning.rollDampingRatio, 0, 2)
    }

    if section_header(ctx, .Draft, "Draft") {
        changed |= b3o.UiSlider(ui, "Draft Gain", &tuning.draftGain, 0.5, 20)
        changed |= b3o.UiSlider(ui, "Holdback (W)", &tuning.holdback, 0, 0.5)
        changed |= b3o.UiSlider(ui, "Strain Draft (W)", &tuning.strainDraft, 0, 1.5)
        changed |= b3o.UiSlider(ui, "Strain Speed (m/s)", &tuning.strainSpeed, 0, 3)
        changed |= b3o.UiSlider(ui, "Strain Duration (s)", &tuning.strainDuration, 0, 10)
        changed |= b3o.UiSlider(ui, "Strain Recovery (s)", &tuning.strainRecovery, 0, 30)
    }

    if section_header(ctx, .Gaits, "Gaits") {
        for index in shared.WagonGait {
            if index == .Halt {
                continue
            }

            b3o.UiLabel(ui, gait_names[index])
            min_speed: f32 = -3.0 if index == .Back else 0.5
            max_speed: f32 = -0.2 if index == .Back else 20.0
            changed |= b3o.UiSlider(ui, "Speed (m/s)", &tuning.gaitSpeed[index], min_speed, max_speed)
            changed |= b3o.UiSlider(ui, "Draft (W)", &tuning.draft[index], 0, 1)
        }
    }

    if section_header(ctx, .Horse, "Horse") {
        changed |= b3o.UiSlider(ui, "Pitch Hertz", &tuning.horsePitchHertz, 0, 10)
        changed |= b3o.UiSlider(ui, "Pitch Damping", &tuning.horsePitchDampingRatio, 0, 2)
        changed |= slider_degrees(ctx, 3, "Min Shaft Pitch (deg)", &tuning.minShaftPitch, -60, 0)
        changed |= slider_degrees(ctx, 4, "Max Shaft Pitch (deg)", &tuning.maxShaftPitch, 0, 60)
        changed |= slider_degrees(ctx, 5, "Min Body Pitch (deg)", &tuning.minHorsePitch, -60, 0)
        changed |= slider_degrees(ctx, 6, "Max Body Pitch (deg)", &tuning.maxHorsePitch, 0, 60)

        // The mass is fixed at creation, so a new mass rebuilds the wagon where it stands
        rebuild |= b3o.UiSlider(ui, "Horse Mass (kg)", &horse_mass, 10, 1000)
    }

    if section_header(ctx, .Hull, "Hull") {
        rebuild |= b3o.UiSlider(ui, "Mass (kg)", &mass, 200, 4000)
        changed |= b3o.UiSlider(ui, "Bumper Friction", &tuning.bumperFriction, 0, 1)
        rebuild |= b3o.UiSlider(ui, "Rear (m)", &hull.rear, -3, -1)
        rebuild |= b3o.UiSlider(ui, "Shoulder (m)", &hull.shoulder, 0.5, 2.5)
        rebuild |= b3o.UiSlider(ui, "Nose (m)", &hull.nose, 1, 3)
        rebuild |= b3o.UiSlider(ui, "Half Width (m)", &hull.halfWidth, 0.5, 1.2)
        rebuild |= b3o.UiSlider(ui, "Bottom (m)", &hull.bottom, 0.2, 0.9)
        rebuild |= b3o.UiSlider(ui, "Top (m)", &hull.top, 1, 2.5)
        rebuild |= b3o.UiSlider(ui, "Nose Bottom (m)", &hull.noseBottom, 0.3, 2.4)
        if b3o.UiButton(ui, "Reset Hull") {
            hull = shared.GetDefaultWagonHull()
            rebuild = true
        }
    }

    if changed {
        shared.SetWagonTuning(&wagon, &tuning)
    }

    if rebuild {
        transform: b3.WorldTransform = b3.Body_GetTransform(wagon.chassisId)
        shared.DestroyWagon(&wagon)
        create_wagon_body(ctx, transform.p, transform.q)
    }
}

// Code before Sample::Step() of the C++ Step. The draft force accumulates until the world steps, so
// the wagon only updates on a step that runs (`dt` is 0 otherwise).
wagon_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    steer_input = 0

    if ctx.third_person {
        steer_input += tuning.maxSteer if ctx.input.key_down[.A] else 0
        steer_input -= tuning.maxSteer if ctx.input.key_down[.D] else 0
    }

    input: shared.WagonInput
    input.gait = gait
    input.steer = steer_input
    input.brake = gait == .Halt || ctx.input.key_down[.SPACE]

    if dt > 0 {
        shared.UpdateWagon(&wagon, input, dt)
    }
}

draw_wagon :: proc() {
    for index in shared.WagonWheelIndex {
        wheel: ^shared.WagonWheel = &wagon.wheels[index]
        wheel_transform: b3.WorldTransform = shared.GetWagonWheelTransform(&wagon, index)
        wheel_hull: ^b3.HullData = front_wheel_hull if wheel.steered else rear_wheel_hull

        color: b3.HexColor = .Peru
        if wheel.grounded == false {
            color = .Gray
        } else if wheel.saturated {
            color = .Red
        }

        b3o.DrawHull(wheel_transform, wheel_hull, b3o.MakeColor(color))

        if wheel.grounded {
            b3o.DrawPoint(wheel.contactPoint, 6, b3o.MakeColor(.Yellow))
        }
    }

    // Front gear: the axle between the front hubs and a cross at the kingbolt
    left: b3.Pos = shared.GetWagonWheelTransform(&wagon, .FrontLeft).p
    right: b3.Pos = shared.GetWagonWheelTransform(&wagon, .FrontRight).p
    b3o.DrawLine(left, right, b3o.MakeColor(.SaddleBrown))
    kingbolt: b3.Pos = shared.GetWagonKingbolt(&wagon)
    b3o.DrawCross(kingbolt, 0.15, b3o.MakeColor(.Orange))

    // Shafts hinge at the front gear and rest in the tugs on the horse's back
    horse: b3.WorldTransform = wagon.horseTransform
    side: b3.Vec3 = b3.RotateVector(horse.q, b3.Vec3_axisZ)
    shaft_spacing: f32 = 0.35
    for i in 0 ..< 2 {
        s: f32 = shaft_spacing if i == 0 else -shaft_spacing
        a: b3.Pos = kingbolt + s * side
        b: b3.Pos = a + wagon.shaftLength * wagon.shaftDirection
        b3o.DrawLine(a, b, b3o.MakeColor(.Sienna))
    }

    tug: b3.Pos = shared.GetWagonTug(&wagon)
    b3o.DrawCross(tug, 0.1, b3o.MakeColor(.Orange))

    for i in 0 ..< 2 {
        color: b3.HexColor = .Yellow if wagon.hoofGrounded[i] else .Gray
        b3o.DrawPoint(wagon.hooves[i], 6, b3o.MakeColor(color))
    }

    // Draft force at the kingbolt, scaled by the wagon weight
    if wagon.draftForce != 0 {
        draft: b3.Vec3 = (2 * wagon.draftForce / wagon.weight) * wagon.shaftDirection
        b3o.DrawArrow(kingbolt, kingbolt + draft, b3o.MakeColor(.Cyan))
    }
}

// Code after Sample::Step() of the C++ Step, and Render()
wagon_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step && ctx.hertz > 0 {
        shared.UpdateWagonResults(&wagon, 1 / ctx.hertz)
    }

    if ctx.third_person {
        ctx.camera.pivot = b3.Body_GetPosition(wagon.chassisId)
        b3o.CameraUpdate(&ctx.camera)
    }

    draw_wagon()

    degrees: f32 = 180 / b3.PI
    awake: bool = b3.Body_IsAwake(wagon.chassisId)
    gait_names: [shared.WagonGait]string = shared.WAGON_GAIT_NAMES
    b3o.DrawTextLine(ctx, "gait = %s, speed = %.2f m/s, steer = %.1f deg (limit %.1f), draft = %.2f W, brake = %s, %s",
        gait_names[wagon.gait], wagon.speed, wagon.steer * degrees, wagon.steerLimit * degrees,
        wagon.draftForce / wagon.weight, "on" if wagon.brake else "off", "awake" if awake else "asleep")
    b3o.DrawTextLine(ctx, "strain = %.0f%%, used %.1f of %.1f s%s", 100 * wagon.strain, wagon.strainTime,
        tuning.strainDuration, ", spent" if wagon.strainSpent else "")
    b3o.DrawTextLine(ctx, "shaft pitch = %.1f deg (target %.1f)%s", wagon.shaftPitch * degrees,
        wagon.targetShaftPitch * degrees,
        "" if wagon.hoofGrounded[0] || wagon.hoofGrounded[1] else ", horse off the ground")
    b3o.DrawTextLine(ctx, "horse off pose = %.1f cm, %.1f deg, contacts = %d", 100 * wagon.horseOffset,
        wagon.horseOffsetAngle * degrees, wagon.horseContactCount)
    if b3.Joint_IsValid(wagon.rollJointId) {
        max_torque: f32 = tuning.maxRollTorque * wagon.weight * wagon.halfTrack
        b3o.DrawTextLine(ctx, "anti roll torque = %.0f of %.0f N*m", wagon.rollTorque, max_torque)
    }

    names: [shared.WagonWheelIndex]string = {.FrontLeft = "front left", .FrontRight = "front right", .RearLeft = "rear left", .RearRight = "rear right"}
    for index in shared.WagonWheelIndex {
        wheel: ^shared.WagonWheel = &wagon.wheels[index]
        if wheel.grounded == false {
            b3o.DrawTextLine(ctx, "%-11s  in the air", names[index])
            continue
        }

        compression: f32 = tuning.suspensionTravel - wheel.suspensionLength
        b3o.DrawTextLine(ctx, "%-11s  compression %5.1f cm  N %6.0f  lateral %6.0f  rolling %6.0f  %s", names[index],
            100 * compression, wheel.normalForce, wheel.lateralForce, wheel.rollingForce,
            "saturated" if wheel.saturated else "")
    }
}
