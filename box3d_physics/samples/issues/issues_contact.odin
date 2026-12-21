// Port of the RestitutionOvershoot, RollingDeck and TurningPlatform samples of box3d/samples/sample_issues.cpp
package box3d_sample_issues

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// A slider of the C++ file that restarts the scene on release (IsItemDeactivatedAfterEdit) restarts it on every change here: the UI has
// no release event, so dragging such a slider builds the scene again every frame.

// ------------------------------------------------------------------------------------------------
// Restitution Overshoot
// ------------------------------------------------------------------------------------------------
// There was a problem where this bouncing box could gain energy. This has been fixed by the deferred restitution update.

OVERSHOOT_BOX_HALF :: 0.5
OVERSHOOT_FLOOR_HALF_XZ :: 0.375
OVERSHOOT_FLOOR_HALF_Y :: 0.25
OVERSHOOT_DROP_HEIGHT :: 10.0
OVERSHOOT_TOLERANCE :: 0.05
OVERSHOOT_ENERGY_TOLERANCE :: 0.001

@(private = "file") overshoot_box: [1]b3.BodyId
@(private = "file") overshoot_current_y: f32
@(private = "file") overshoot_max_bounce_y: f32
@(private = "file") overshoot_start_energy: f32
@(private = "file") overshoot_max_energy: f32
@(private = "file") overshoot_bounced: bool
@(private = "file") overshoot_failed: bool
@(private = "file") overshoot_energy_failed: bool

overshoot_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 0, 28, {0, OVERSHOOT_DROP_HEIGHT + OVERSHOOT_BOX_HALF, 0})
    }

    floor: b3.BoxHull = b3.MakeBoxHull(OVERSHOOT_FLOOR_HALF_XZ, OVERSHOOT_FLOOR_HALF_Y, OVERSHOOT_FLOOR_HALF_XZ)
    floor_def: b3.BodyDef = b3.DefaultBodyDef()
    floor_def.type = .staticBody
    floor_def.position = {0, -OVERSHOOT_FLOOR_HALF_Y, 0}
    floor_body: b3.BodyId = b3.CreateBody(ctx.world, floor_def)

    floor_shape: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(floor_body, floor_shape, &floor.base)

    box: b3.BoxHull = b3.MakeBoxHull(OVERSHOOT_BOX_HALF, OVERSHOOT_BOX_HALF, OVERSHOOT_BOX_HALF)
    box_def: b3.BodyDef = b3.DefaultBodyDef()
    box_def.type = .dynamicBody
    box_def.position = {0, OVERSHOOT_DROP_HEIGHT, 0}
    // not ported: BodyDef.safetyFactor is not in this Box3D version
    overshoot_box[0] = b3.CreateBody(ctx.world, box_def)

    box_shape: b3.ShapeDef = b3.DefaultShapeDef()
    box_shape.baseMaterial.restitution = 1
    _ = b3.CreateHullShape(overshoot_box[0], box_shape, &box.base)

    overshoot_current_y = OVERSHOOT_DROP_HEIGHT
    overshoot_max_bounce_y = 0
    overshoot_bounced = false
    overshoot_failed = false
    overshoot_start_energy = b3o.MechanicalEnergyTotal(b3o.MeasureEnergy(ctx.world, overshoot_box[:]))
    overshoot_max_energy = overshoot_start_energy
    overshoot_energy_failed = false
}

