package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// A single fan whose spokes alternate between ridges and gullies. Each gully is a concave edge, so the mesh flags the hub concave, yet every spoke
// runs downhill and the hub is the closest point for a body dropped on it. Every fan triangle has a gully edge, so the edge tests of whichever
// triangle reports the vertex reject a near vertical normal. The contact survives only because the normal is also tested against the whole fan.
// Gullies steeper than the slope lift the ridges above the hub and make a true saddle with no normal cone.

@(private = "file")
FAN_RADIUS :: f32(1.5)
@(private = "file")
MAX_SPOKES :: 12
@(private = "file")
DIRECTION_COUNT :: 3000
@(private = "file")
HOLD_STEPS :: 240

// The neighbor tolerance of the mesh collider, about 1 degree
@(private = "file")
EDGE_TOLERANCE :: f32(0.0175)

// Matches the speculative distance of the contact solver
@(private = "file")
REACH :: f32(0.02)

@(private = "file")
SpokeKind :: enum {
    Convex,
    Concave,
    Flat,
}

@(private = "file")
Outcome :: enum {
    Held,
    FellThrough,
    RolledOff,
}

@(private = "file")
RunStats :: struct {
    outcome: Outcome,
    reach_steps: int,
    unsupported_steps: int,
    deepest: f32,
    valid: bool,
}

@(private = "file")
SPOKE_NAMES := [?]string{"4", "6", "8", "12"}
@(private = "file")
SPOKE_COUNTS := [4]int{4, 6, 8, 12}

@(private = "file")
probe_id: b3.BodyId
@(private = "file")
spoke_index: i32
@(private = "file")
slope_degrees: f32
@(private = "file")
gully_degrees: f32
@(private = "file")
jitter: f32
@(private = "file")
probe: i32
@(private = "file")
upright: bool
@(private = "file")
drop_height: f32
@(private = "file")
offset: f32
@(private = "file")
yaw: f32
@(private = "file")
show_cone: bool

@(private = "file")
spoke_count: int
@(private = "file")
hub: b3.Vec3
@(private = "file")
ring: [MAX_SPOKES]b3.Vec3
@(private = "file")
spoke_kinds: [MAX_SPOKES]SpokeKind
@(private = "file")
convex_count: int
@(private = "file")
concave_count: int
@(private = "file")
flat_count: int
@(private = "file")
min_height: f32
@(private = "file")
cone_directions: [DIRECTION_COUNT]b3.Vec3
@(private = "file")
cone_count: int

@(private = "file")
run_steps: int
@(private = "file")
current: RunStats
@(private = "file")
last: RunStats
@(private = "file")
outcome_counts: [Outcome]int

saddle_vertex_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, {0, 0.6, 0})
    }

    ghost_base_init(nil)

    spoke_index = 1
    slope_degrees = 20
    gully_degrees = 12
    jitter = 0
    probe = i32(ProbeShape.Sphere)
    upright = false
    drop_height = 1
    offset = 0
    yaw = 0
    show_cone = true
    probe_id = b3.nullBodyId
    run_steps = 0
    cone_count = 0

    build_ground(ctx)
    reset_stats()
    launch(ctx)
}

@(private = "file")
reset_stats :: proc() {
    last = {}
    outcome_counts = {}
}

@(private = "file")
get_up_normal :: proc(a: b3.Vec3, b: b3.Vec3, c: b3.Vec3) -> b3.Vec3 {
    normal: b3.Vec3 = b3.Normalize(b3.Cross(b - a, c - a))
    return -normal if normal.y < 0 else normal
}

