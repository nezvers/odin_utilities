// Port of box3d/samples/sample_restitution.cpp
package box3d_sample_restitution

import "core:fmt"
import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

@(init)
register_restitution :: proc "contextless" () {
    b3o.RegisterSample({category = "Restitution", name = "Varying", create = varying_create, controls = varying_controls, render = varying_render})
    b3o.RegisterSample({category = "Restitution", name = "Single Box Restitution", create = single_box_create, render = single_box_render})
    b3o.RegisterSample({category = "Restitution", name = "Single Sphere Restitution", create = single_sphere_create, render = single_sphere_render})
    b3o.RegisterSample({category = "Restitution", name = "Sphere Stack Restitution", create = sphere_stack_create, controls = sphere_stack_controls, render = sphere_stack_render})
    b3o.RegisterSample({category = "Restitution", name = "Restitution Propagation", create = propagation_create, controls = propagation_controls, render = propagation_render})
    b3o.RegisterSample({category = "Restitution", name = "Box Restitution", create = box_create, controls = box_controls, render = box_render})
    b3o.RegisterSample({category = "Restitution", name = "Rotated Box Restitution", create = rotated_create, controls = rotated_controls, render = rotated_render})
    b3o.RegisterSample({category = "Restitution", name = "Two Box Restitution", create = two_box_create, render = two_box_render})
    b3o.RegisterSample({category = "Restitution", name = "Sphere Restitution", create = sphere_restitution_create})
    b3o.RegisterSample({category = "Restitution", name = "Bounce Impulse", create = bounce_create, controls = bounce_controls, render = bounce_render})
}

// SetGroundShape of the C++ samples only tells the debug renderer which shape is the ground; the framework has no such mode.
// not ported: SetGroundShape

// The name of a body is copied by the world: a stack buffer is enough
@(private="file")
name_restitution :: proc(buffer: ^[32]byte, value: f32) -> cstring {
    buffer^ = {}
    _ = fmt.bprintf(buffer[:31], "%.2f", value)
    return cstring(raw_data(buffer[:]))
}

@(private="file")
make_flat_ground :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = 0
    box: b3.BoxHull = b3.MakeBoxHull(40, 1, 40)
    _ = b3.CreateHullShape(ground_id, shape_def, &box.base)
}

@(private="file")
draw_energy :: proc(ctx: ^b3o.SampleContext, energy: b3o.MechanicalEnergy, start_energy, peak_energy: f32) {
    total: f32 = b3o.MechanicalEnergyTotal(energy)
    scale: f32 = 100 / start_energy if start_energy != 0 else 0
    b3o.DrawTextLine(ctx, "kinetic   = %.3f J linear + %.3f J angular", energy.linear, energy.angular)
    b3o.DrawTextLine(ctx, "potential = %.3f J", energy.potential)
    b3o.DrawTextLine(ctx, "total     = %.3f J (%.2f%% of start, peak %.2f%%)", total, scale * total, scale * peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Varying: restitution is approximate since Box3D uses speculative collision
// ------------------------------------------------------------------------------------------------

@(private="file") VARYING_COUNT :: 40
@(private="file") varying_body_ids: [VARYING_COUNT]b3.BodyId
@(private="file") varying_shape_type: i32 // 0 sphere, 1 box

@(private="file")
varying_create_bodies :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< VARYING_COUNT {
        if b3.IS_NON_NULL(varying_body_ids[i]) {
            b3.DestroyBody(varying_body_ids[i])
            varying_body_ids[i] = b3.nullBodyId
        }
    }

    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    box: b3.BoxHull = b3.MakeCubeHull(0.5)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1
    shape_def.baseMaterial.restitution = 0
    shape_def.baseMaterial.friction = 0

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    dr: f32 = 1.0 / f32(VARYING_COUNT - 1 if VARYING_COUNT > 1 else 1)
    x: f32 = -1.0 * f32(VARYING_COUNT - 1)
    dx: f32 = 2

    name_buffer: [32]byte
    for i in 0 ..< VARYING_COUNT {
        body_def.name = name_restitution(&name_buffer, shape_def.baseMaterial.restitution)
        body_def.position = {x, 40, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        varying_body_ids[i] = body_id

        if varying_shape_type == 0 {
            _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
        } else {
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        }

        shape_def.baseMaterial.restitution += dr
        x += dx
    }
}

varying_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 85, {0, 20, 0})
    }
    b3o.AddGroundBox(ctx, 50)
    varying_body_ids = {}
    varying_shape_type = 0
    varying_create_bodies(ctx)
}