overshoot_render :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(overshoot_box[0]) == false {
        return
    }

    position: b3.Pos = b3.Body_GetPosition(overshoot_box[0])
    overshoot_current_y = position.y

    velocity: b3.Vec3 = b3.Body_GetLinearVelocity(overshoot_box[0])
    if !overshoot_bounced && velocity.y > 0 {
        overshoot_bounced = true
    }

    if overshoot_bounced {
        if position.y > overshoot_max_bounce_y {
            overshoot_max_bounce_y = position.y
        }
        if position.y > OVERSHOOT_DROP_HEIGHT + OVERSHOOT_TOLERANCE {
            overshoot_failed = true
        }
    }

    marker_point: b3.Pos = {0, OVERSHOOT_DROP_HEIGHT + OVERSHOOT_BOX_HALF, 0}
    b3o.DrawPlane(b3.Vec3_axisY, marker_point, b3o.MakeColor(.Yellow))

    // Perfect restitution and no friction, so the total energy may only decrease. It is the honest invariant here: the height check
    // cannot tell a bounce that gained potential energy from one that converted it into spin, and this drop does both.
    energy: b3o.MechanicalEnergy = b3o.MeasureEnergy(ctx.world, overshoot_box[:])
    total: f32 = b3o.MechanicalEnergyTotal(energy)

    if total > overshoot_max_energy {
        overshoot_max_energy = total
    }

    if overshoot_bounced && total > overshoot_start_energy * (1 + OVERSHOOT_ENERGY_TOLERANCE) {
        overshoot_energy_failed = true
    }

    b3o.DrawTextLine(ctx, "drop height = %.2f m", f32(OVERSHOOT_DROP_HEIGHT))
    b3o.DrawTextLine(ctx, "current y   = %.2f m", overshoot_current_y)
    b3o.DrawTextLine(ctx, "max bounce  = %.2f m", overshoot_max_bounce_y)
    b3o.DrawTextLine(ctx, "kinetic     = %.0f J linear + %.0f J angular", energy.linear, energy.angular)
    b3o.DrawTextLine(ctx, "potential   = %.0f J", energy.potential)
    b3o.DrawTextLine(ctx, "total       = %.0f J (%.2f%% of start, peak %.2f%%)", total, 100 * total / overshoot_start_energy, 100 * overshoot_max_energy / overshoot_start_energy)

    if !overshoot_bounced {
        b3o.DrawTextLine(ctx, "waiting for first bounce...")
    } else if overshoot_failed {
        b3o.DrawTextLine(ctx, "FAIL: box exceeded drop height")
    } else {
        b3o.DrawTextLine(ctx, "PASS: bounce stays at or below drop height")
    }

    if overshoot_energy_failed {
        b3o.DrawTextLine(ctx, "FAIL: total energy increased")
    } else if overshoot_bounced {
        b3o.DrawTextLine(ctx, "PASS: total energy did not increase")
    }
}

// ------------------------------------------------------------------------------------------------
// Rolling Deck
// ------------------------------------------------------------------------------------------------
// Two crates resting on a rolling deck, one each side of the roll axis: the orange crate with contact recycling (the default), the blue
// crate with it off for its body. A recycled contact keeps the normal and anchors it was made with while each body turns less than 10
// degrees from where the contact was made, so the orange crate moves as the deck moves at that fixed spot in space and walks off across
// the deck roll by roll. The fix is to disable recycling on the deck, which stops both crates from recycling. The Deck Recycling checkbox
// turns it back on to show the walk.

DECK_HALF_LENGTH :: 2.0
DECK_HALF_WIDTH :: 10.0
DECK_HALF_THICKNESS :: 0.25
DECK_CRATE_HALF :: 0.5
DECK_CRATE_OFFSET :: 8.0
DECK_FRICTION :: 1.0
DECK_SETTLE_TIME :: 1.0
DECK_SLIDE_SCALE :: 10.0

@(private = "file") deck_id: b3.BodyId
@(private = "file") deck_crates: [2]b3.BodyId
@(private = "file") deck_start: [2]b3.Vec3
@(private = "file") deck_max_slide: [2]f32
@(private = "file") deck_max_normal_error: [2]f32
@(private = "file") deck_roll_degrees: f32
@(private = "file") deck_period: f32
@(private = "file") deck_time: f32
@(private = "file") deck_started: bool
@(private = "file") deck_recycling: bool

rolling_deck_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 75, 15, 32, {0, 0.5, 0})
    }

    deck_roll_degrees = 8
    deck_period = 6
    deck_recycling = false
    deck_id = {}
    deck_crates = {}

    rolling_deck_create_scene(ctx)
}