@(private = "file")
build_ground :: proc(ctx: ^b3o.SampleContext) {
    count: int = SPOKE_COUNTS[spoke_index]

    // Fixed seed so a spoke count always gets the same slivers
    state: u32 = 12345

    // Even spokes are ridges and odd spokes gullies. The lowest gully end sits at zero.
    hub_height: f32 = FAN_RADIUS * math.tan((slope_degrees + gully_degrees) * b3.DEG_TO_RAD)
    mb_reset()
    mb_vertices[0] = {0, hub_height, 0}
    mb_vertex_count = 1
    for i in 0 ..< count {
        u: f32 = next_unit(&state) - 0.5
        angle: f32 = 2 * b3.PI * (f32(i) + jitter * u) / f32(count)
        elevation: f32 = -(slope_degrees + gully_degrees) if (i & 1) != 0 else gully_degrees - slope_degrees
        height: f32 = hub_height + FAN_RADIUS * math.tan(elevation * b3.DEG_TO_RAD)
        mb_vertices[mb_vertex_count] = {FAN_RADIUS * math.cos(angle), height, FAN_RADIUS * math.sin(angle)}
        mb_vertex_count += 1
    }

    for i in 0 ..< count {
        add_up_triangle(0, i32(1 + i), i32(1 + (i + 1) % count))
    }

    create_ground(ctx)

    spoke_count = count
    hub = mb_vertices[0]
    for i in 0 ..< count {
        ring[i] = mb_vertices[1 + i]
    }

    min_height = max(f32)
    for i in 0 ..< mb_vertex_count {
        min_height = min(min_height, mb_vertices[i].y)
    }

    // A spoke is convex when the next fan triangle bends below the plane of the previous one. The mesh stores edge angles in steps of about 1.4
    // degrees, so a smaller fold counts as flat.
    convex_count = 0
    concave_count = 0
    flat_count = 0
    for i in 0 ..< count {
        previous: b3.Vec3 = ring[(i + count - 1) % count]
        next: b3.Vec3 = ring[(i + 1) % count]
        normal1: b3.Vec3 = get_up_normal(hub, previous, ring[i])
        normal2: b3.Vec3 = get_up_normal(hub, ring[i], next)
        dihedral: f32 = math.acos(clamp(b3.Dot(normal1, normal2), -1, 1)) / b3.DEG_TO_RAD
        lift: f32 = b3.Dot(normal1, next - hub)

        if dihedral < 0.7 {
            spoke_kinds[i] = .Flat
            flat_count += 1
        } else if lift < 0 {
            spoke_kinds[i] = .Convex
            convex_count += 1
        } else {
            spoke_kinds[i] = .Concave
            concave_count += 1
        }
    }

    // Spread directions over the sphere and keep the ones the whole fan admits
    cone_count = 0
    golden: f32 = b3.PI * (3 - math.sqrt(f32(5)))
    for i in 0 ..< DIRECTION_COUNT {
        y: f32 = 1 - 2 * (f32(i) + 0.5) / DIRECTION_COUNT
        r: f32 = math.sqrt(max(0, 1 - y * y))
        phi: f32 = golden * f32(i)
        direction: b3.Vec3 = {r * math.cos(phi), y, r * math.sin(phi)}
        if fan_admits(direction) {
            cone_directions[cone_count] = direction
            cone_count += 1
        }
    }
}

// The hub is the closest point for a normal that no spoke leans along
@(private = "file")
fan_admits :: proc(normal: b3.Vec3) -> bool {
    for i in 0 ..< spoke_count {
        if b3.Dot(normal, b3.Normalize(ring[i] - hub)) > EDGE_TOLERANCE {
            return false
        }
    }

    return true
}

// The two edge tests the collider applies first, against the neighbors across the fan triangle's spokes. A normal that leans over either neighbor
// fails.
@(private = "file")
edges_admit :: proc(normal: b3.Vec3, triangle: int) -> bool {
    n: int = spoke_count
    spokes: [2]int = {triangle, (triangle + 1) % n}
    opposites: [2]int = {(triangle + n - 1) % n, (triangle + 2) % n}
    for j in 0 ..< 2 {
        axis: b3.Vec3 = b3.Normalize(ring[spokes[j]] - hub)
        inward: b3.Vec3 = getInwardDirection(hub, axis, ring[opposites[j]])
        if b3.Dot(normal, inward) > EDGE_TOLERANCE {
            return false
        }
    }

    return true
}

// The core radius that the closest point query leaves out
@(private = "file")
get_core_radius :: proc() -> f32 {
    return get_probe_radius(probe) if is_roller(probe) else 0
}

@(private = "file")
has_ground_support :: proc() -> bool {
    contacts: [64]b3.ContactData
    capacity: int = min(len(contacts), max(1, int(b3.Body_GetContactCapacity(probe_id))))
    contact_count: int = int(b3.Body_GetContactData(probe_id, &contacts[0], i32(capacity)))
    for i in 0 ..< contact_count {
        contact: ^b3.ContactData = &contacts[i]
        for j in 0 ..< int(contact.manifoldCount) {
            for k in 0 ..< int(contact.manifolds[j].pointCount) {
                if contact.manifolds[j].points[k].totalNormalImpulse > 0 {
                    return true
                }
            }
        }
    }

    return false
}

@(private = "file")
launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(probe_id) {
        b3.DestroyBody(probe_id)
    }

    start: b3.Vec3 = hub + b3.Vec3{offset, 0.5 + drop_height, 0}
    probe_id = create_probe(ctx, probe, start, b3.Vec3_axisX, yaw, 0)

    // Stands a capsule on its end and a box or cylinder on its side
    if upright {
        tilt: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)
        b3.Body_SetTransform(probe_id, start, b3.MulQuat(tilt, b3.Body_GetRotation(probe_id)))
    }

    run_steps = 0
    current = {}
}