varying_controls :: proc(ctx: ^b3o.SampleContext) {
    changed: bool = b3o.UiCombo(ctx.ui, "Shape", &varying_shape_type, {"Sphere", "Box"})
    // the button is evaluated even when the combo changed so it draws and keeps its state
    if b3o.UiButton(ctx.ui, "Reset") { changed = true }
    if changed {
        varying_create_bodies(ctx)
    }
}

varying_render :: proc(ctx: ^b3o.SampleContext) {
    h: f32 = 1.0 * VARYING_COUNT
    b3o.DrawLine({-h, 40.5, 0}, {h, 40.5, 0}, b3o.MakeColor(.Red))
}

// ------------------------------------------------------------------------------------------------
// Single Box Restitution
// ------------------------------------------------------------------------------------------------

@(private="file") single_box_body_id: b3.BodyId
@(private="file") single_box_max_y: f32
@(private="file") single_box_start_energy: f32
@(private="file") single_box_peak_energy: f32
@(private="file") single_box_height: f32

single_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 16, {0, 3, 0})
    }
    b3o.AddGroundBox(ctx, 4)

    single_box_height = 5
    single_box_max_y = 5

    box: b3.BoxHull = b3.MakeCubeHull(0.5)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1
    shape_def.baseMaterial.restitution = 1
    shape_def.baseMaterial.friction = 0
    shape_def.enableHitEvents = true

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, single_box_height, 0}
    // not ported: BodyDef.safetyFactor does not exist in vendor:box3d (0.01)
    single_box_body_id = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(single_box_body_id, shape_def, &box.base)

    ids: [1]b3.BodyId = {single_box_body_id}
    single_box_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, ids[:]))
    single_box_peak_energy = single_box_start_energy
}

single_box_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawLine({-4, single_box_height + 0.5, 0}, {4, single_box_height + 0.5, 0}, b3o.MakeColor(.Red))

    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)

    p: b3.Pos = b3.Body_GetPosition(single_box_body_id)
    if events.hitCount == 1 {
        single_box_max_y = f32(p.y)
    } else {
        single_box_max_y = max(single_box_max_y, f32(p.y))
    }

    b3o.DrawTextLine(ctx, "maxY = %.2f", single_box_max_y)

    ids: [1]b3.BodyId = {single_box_body_id}
    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, ids[:])
    single_box_peak_energy = max(single_box_peak_energy, b3o.MechanicalEnergyTotal(energy))
    draw_energy(ctx, energy, single_box_start_energy, single_box_peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Single Sphere Restitution
// ------------------------------------------------------------------------------------------------

@(private="file") single_sphere_body_id: b3.BodyId
@(private="file") single_sphere_max_y: f32
@(private="file") single_sphere_start_energy: f32
@(private="file") single_sphere_peak_energy: f32

single_sphere_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 24, {0, 5, 0})
    }
    b3o.AddGroundBox(ctx, 4)

    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1
    shape_def.baseMaterial.restitution = 1
    shape_def.baseMaterial.friction = 0
    shape_def.enableHitEvents = true

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 10, 0}
    // not ported: BodyDef.safetyFactor does not exist in vendor:box3d (0.01)
    single_sphere_body_id = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateSphereShape(single_sphere_body_id, shape_def, &sphere)

    single_sphere_max_y = f32(body_def.position.y)

    ids: [1]b3.BodyId = {single_sphere_body_id}
    single_sphere_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, ids[:]))
    single_sphere_peak_energy = single_sphere_start_energy
}