@(private = "file")
rolling_deck_create_scene :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(deck_id) {
        b3.DestroyBody(deck_id)
        b3.DestroyBody(deck_crates[0])
        b3.DestroyBody(deck_crates[1])
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = DECK_FRICTION

    // The deck rolls about the world x axis through its center
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.enableContactRecycling = deck_recycling
        deck_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(DECK_HALF_LENGTH, DECK_HALF_THICKNESS, DECK_HALF_WIDTH)
        shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
        _ = b3.CreateHullShape(deck_id, shape_def, &box.base)
    }

    // The crates rest on the level deck, DECK_CRATE_OFFSET either side of the roll axis
    box: b3.BoxHull = b3.MakeBoxHull(DECK_CRATE_HALF, DECK_CRATE_HALF, DECK_CRATE_HALF)
    for i in 0 ..< 2 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, DECK_HALF_THICKNESS + DECK_CRATE_HALF, DECK_CRATE_OFFSET if i == 0 else -DECK_CRATE_OFFSET}

        // The orange crate recycles its contact with the deck, the blue crate doesn't. Both stay awake, so a small roll can't put them to sleep.
        body_def.enableContactRecycling = i == 0
        body_def.enableSleep = false
        deck_crates[i] = b3.CreateBody(ctx.world, body_def)

        shape_def.baseMaterial.customColor = u32(b3.HexColor.Orange if i == 0 else b3.HexColor.DodgerBlue)
        _ = b3.CreateHullShape(deck_crates[i], shape_def, &box.base)

        deck_start[i] = b3.Vec3_zero
        deck_max_slide[i] = 0
        deck_max_normal_error[i] = 0
    }

    deck_time = 0
    deck_started = false
}

// The roll angle in radians at a time since the start: still while the crates settle, then rolling, eased in over the first quarter roll
// so the crates aren't jolted by a deck starting at full speed.
@(private = "file")
rolling_deck_roll_angle :: proc(time: f32) -> f32 {
    t: f32 = time - DECK_SETTLE_TIME
    if t <= 0 {
        return 0
    }

    ease: f32 = 1
    if t < 0.25 * deck_period {
        u: f32 = t / (0.25 * deck_period)
        ease = u * u * (3 - 2 * u)
    }

    return ease * deck_roll_degrees * b3.PI / 180 * math.sin(2 * b3.PI * t / deck_period)
}

rolling_deck_controls :: proc(ctx: ^b3o.SampleContext) {
    // Changing the roll starts the scene again, so the contacts are made with the deck level.
    if b3o.UiSlider(ctx.ui, "Roll (deg)", &deck_roll_degrees, 0, 15) {
        rolling_deck_create_scene(ctx)
    }

    if b3o.UiSlider(ctx.ui, "Period (s)", &deck_period, 2, 12) {
        rolling_deck_create_scene(ctx)
    }

    if b3o.UiCheckbox(ctx.ui, "Deck Recycling", &deck_recycling) {
        rolling_deck_create_scene(ctx)
    }

    if b3o.UiButton(ctx.ui, "Reset") {
        rolling_deck_create_scene(ctx)
    }
}

@(private = "file") deck_time_step: f32

rolling_deck_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    deck_time_step = dt
    if dt > 0 {
        rotation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, rolling_deck_roll_angle(deck_time + dt))
        b3.Body_SetTargetTransform(deck_id, {{0, 0, 0}, rotation}, dt, true)
    }
}