saddle_vertex_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        position: b3.Vec3 = b3.Body_GetWorldCenter(probe_id)

        closest: b3.Vec3
        distance: f32 = b3.Body_GetClosestPoint(probe_id, &closest, hub)
        gap: f32 = distance - get_core_radius()
        if gap <= REACH {
            current.reach_steps += 1
            if !has_ground_support() {
                current.unsupported_steps += 1
            }

            // Inside a hull the query reports zero and the depth is unknown
            if distance > 0 {
                current.deepest = max(current.deepest, -gap)
            }
        }

        run_steps += 1
        radius: f32 = math.sqrt(position.x * position.x + position.z * position.z)
        done: bool = true
        if radius < 0.4 * FAN_RADIUS && position.y < hub.y - 0.5 {
            current.outcome = .FellThrough
        } else if radius > FAN_RADIUS + 0.3 || position.y < min_height - 1 {
            current.outcome = .RolledOff
        } else if run_steps >= HOLD_STEPS {
            current.outcome = .Held
        } else {
            done = false
        }

        if done {
            current.valid = true
            last = current
            outcome_counts[current.outcome] += 1
            launch(ctx)
        }
    }

    // Direction from the hub to the nearest point of the probe core, straight up once the hub is inside
    closest: b3.Vec3
    distance: f32 = b3.Body_GetClosestPoint(probe_id, &closest, hub)
    direction: b3.Vec3 = b3.Normalize(closest - hub) if distance > 0 else b3.Vec3_axisY
    admits: bool = fan_admits(direction)
    edge_admit_count: int = 0
    for k in 0 ..< spoke_count {
        edge_admit_count += 1 if edges_admit(direction, k) else 0
    }

    if show_cone {
        for i in 0 ..< cone_count {
            b3o.DrawPoint(hub + 0.75 * cone_directions[i], 4, b3o.MakeColor(.LimeGreen))
        }

        lift: b3.Vec3 = {0, 0.01, 0}
        for i in 0 ..< spoke_count {
            color: b3.HexColor = .Red if spoke_kinds[i] == .Convex else (.DodgerBlue if spoke_kinds[i] == .Concave else .Gray)
            b3o.DrawLine(hub + lift, ring[i] + lift, b3o.MakeColor(color))
        }

        for k in 0 ..< spoke_count {
            centroid: b3.Vec3 = (1.0 / 3.0) * (hub + ring[k] + ring[(k + 1) % spoke_count]) + 2 * lift
            color: b3.HexColor = .LimeGreen if edges_admit(direction, k) else .Red
            b3o.DrawPoint(centroid, 10, b3o.MakeColor(color))
        }

        b3o.DrawArrow(hub, hub + 0.75 * direction, b3o.MakeColor(.Yellow))
    }

    kind: string = "flat"
    if concave_count > 0 {
        kind = "concave"
    } else if convex_count > 0 {
        kind = "convex"
    }
    b3o.DrawTextLine(ctx, "hub: %d spokes, %d convex, %d concave, %d flat, the mesh flags it %s", spoke_count, convex_count, concave_count, flat_count, kind)
    b3o.DrawTextLine(ctx, "vertex normal cone: %.1f%% of directions, %s", 100 * f32(cone_count) / DIRECTION_COUNT, "contains up" if fan_admits(b3.Vec3_axisY) else "does not contain up")
    b3o.DrawTextLine(ctx, "probe direction from the hub: the fan %s it, the edge tests admit it on %d of %d fan triangles", "admits" if admits else "rejects", edge_admit_count, spoke_count)
    b3o.DrawTextLine(ctx, "green dots: the fan's normal cone, triangle dots: green when the triangle's edge tests admit the arrow")
    b3o.DrawTextLine(ctx, "spokes: red convex, blue concave, gray flat")
    b3o.DrawTextLine(ctx, "drops: held %d, fell through %d, rolled off %d", outcome_counts[.Held], outcome_counts[.FellThrough], outcome_counts[.RolledOff])

    if last.valid {
        outcome_names := [Outcome]string{.Held = "held", .FellThrough = "FELL THROUGH", .RolledOff = "rolled off"}
        b3o.DrawTextLine(ctx, "last drop: %s, hub in reach %d steps, %d with no ground contact, deepest %.3f m", outcome_names[last.outcome], last.reach_steps, last.unsupported_steps, last.deepest)
    } else {
        b3o.DrawTextLine(ctx, "last drop: pending")
    }
}

saddle_vertex_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false
    relaunch: bool = false

    rebuild |= b3o.UiCombo(ui, "Spokes", &spoke_index, SPOKE_NAMES[:])
    rebuild |= b3o.UiSlider(ui, "Slope (deg)", &slope_degrees, 5, 30)
    rebuild |= b3o.UiSlider(ui, "Gully (deg)", &gully_degrees, 0, 40)
    rebuild |= b3o.UiSlider(ui, "Jitter", &jitter, 0, 0.45)
    relaunch |= b3o.UiCombo(ui, "Probe", &probe, PROBE_SHAPE_NAMES[:])
    relaunch |= b3o.UiCheckbox(ui, "Upright", &upright)
    relaunch |= b3o.UiSlider(ui, "Drop Height (m)", &drop_height, 0, 2)
    relaunch |= b3o.UiSlider(ui, "Offset (m)", &offset, 0, 0.5)
    relaunch |= b3o.UiSlider(ui, "Yaw (deg)", &yaw, 0, 45)
    b3o.UiCheckbox(ui, "Show Cone", &show_cone)
    relaunch |= b3o.UiButton(ui, "Launch")

    if rebuild {
        build_ground(ctx)
    }

    if rebuild || relaunch {
        reset_stats()
        launch(ctx)
    }
}