single_sphere_render :: proc(ctx: ^b3o.SampleContext) {
    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)

    p: b3.Pos = b3.Body_GetPosition(single_sphere_body_id)
    if events.hitCount == 1 {
        single_sphere_max_y = f32(p.y)
    } else {
        single_sphere_max_y = max(single_sphere_max_y, f32(p.y))
    }

    b3o.DrawLine({-4, 10.5, 0}, {4, 10.5, 0}, b3o.MakeColor(.Red))

    b3o.DrawTextLine(ctx, "maxY = %.2f", single_sphere_max_y)

    ids: [1]b3.BodyId = {single_sphere_body_id}
    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, ids[:])
    single_sphere_peak_energy = max(single_sphere_peak_energy, b3o.MechanicalEnergyTotal(energy))
    draw_energy(ctx, energy, single_sphere_start_energy, single_sphere_peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Sphere Stack Restitution: similar to the MeasureSupportedBounce unit test
// ------------------------------------------------------------------------------------------------

@(private="file") SPHERE_STACK_IMPACT_SPEED :: 5.0
@(private="file") SPHERE_STACK_MAX_COUNT :: 3
@(private="file") sphere_stack_body_ids: [SPHERE_STACK_MAX_COUNT + 1]b3.BodyId
@(private="file") sphere_stack_impactor_id: b3.BodyId
@(private="file") sphere_stack_body_count: int
@(private="file") sphere_stack_count: i32
@(private="file") sphere_stack_restitution: f32
@(private="file") sphere_stack_start_height: f32
@(private="file") sphere_stack_coefficient: f32
@(private="file") sphere_stack_start_energy: f32
@(private="file") sphere_stack_peak_energy: f32
@(private="file") sphere_stack_gravity: bool
@(private="file") sphere_stack_latched: bool
@(private="file") sphere_stack_hit: bool

@(private="file")
sphere_stack_create_ball :: proc(ctx: ^b3o.SampleContext, y, velocity_y, restitution: f32, hit_events: bool) -> b3.BodyId {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, y, 0}
    body_def.linearVelocity = {0, velocity_y, 0}
    body_def.enableSleep = false
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = restitution
    shape_def.enableHitEvents = hit_events
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

    return body_id
}

@(private="file")
sphere_stack_create_scene :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< sphere_stack_body_count {
        b3.DestroyBody(sphere_stack_body_ids[i])
    }
    sphere_stack_body_count = 0

    if sphere_stack_gravity {
        b3.World_SetGravity(ctx.world, {0, -10, 0})
    } else {
        b3.World_SetGravity(ctx.world, b3.Vec3_zero)
    }

    for i in 0 ..< int(sphere_stack_count) {
        sphere_stack_body_ids[sphere_stack_body_count] = sphere_stack_create_ball(ctx, 0.5 + 1.0 * f32(i), 0, 0, false)
        sphere_stack_body_count += 1
    }

    // Start half a step of travel above contact so the impact lands mid step, matching the test
    sphere_stack_start_height = 0.5 + 1.0 * f32(sphere_stack_count) + 0.5 * SPHERE_STACK_IMPACT_SPEED * (1.0 / 60.0)

    sphere_stack_impactor_id = sphere_stack_create_ball(ctx, sphere_stack_start_height, -SPHERE_STACK_IMPACT_SPEED, sphere_stack_restitution, true)
    sphere_stack_body_ids[sphere_stack_body_count] = sphere_stack_impactor_id
    sphere_stack_body_count += 1

    sphere_stack_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, sphere_stack_body_ids[:sphere_stack_body_count]))
    sphere_stack_peak_energy = sphere_stack_start_energy

    sphere_stack_coefficient = 0
    sphere_stack_latched = false
    sphere_stack_hit = false
}

sphere_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 12, {0, 2.5, 0})
    }

    sphere_stack_body_ids = {}
    sphere_stack_impactor_id = b3.nullBodyId
    sphere_stack_body_count = 0
    sphere_stack_count = 2
    sphere_stack_restitution = 1
    sphere_stack_start_height = 0
    sphere_stack_coefficient = 0
    sphere_stack_start_energy = 0
    sphere_stack_peak_energy = 0
    sphere_stack_gravity = false
    sphere_stack_latched = false
    sphere_stack_hit = false

    make_flat_ground(ctx)
    sphere_stack_create_scene(ctx)
}

sphere_stack_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = false
    if b3o.UiSlider(ctx.ui, "Restitution", &sphere_stack_restitution, 0, 1) { rebuild = true }
    if b3o.UiSliderInt(ctx.ui, "Stack", &sphere_stack_count, 0, SPHERE_STACK_MAX_COUNT) { rebuild = true }
    if b3o.UiCheckbox(ctx.ui, "Gravity", &sphere_stack_gravity) { rebuild = true }
    if b3o.UiButton(ctx.ui, "Reset") { rebuild = true }
    if rebuild {
        sphere_stack_create_scene(ctx)
    }
}