rolling_deck_render :: proc(ctx: ^b3o.SampleContext) {
    deck_time += deck_time_step

    // Where the crates settled, in the deck's frame, measured from as the deck starts to roll
    if !deck_started && deck_time >= DECK_SETTLE_TIME {
        for i in 0 ..< 2 {
            deck_start[i] = b3.Body_GetLocalPoint(deck_id, b3.Body_GetPosition(deck_crates[i]))
        }
        deck_started = true
    }

    deck_up: b3.Vec3 = b3.Body_GetWorldVector(deck_id, b3.Vec3_axisY)
    slide: [2]f32
    normal_error: [2]f32

    for i in 0 ..< 2 {
        color: b3o.Vec4 = b3o.MakeColor(.Orange) if i == 0 else b3o.MakeColor(.DodgerBlue)
        center: b3.Pos = b3.Body_GetPosition(deck_crates[i])

        // The deck's up (white) and the crate's contact normal (in the crate's color), from the crate's center
        b3o.DrawArrow(center, b3.OffsetPos(center, 2.5 * deck_up), b3o.MakeColor(.White))

        contact_data: [1]b3.ContactData
        if b3.Body_GetContactData(deck_crates[i], raw_data(contact_data[:]), 1) == 1 && contact_data[0].manifoldCount > 0 {
            normal: b3.Vec3 = contact_data[0].manifolds[0].normal
            if b3.Dot(normal, deck_up) < 0 {
                normal = -normal
            }

            b3o.DrawArrow(center, b3.OffsetPos(center, 2.5 * normal), color)
            normal_error[i] = math.acos(min(b3.Dot(normal, deck_up), 1)) * 180 / b3.PI
        }

        b3o.DrawString3D(b3.OffsetPos(center, 3 * deck_up), color, "%s", "recycling on" if i == 0 else "recycling off")

        if !deck_started {
            continue
        }

        // Where the crate settled, outlined on the deck's top, and how far it has slid from there across the deck, drawn
        // DECK_SLIDE_SCALE times longer
        local: b3.Vec3 = b3.Body_GetLocalPoint(deck_id, center)
        offset: b3.Vec3 = local - deck_start[i]
        offset.y = 0
        slide[i] = b3.Length(offset)

        top: f32 = DECK_HALF_THICKNESS + 0.01
        mark: b3.Vec3 = {deck_start[i].x, top, deck_start[i].z}
        corners: [4]b3.Vec3 = {
            {mark.x - DECK_CRATE_HALF, top, mark.z - DECK_CRATE_HALF},
            {mark.x + DECK_CRATE_HALF, top, mark.z - DECK_CRATE_HALF},
            {mark.x + DECK_CRATE_HALF, top, mark.z + DECK_CRATE_HALF},
            {mark.x - DECK_CRATE_HALF, top, mark.z + DECK_CRATE_HALF},
        }
        for j in 0 ..< 4 {
            b3o.DrawLine(b3.Body_GetWorldPoint(deck_id, corners[j]), b3.Body_GetWorldPoint(deck_id, corners[(j + 1) % 4]), color)
        }

        tip: b3.Vec3 = mark + DECK_SLIDE_SCALE * offset
        b3o.DrawArrow(b3.Body_GetWorldPoint(deck_id, mark), b3.Body_GetWorldPoint(deck_id, tip), color)

        deck_max_slide[i] = max(deck_max_slide[i], slide[i])
        deck_max_normal_error[i] = max(deck_max_normal_error[i], normal_error[i])
    }

    roll: f32 = rolling_deck_roll_angle(deck_time) * 180 / b3.PI
    expected: f32 = DECK_CRATE_OFFSET * (1 - math.cos(deck_roll_degrees * b3.PI / 180))

    b3o.DrawTextLine(ctx, "deck rolls %.1f deg each way every %.1f s (now %+.1f deg), crates %.0f m from the roll axis, friction %.0f",
                     deck_roll_degrees, deck_period, roll, f32(DECK_CRATE_OFFSET), f32(DECK_FRICTION))
    b3o.DrawTextLine(ctx, "a contact is recycled while each body turns < 10 deg from where it was made (CONTACT_RECYCLE_ANGULAR_DISTANCE)")
    b3o.DrawTextLine(ctx, "deck recycling %s, contacts recycled this step: %d", "on" if deck_recycling else "off", b3.World_GetCounters(ctx.world).recycledContactCount)
    b3o.DrawTextLine(ctx, "orange, recycling on : normal %4.1f deg off the deck's up (most %4.1f), slid %5.1f mm (most %5.1f)",
                     normal_error[0], deck_max_normal_error[0], 1000 * slide[0], 1000 * deck_max_slide[0])
    b3o.DrawTextLine(ctx, "blue,   recycling off: normal %4.1f deg off the deck's up (most %4.1f), slid %5.1f mm (most %5.1f)",
                     normal_error[1], deck_max_normal_error[1], 1000 * slide[1], 1000 * deck_max_slide[1])
    b3o.DrawTextLine(ctx, "recycled, the crate moves straight up and down: offset * (1 - cos(roll)) = %.1f mm at each end; past the %.0f cm recycle distance the contact is made again tilted and the crate walks off",
                     1000 * expected, 100 * b3.World_GetContactRecycleDistance(ctx.world))
    b3o.DrawTextLine(ctx, "arrows: white is the deck's up, colored is the contact normal; slide arrows on the deck are drawn %.0fx", f32(DECK_SLIDE_SCALE))
}