sphere_stack_render :: proc(ctx: ^b3o.SampleContext) {
    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    if events.hitCount > 0 {
        sphere_stack_hit = true
    }

    vy: f32 = b3.Body_GetLinearVelocity(sphere_stack_impactor_id).y

    // The rebound only means something once the impact has happened and the impactor is leaving
    if !sphere_stack_latched && sphere_stack_hit && vy > 0 {
        sphere_stack_coefficient = vy / SPHERE_STACK_IMPACT_SPEED
        sphere_stack_latched = true
    }

    support_speed: f32 = 0
    for i in 0 ..< int(sphere_stack_count) {
        support_speed = max(support_speed, b3.Length(b3.Body_GetLinearVelocity(sphere_stack_body_ids[i])))
    }

    b3o.DrawLine({-2, sphere_stack_start_height, 0}, {2, sphere_stack_start_height, 0}, b3o.MakeColor(.Red))

    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, sphere_stack_body_ids[:sphere_stack_body_count])
    sphere_stack_peak_energy = max(sphere_stack_peak_energy, b3o.MechanicalEnergyTotal(energy))

    b3o.DrawTextLine(ctx, "impactor vy = %.3f m/s", vy)
    b3o.DrawTextLine(ctx, "coefficient = %.4f live (target %.2f)", vy / SPHERE_STACK_IMPACT_SPEED, sphere_stack_restitution)
    if sphere_stack_latched {
        b3o.DrawTextLine(ctx, "coefficient = %.4f at first rebound", sphere_stack_coefficient)
    }
    b3o.DrawTextLine(ctx, "support speed = %.4f m/s", support_speed)
    draw_energy(ctx, energy, sphere_stack_start_energy, sphere_stack_peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Restitution Propagation
// ------------------------------------------------------------------------------------------------

@(private="file") PROPAGATION_COLUMNS :: 3
@(private="file") PROPAGATION_DROP_HEIGHT :: 5.0
@(private="file") propagation_body_ids: [2 * PROPAGATION_COLUMNS]b3.BodyId
@(private="file") propagation_ball_ids: [PROPAGATION_COLUMNS]b3.BodyId
@(private="file") propagation_crate_ids: [PROPAGATION_COLUMNS]b3.BodyId
@(private="file") propagation_rest_height: [PROPAGATION_COLUMNS]f32
@(private="file") propagation_apex: [PROPAGATION_COLUMNS]f32
@(private="file") propagation_rebounding: [PROPAGATION_COLUMNS]bool
@(private="file") propagation_done: [PROPAGATION_COLUMNS]bool
@(private="file") propagation_body_count: int
@(private="file") propagation_crate_count: int
@(private="file") propagation_restitution: f32
@(private="file") propagation_kick: f32

@(private="file")
propagation_create_scene :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< propagation_body_count {
        b3.DestroyBody(propagation_body_ids[i])
    }
    propagation_body_count = 0
    propagation_crate_count = 0
    propagation_kick = 0

    box: b3.BoxHull = b3.MakeCubeHull(0.5)
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}

    for column in 0 ..< PROPAGATION_COLUMNS {
        x: f32 = 4.0 * f32(column - 1)

        for k in 0 ..< column {
            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.type = .dynamicBody
            body_def.position = {x, 0.5 + 1.0 * f32(k), 0}
            body_def.enableSleep = false
            crate_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

            shape_def: b3.ShapeDef = b3.DefaultShapeDef()
            _ = b3.CreateHullShape(crate_id, shape_def, &box.base)

            propagation_body_ids[propagation_body_count] = crate_id
            propagation_body_count += 1
            propagation_crate_ids[propagation_crate_count] = crate_id
            propagation_crate_count += 1
        }

        propagation_rest_height[column] = 0.5 + 1.0 * f32(column)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {x, propagation_rest_height[column] + PROPAGATION_DROP_HEIGHT, 0}
        body_def.enableSleep = false
        ball_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.restitution = propagation_restitution
        _ = b3.CreateSphereShape(ball_id, shape_def, &sphere)

        propagation_body_ids[propagation_body_count] = ball_id
        propagation_body_count += 1
        propagation_ball_ids[column] = ball_id
        propagation_apex[column] = 0
        propagation_rebounding[column] = false
        propagation_done[column] = false
    }
}

propagation_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 10, 24, {0, 4, 0})
    }
    propagation_body_ids = {}
    propagation_ball_ids = {}
    propagation_crate_ids = {}
    propagation_rest_height = {}
    propagation_apex = {}
    propagation_rebounding = {}
    propagation_done = {}
    propagation_body_count = 0
    propagation_crate_count = 0
    propagation_restitution = 0.9
    propagation_kick = 0

    b3o.AddGroundBox(ctx, 40)
    propagation_create_scene(ctx)
}

propagation_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = b3o.UiSlider(ctx.ui, "Restitution", &propagation_restitution, 0, 1)
    if b3o.UiButton(ctx.ui, "Reset") { rebuild = true }
    if rebuild {
        propagation_create_scene(ctx)
    }
}

propagation_render :: proc(ctx: ^b3o.SampleContext) {
    labels: [PROPAGATION_COLUMNS]string = {"ground", "one crate", "two crates"}

    for column in 0 ..< PROPAGATION_COLUMNS {
        v: b3.Vec3 = b3.Body_GetLinearVelocity(propagation_ball_ids[column])
        height: f32 = f32(b3.Body_GetPosition(propagation_ball_ids[column]).y) - propagation_rest_height[column]

        // The ball starts at rest and falls, so upward velocity means it bounced
        if !propagation_rebounding[column] && v.y > 0 {
            propagation_rebounding[column] = true
        }

        if propagation_rebounding[column] && !propagation_done[column] {
            propagation_apex[column] = max(propagation_apex[column], height)
            if v.y < 0 {
                propagation_done[column] = true
            }
        }

        x: f32 = 4.0 * f32(column - 1)
        drop_y: f32 = propagation_rest_height[column] + PROPAGATION_DROP_HEIGHT
        b3o.DrawLine({x - 1, drop_y, 0}, {x + 1, drop_y, 0}, b3o.MakeColor(.Red))
        if propagation_apex[column] > 0 {
            apex_y: f32 = propagation_rest_height[column] + propagation_apex[column]
            b3o.DrawLine({x - 1, apex_y, 0}, {x + 1, apex_y, 0}, b3o.MakeColor(.Green))
        }

        b3o.DrawTextLine(ctx, "%s: apex %.2f m (%.0f%% of drop)", labels[column], propagation_apex[column],
            100 * propagation_apex[column] / PROPAGATION_DROP_HEIGHT)
    }

    for i in 0 ..< propagation_crate_count {
        propagation_kick = max(propagation_kick, b3.Length(b3.Body_GetLinearVelocity(propagation_crate_ids[i])))
    }

    b3o.DrawTextLine(ctx, "peak crate speed %.2f m/s", propagation_kick)
}

// ------------------------------------------------------------------------------------------------
// Box Restitution: similar to the MeasureFlatBounce and SpinTest unit tests
// ------------------------------------------------------------------------------------------------

@(private="file") BOX_IMPACT_SPEED :: 5.0
@(private="file") box_id: b3.BodyId
@(private="file") box_restitution: f32
@(private="file") box_spin: f32
@(private="file") box_coefficient: f32
@(private="file") box_start_energy: f32
@(private="file") box_peak_energy: f32
@(private="file") box_latched: bool
@(private="file") box_hit: bool

@(private="file")
box_create_scene :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(box_id) {
        b3.DestroyBody(box_id)
    }

    // Start half a step of travel above contact so the impact lands mid step, matching the test
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 0.25 + 0.5 * BOX_IMPACT_SPEED * (1.0 / 60.0), 0}
    body_def.linearVelocity = {0, -BOX_IMPACT_SPEED, 0}
    body_def.angularVelocity = {0, 0, box_spin}
    body_def.enableSleep = false
    box_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = box_restitution
    shape_def.enableHitEvents = true
    box: b3.BoxHull = b3.MakeBoxHull(1, 0.25, 1)
    _ = b3.CreateHullShape(box_id, shape_def, &box.base)

    ids: [1]b3.BodyId = {box_id}
    box_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, ids[:]))
    box_peak_energy = box_start_energy

    box_coefficient = 0
    box_latched = false
    box_hit = false
}