// ------------------------------------------------------------------------------------------------
// Turning Platform
// ------------------------------------------------------------------------------------------------
// Issue #215: two 25 kg boxes resting on a kinematic platform spinning about the vertical axis at a constant rate, one each side of the
// axis. The orange box recycles its contact with the platform (the default), the blue box has recycling off for its body. The recycled
// anchors keep the world orientation they were made with, so the orange box spirals outward. Same mechanism as the Rolling Deck sample,
// about a vertical axis. The Platform Recycling checkbox turns recycling on the platform back on to show the drift.

PLATFORM_HALF_LENGTH :: 4.0
PLATFORM_HALF_THICKNESS :: 0.25
PLATFORM_HALF_WIDTH :: 1.5
PLATFORM_BOX_HALF :: 0.25
PLATFORM_BOX_MASS :: 25.0
PLATFORM_SETTLE_TIME :: 1.0

@(private = "file") platform_id: b3.BodyId
@(private = "file") platform_boxes: [2]b3.BodyId
@(private = "file") platform_start: [2]b3.Vec3
@(private = "file") platform_slide: [2]f32
@(private = "file") platform_spin_rate: f32
@(private = "file") platform_radius: f32
@(private = "file") platform_time: f32
@(private = "file") platform_started: bool
@(private = "file") platform_recycling: bool
@(private = "file") platform_time_step: f32

turning_platform_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 40, 14, {0, 0, 0})
    }

    platform_spin_rate = 0.12
    platform_radius = 1.75
    platform_recycling = false
    platform_id = {}
    platform_boxes = {}

    turning_platform_create_scene(ctx)
}

@(private = "file")
turning_platform_create_scene :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(platform_id) {
        b3.DestroyBody(platform_id)
        b3.DestroyBody(platform_boxes[0])
        b3.DestroyBody(platform_boxes[1])
    }

    omega: b3.Vec3 = {0, platform_spin_rate, 0}

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.angularVelocity = omega
        body_def.enableContactRecycling = platform_recycling
        platform_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(PLATFORM_HALF_LENGTH, PLATFORM_HALF_THICKNESS, PLATFORM_HALF_WIDTH)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
        _ = b3.CreateHullShape(platform_id, shape_def, &box.base)
    }

    box: b3.BoxHull = b3.MakeBoxHull(PLATFORM_BOX_HALF, PLATFORM_BOX_HALF, PLATFORM_BOX_HALF)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = PLATFORM_BOX_MASS / (8 * PLATFORM_BOX_HALF * PLATFORM_BOX_HALF * PLATFORM_BOX_HALF)

    for i in 0 ..< 2 {
        // Start with the platform's surface velocity so there is no initial slip
        start: b3.Vec3 = {-platform_radius if i == 0 else platform_radius, PLATFORM_HALF_THICKNESS + PLATFORM_BOX_HALF, 0}

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = start
        body_def.linearVelocity = b3.Cross(omega, start)
        body_def.angularVelocity = omega
        body_def.enableContactRecycling = i == 0
        body_def.enableSleep = false
        platform_boxes[i] = b3.CreateBody(ctx.world, body_def)

        shape_def.baseMaterial.customColor = u32(b3.HexColor.Orange if i == 0 else b3.HexColor.DodgerBlue)
        _ = b3.CreateHullShape(platform_boxes[i], shape_def, &box.base)

        platform_start[i] = b3.Vec3_zero
        platform_slide[i] = 0
    }

    platform_time = 0
    platform_started = false
}