box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 14, {0, 3, 0})
    }
    box_id = b3.nullBodyId
    box_restitution = 0.9
    box_spin = 0
    box_coefficient = 0
    box_start_energy = 0
    box_peak_energy = 0
    box_latched = false
    box_hit = false

    // Gravity would bias the measured coefficient
    b3.World_SetGravity(ctx.world, b3.Vec3_zero)

    make_flat_ground(ctx)
    box_create_scene(ctx)
}

box_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = false
    if b3o.UiSlider(ctx.ui, "Restitution", &box_restitution, 0, 1) { rebuild = true }
    if b3o.UiSlider(ctx.ui, "Spin", &box_spin, 0, 2) { rebuild = true }
    if b3o.UiButton(ctx.ui, "Reset") { rebuild = true }
    if rebuild {
        box_create_scene(ctx)
    }
}

box_render :: proc(ctx: ^b3o.SampleContext) {
    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    if events.hitCount > 0 {
        box_hit = true
    }

    vy: f32 = b3.Body_GetLinearVelocity(box_id).y
    w: b3.Vec3 = b3.Body_GetAngularVelocity(box_id)

    if !box_latched && box_hit && vy > 0 {
        box_coefficient = vy / BOX_IMPACT_SPEED
        box_latched = true
    }

    yellow: b3o.Vec4 = b3o.MakeColor(.Yellow)
    b3o.DrawPoint(b3.Body_GetWorldPoint(box_id, {-1, -0.25, -1}), 8, yellow)
    b3o.DrawPoint(b3.Body_GetWorldPoint(box_id, {1, -0.25, -1}), 8, yellow)
    b3o.DrawPoint(b3.Body_GetWorldPoint(box_id, {-1, -0.25, 1}), 8, yellow)
    b3o.DrawPoint(b3.Body_GetWorldPoint(box_id, {1, -0.25, 1}), 8, yellow)

    ids: [1]b3.BodyId = {box_id}
    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, ids[:])
    box_peak_energy = max(box_peak_energy, b3o.MechanicalEnergyTotal(energy))

    b3o.DrawTextLine(ctx, "vy = %.3f m/s", vy)
    b3o.DrawTextLine(ctx, "coefficient = %.4f live (target %.2f)", vy / BOX_IMPACT_SPEED, box_restitution)
    if box_latched {
        b3o.DrawTextLine(ctx, "coefficient = %.4f at first rebound", box_coefficient)
    }

    // The spin is about z, so any x or y component is residual from the sequential point solve
    b3o.DrawTextLine(ctx, "spin in = %.2f, spin out = %.4f (ideal %.2f at e = 1)", box_spin, w.z, -box_spin)
    b3o.DrawTextLine(ctx, "off axis spin = %.4f rad/s", math.sqrt(w.x * w.x + w.y * w.y))

    draw_energy(ctx, energy, box_start_energy, box_peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Rotated Box Restitution
// ------------------------------------------------------------------------------------------------

@(private="file") ROTATED_COUNT :: 12
@(private="file") ROTATED_DROP_HEIGHT :: 10.0
@(private="file") rotated_body_ids: [ROTATED_COUNT]b3.BodyId
@(private="file") rotated_start_energy: [ROTATED_COUNT]f32
@(private="file") rotated_restitution: f32
@(private="file") rotated_friction: f32
@(private="file") rotated_safety_factor: f32

@(private="file")
rotated_create_scene :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< ROTATED_COUNT {
        if b3.IS_NON_NULL(rotated_body_ids[i]) {
            b3.DestroyBody(rotated_body_ids[i])
            rotated_body_ids[i] = b3.nullBodyId
        }
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    // not ported: BodyDef.safetyFactor does not exist in vendor:box3d (rotated_safety_factor)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = rotated_friction
    shape_def.baseMaterial.restitution = rotated_restitution

    // Boxes in a negative group never collide with each other
    shape_def.filter.groupIndex = -1

    box: b3.BoxHull = b3.MakeCubeHull(0.5)

    // A cube repeats every quarter turn
    dq: f32 = 0.5 * b3.PI / ROTATED_COUNT
    x: f32 = -1.0 * f32(ROTATED_COUNT - 1)

    for i in 0 ..< ROTATED_COUNT {
        body_def.position = {x, ROTATED_DROP_HEIGHT, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, f32(i) * dq)
        rotated_body_ids[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(rotated_body_ids[i], shape_def, &box.base)

        ids: [1]b3.BodyId = {rotated_body_ids[i]}
        rotated_start_energy[i] = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, ids[:]))

        x += 2
    }
}