turning_platform_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSlider(ctx.ui, "Spin (rad/s)", &platform_spin_rate, 0, 0.5) {
        turning_platform_create_scene(ctx)
    }

    if b3o.UiSlider(ctx.ui, "Radius (m)", &platform_radius, 0, 3.5) {
        turning_platform_create_scene(ctx)
    }

    if b3o.UiCheckbox(ctx.ui, "Platform Recycling", &platform_recycling) {
        turning_platform_create_scene(ctx)
    }

    if b3o.UiButton(ctx.ui, "Reset") {
        turning_platform_create_scene(ctx)
    }
}

turning_platform_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    platform_time_step = dt
}

turning_platform_render :: proc(ctx: ^b3o.SampleContext) {
    platform_time += platform_time_step

    if !platform_started && platform_time >= PLATFORM_SETTLE_TIME {
        for i in 0 ..< 2 {
            platform_start[i] = b3.Body_GetLocalPoint(platform_id, b3.Body_GetPosition(platform_boxes[i]))
        }
        platform_started = true
    }

    radius: [2]f32
    for i in 0 ..< 2 {
        color: b3o.Vec4 = b3o.MakeColor(.Orange) if i == 0 else b3o.MakeColor(.DodgerBlue)
        center: b3.Pos = b3.Body_GetPosition(platform_boxes[i])
        local: b3.Vec3 = b3.Body_GetLocalPoint(platform_id, center)
        radius[i] = math.sqrt(local.x * local.x + local.z * local.z)

        b3o.DrawString3D(b3.OffsetPos(center, {0, 0.75, 0}), color, "%s", "recycling on" if i == 0 else "recycling off")

        if !platform_started {
            continue
        }

        offset: b3.Vec3 = local - platform_start[i]
        offset.y = 0
        platform_slide[i] = b3.Length(offset)

        // Where the box settled, outlined on the platform's top, and the path back to it
        top: f32 = PLATFORM_HALF_THICKNESS + 0.01
        mark: b3.Vec3 = {platform_start[i].x, top, platform_start[i].z}
        corners: [4]b3.Vec3 = {
            {mark.x - PLATFORM_BOX_HALF, top, mark.z - PLATFORM_BOX_HALF},
            {mark.x + PLATFORM_BOX_HALF, top, mark.z - PLATFORM_BOX_HALF},
            {mark.x + PLATFORM_BOX_HALF, top, mark.z + PLATFORM_BOX_HALF},
            {mark.x - PLATFORM_BOX_HALF, top, mark.z + PLATFORM_BOX_HALF},
        }
        for j in 0 ..< 4 {
            b3o.DrawLine(b3.Body_GetWorldPoint(platform_id, corners[j]), b3.Body_GetWorldPoint(platform_id, corners[(j + 1) % 4]), color)
        }

        tip: b3.Vec3 = {local.x, top, local.z}
        b3o.DrawArrow(b3.Body_GetWorldPoint(platform_id, mark), b3.Body_GetWorldPoint(platform_id, tip), color)
    }

    elapsed: f32 = max(platform_time - PLATFORM_SETTLE_TIME, 0)
    expected: f32 = platform_spin_rate * platform_radius * math.sin(f32(5 * b3.PI / 180))

    b3o.DrawTextLine(ctx, "platform spins %.2f rad/s, boxes %.2f m from the axis, %.0f s since settling", platform_spin_rate, platform_radius, elapsed)
    b3o.DrawTextLine(ctx, "platform recycling %s, contacts recycled this step: %d", "on" if platform_recycling else "off", b3.World_GetCounters(ctx.world).recycledContactCount)
    b3o.DrawTextLine(ctx, "orange, recycling on : radius %.3f m, slid %6.1f cm", radius[0], 100 * platform_slide[0])
    b3o.DrawTextLine(ctx, "blue,   recycling off: radius %.3f m, slid %6.1f cm", radius[1], 100 * platform_slide[1])
    b3o.DrawTextLine(ctx, "predicted outward slip from a 5 deg mean anchor lag: omega * r * sin(5 deg) = %.1f mm/s", 1000 * expected)
}