rotated_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 36, {0, 5, 0})
    }
    rotated_body_ids = {}
    rotated_start_energy = {}
    rotated_restitution = 0.9
    rotated_friction = 0
    rotated_safety_factor = 0.5

    b3o.AddGroundBox(ctx, 2 * ROTATED_COUNT + 1)
    rotated_create_scene(ctx)
}

rotated_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = false
    if b3o.UiSlider(ctx.ui, "Restitution", &rotated_restitution, 0, 1) { rebuild = true }
    if b3o.UiSlider(ctx.ui, "Friction", &rotated_friction, 0, 1) { rebuild = true }
    if b3o.UiSlider(ctx.ui, "Safety Factor", &rotated_safety_factor, 0.01, 0.5) { rebuild = true }
    if b3o.UiButton(ctx.ui, "Reset") { rebuild = true }
    if rebuild {
        rotated_create_scene(ctx)
    }
}

rotated_render :: proc(ctx: ^b3o.SampleContext) {
    h: f32 = 1.0 * ROTATED_COUNT
    b3o.DrawLine({-h, ROTATED_DROP_HEIGHT + 0.5, 0}, {h, ROTATED_DROP_HEIGHT + 0.5, 0}, b3o.MakeColor(.Red))

    min_percent: f32 = 0
    max_percent: f32 = 0
    x: f32 = -1.0 * f32(ROTATED_COUNT - 1)
    white: b3o.Vec4 = b3o.MakeColor(.White)

    for i in 0 ..< ROTATED_COUNT {
        ids: [1]b3.BodyId = {rotated_body_ids[i]}
        total: f32 = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, ids[:]))

        percent: f32 = 100 * total / rotated_start_energy[i] if rotated_start_energy[i] != 0 else 0
        min_percent = percent if i == 0 else min(min_percent, percent)
        max_percent = percent if i == 0 else max(max_percent, percent)

        b3o.DrawString3D({x - 0.5, ROTATED_DROP_HEIGHT + 1.5, 0}, white, "%.1f%%", percent)
        x += 2
    }

    b3o.DrawTextLine(ctx, "energy: min %.2f%%, max %.2f%% of start", min_percent, max_percent)
}

// ------------------------------------------------------------------------------------------------
// Two Box Restitution: based on https://github.com/erincatto/box2d/discussions/957
// ------------------------------------------------------------------------------------------------

@(private="file") two_box_body_ids: [2]b3.BodyId
@(private="file") two_box_start_energy: f32
@(private="file") two_box_peak_energy: f32

two_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 14, {0, 3, 0})
    }
    b3o.AddGroundBox(ctx, 10)

    box: b3.BoxHull = b3.MakeCubeHull(0.5)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.restitution = 0.9

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    body_def.position.y = 0.5
    two_box_body_ids[0] = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(two_box_body_ids[0], shape_def, &box.base)

    body_def.position.x += 0.1
    body_def.position.y = 6
    two_box_body_ids[1] = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(two_box_body_ids[1], shape_def, &box.base)

    two_box_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, two_box_body_ids[:]))
    two_box_peak_energy = two_box_start_energy
}

two_box_render :: proc(ctx: ^b3o.SampleContext) {
    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, two_box_body_ids[:])
    two_box_peak_energy = max(two_box_peak_energy, b3o.MechanicalEnergyTotal(energy))
    draw_energy(ctx, energy, two_box_start_energy, two_box_peak_energy)
}

// ------------------------------------------------------------------------------------------------
// Sphere Restitution
// ------------------------------------------------------------------------------------------------

@(private="file") SPHERE_RESTITUTION_COUNT :: 10

sphere_restitution_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 30, {0, 3, 0})
    }
    b3o.AddGroundBox(ctx, 2.0 * SPHERE_RESTITUTION_COUNT)

    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1
    shape_def.baseMaterial.restitution = 0

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    dr: f32 = 1.0 / f32(SPHERE_RESTITUTION_COUNT - 1 if SPHERE_RESTITUTION_COUNT > 1 else 1)
    x: f32 = -1.0 * f32(SPHERE_RESTITUTION_COUNT - 1)
    dx: f32 = 2

    name_buffer: [32]byte
    for _ in 0 ..< SPHERE_RESTITUTION_COUNT {
        body_def.name = name_restitution(&name_buffer, shape_def.baseMaterial.restitution)

        body_def.position = {x, 1, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

        body_def.position = {x, 4, 0}
        body_id = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

        shape_def.baseMaterial.restitution += dr
        x += dx
    }
}

// ------------------------------------------------------------------------------------------------
// Bounce Impulse: similar to the ImpulseTest unit test. The hit event marks the bounce and carries the approach speed, so the impulse
// the contact reports can be checked against reversing that speed at the coefficient.
// ------------------------------------------------------------------------------------------------

@(private="file") bounce_ball_id: b3.BodyId
@(private="file") bounce_restitution: f32
@(private="file") bounce_drop_height: f32
@(private="file") bounce_mass: f32
@(private="file") bounce_approach_speed: f32
@(private="file") bounce_total_impulse: f32
@(private="file") bounce_expected_impulse: f32
@(private="file") bounce_contact_steps: i32
@(private="file") bounce_hit: bool
@(private="file") bounce_bouncing: bool

@(private="file")
bounce_create_scene :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(bounce_ball_id) {
        b3.DestroyBody(bounce_ball_id)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 0.5 + bounce_drop_height, 0}
    body_def.enableSleep = false
    bounce_ball_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = bounce_restitution
    shape_def.enableHitEvents = true
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    _ = b3.CreateSphereShape(bounce_ball_id, shape_def, &sphere)

    bounce_mass = b3.Body_GetMass(bounce_ball_id)

    bounce_approach_speed = 0
    bounce_total_impulse = 0
    bounce_expected_impulse = 0
    bounce_contact_steps = 0
    bounce_hit = false
    bounce_bouncing = false
}

bounce_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 36, {0, 8, 0})
    }
    bounce_ball_id = b3.nullBodyId
    bounce_restitution = 0.5
    bounce_drop_height = 20
    bounce_mass = 0

    b3.World_SetGravity(ctx.world, {0, -10, 0})
    make_flat_ground(ctx)
    bounce_create_scene(ctx)
}

bounce_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = false
    if b3o.UiSlider(ctx.ui, "Restitution", &bounce_restitution, 0, 1) { rebuild = true }
    if b3o.UiSlider(ctx.ui, "Height", &bounce_drop_height, 0.5, 50) { rebuild = true }
    if b3o.UiButton(ctx.ui, "Reset") { rebuild = true }
    if rebuild {
        bounce_create_scene(ctx)
    }
}

bounce_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
        if !bounce_hit && events.hitCount > 0 {
            bounce_hit = true
            bounce_bouncing = true
            bounce_approach_speed = events.hitEvents[0].approachSpeed
            bounce_expected_impulse = (1.0 + bounce_restitution) * bounce_mass * bounce_approach_speed
        }

        // Keep summing until the contact lets go, a slow bounce can take a few steps to leave
        if bounce_bouncing {
            contact_data: [4]b3.ContactData
            contact_count: i32 = b3.Body_GetContactData(bounce_ball_id, raw_data(contact_data[:]), 4)
            for c in 0 ..< int(contact_count) {
                for m in 0 ..< int(contact_data[c].manifoldCount) {
                    manifold: ^b3.Manifold = &contact_data[c].manifolds[m]
                    for p in 0 ..< int(manifold.pointCount) {
                        bounce_total_impulse += manifold.points[p].totalNormalImpulse
                    }
                }
            }

            if contact_count > 0 {
                bounce_contact_steps += 1
            } else {
                bounce_bouncing = false
            }
        }
    }

    start_height: f32 = 0.5 + bounce_drop_height
    b3o.DrawLine({-2, start_height, 0}, {2, start_height, 0}, b3o.MakeColor(.Red))

    b3o.DrawTextLine(ctx, "vy = %.3f m/s", b3.Body_GetLinearVelocity(bounce_ball_id).y)

    if bounce_hit {
        b3o.DrawTextLine(ctx, "approach speed = %.3f m/s", bounce_approach_speed)
        b3o.DrawTextLine(ctx, "total impulse = %.2f N s over %d steps", bounce_total_impulse, bounce_contact_steps)
        b3o.DrawTextLine(ctx, "expected impulse = %.2f N s", bounce_expected_impulse)
    } else {
        b3o.DrawTextLine(ctx, "waiting for the hit")
    }
}
