// Port of RigidbodyCharacter and RigidBodyCharacter of box3d/samples/sample_character.cpp
package box3d_sample_character

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

// s&box unit conversion: 1 unit = 1 inch = 0.0254m (40 units per meter)
SRC :: f32(0.0254)

// Tuning: s&box defaults (converted to meters)
RB_WALK_SPEED :: 230 * SRC
RB_RUN_SPEED :: 350 * SRC
RB_JUMP_SPEED :: 300 * SRC
RB_MAX_SLOPE_ANGLE :: f32(45)
RB_CHARACTER_GRAVITY :: f32(15)
RB_CHARACTER_MASS :: f32(500)
RB_JUMP_COOLDOWN_TIME :: f32(0.2)

// s&box PlayerController parameters
RB_STEP_UP_HEIGHT :: 18 * SRC
RB_STEP_DOWN_HEIGHT :: 18 * SRC
RB_SKIN :: 0.095 * SRC
RB_BRAKE_POWER :: f32(0.2)
RB_SURFACE_FRICTION :: f32(0.6)
RB_AIR_FRICTION :: f32(0.1)

// Character dimensions (radius=16, height=72 in s&box units)
RB_BODY_RADIUS :: 16 * SRC
RB_TOTAL_HEIGHT :: 72 * SRC
RB_FEET_HEIGHT :: RB_TOTAL_HEIGHT * 0.5

IGNORE_SHAPE_CAPACITY :: 16

ClosestShapeCastContext :: struct {
    ignore_shapes: [IGNORE_SHAPE_CAPACITY]b3.ShapeId,
    ignore_count: int,
    closest_fraction: f32,
    closest_normal: b3.Vec3,
    closest_point: b3.Pos,
    closest_shape: b3.ShapeId,
    hit: bool,
    started_solid: bool,
}

closest_shape_cast_callback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, user_material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    cast_context: ^ClosestShapeCastContext = cast(^ClosestShapeCastContext)user_context

    for i in 0 ..< cast_context.ignore_count {
        if b3.ID_EQUALS(shape_id, cast_context.ignore_shapes[i]) {
            return -1
        }
    }

    if fraction == 0 {
        cast_context.started_solid = true
        return -1
    }

    if fraction < cast_context.closest_fraction {
        cast_context.closest_fraction = fraction
        cast_context.closest_normal = normal
        cast_context.closest_point = point
        cast_context.closest_shape = shape_id
        cast_context.hit = true
    }

    return cast_context.closest_fraction
}

// Trace result matching s&box's SceneTraceResult
TraceResult :: struct {
    end_position: b3.Pos,
    normal: b3.Vec3,
    hit_point: b3.Pos,
    fraction: f32,
    hit: bool,
    started_solid: bool,
}

RigidbodyCharacter :: struct {
    // Physics handles
    body_id: b3.BodyId,
    body_capsule_id: b3.ShapeId,
    feet_box_id: b3.ShapeId,

    // All shapes on this body (for ignore list in traces)
    own_shapes: [4]b3.ShapeId,
    own_shape_count: int,

    // State
    ground_normal: b3.Vec3,
    ground_velocity: b3.Vec3,
    jump_cooldown: f32,
    on_ground: bool,
    sprint: bool,

    // Step-up state: position to restore after physics step
    did_step: bool,
    step_position: b3.Pos,

    // Debug readouts
    last_wish_velocity: b3.Vec3,
    mass_center_world: b3.Pos,

    world: b3.WorldId,
}

@(private = "file")
rb_character: RigidbodyCharacter
@(private = "file")
rb_level_mesh: ^b3.MeshData
@(private = "file")
rb_stairs: ^b3.MeshData
@(private = "file")
rb_building: ^b3.MeshData
@(private = "file")
rb_voxel01: ^b3.MeshData
@(private = "file")
rb_voxel02: ^b3.MeshData
@(private = "file")
rb_height_field: ^b3.HeightFieldData
@(private = "file")
rb_show_debug: bool

character_initialize :: proc(c: ^RigidbodyCharacter, world: b3.WorldId, position: b3.Pos) {
    c^ = {}
    c.world = world
    c.on_ground = false
    c.sprint = false
    c.jump_cooldown = 0
    c.ground_normal = b3.Vec3_axisY
    c.ground_velocity = b3.Vec3_zero
    c.last_wish_velocity = b3.Vec3_zero
    c.did_step = false
    c.step_position = b3.Pos_zero

    // Create dynamic body with all rotation locked
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = position
    c.mass_center_world = body_def.position
    body_def.motionLocks = {angularX = true, angularY = true, angularZ = true}
    body_def.enableSleep = false
    body_def.enableContactRecycling = false
    body_def.name = "character"

    body_def.gravityScale = RB_CHARACTER_GRAVITY / 10

    c.body_id = b3.CreateBody(world, body_def)

    // Feet box (lower half): dynamic friction for braking/sliding
    // s&box BodyBox: half-extent = BodyRadius * 0.5 (box width = BodyRadius)
    {
        half_ext_x: f32 = RB_BODY_RADIUS * 0.5
        half_ext_y: f32 = RB_FEET_HEIGHT * 0.5
        half_ext_z: f32 = RB_BODY_RADIUS * 0.5

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.friction = 0
        shape_def.baseMaterial.restitution = 0
        shape_def.baseMaterial.customColor = u32(b3.HexColor.LimeGreen)

        feet_volume: f32 = 8 * half_ext_x * half_ext_y * half_ext_z
        shape_def.density = (RB_CHARACTER_MASS * 0.4) / feet_volume

        feet_transform: b3.Transform = {{0, -RB_TOTAL_HEIGHT * 0.5 + half_ext_y, 0}, b3.Quat_identity}
        feet_box: b3.BoxHull = b3.MakeTransformedBoxHull(half_ext_x, half_ext_y, half_ext_z, feet_transform)
        c.feet_box_id = b3.CreateHullShape(c.body_id, shape_def, &feet_box.base)
    }

    // Body capsule (upper half): zero friction so we slide on walls
    {
        capsule_radius: f32 = RB_BODY_RADIUS * 0.707
        capsule_bottom: f32 = -RB_TOTAL_HEIGHT * 0.5 + RB_FEET_HEIGHT * 0.5 + capsule_radius
        capsule_top: f32 = RB_TOTAL_HEIGHT * 0.5 - capsule_radius

        if capsule_top > capsule_bottom {
            capsule: b3.Capsule = {{0, capsule_bottom, 0}, {0, capsule_top, 0}, capsule_radius}

            shape_def: b3.ShapeDef = b3.DefaultShapeDef()
            shape_def.baseMaterial.friction = 0
            shape_def.baseMaterial.restitution = 0
            shape_def.baseMaterial.customColor = u32(b3.HexColor.CornflowerBlue)

            h: f32 = capsule_top - capsule_bottom
            r: f32 = capsule_radius
            capsule_volume: f32 = b3.PI * r * r * (h + 4 * r / 3)
            shape_def.density = (RB_CHARACTER_MASS * 0.6) / capsule_volume

            c.body_capsule_id = b3.CreateCapsuleShape(c.body_id, shape_def, &capsule)
        }
    }

    // Cache own shapes for ignore list
    c.own_shape_count = int(b3.Body_GetShapes(c.body_id, raw_data(c.own_shapes[:]), 4))

    character_update_mass_center(c, 0)
}

// TraceBody: box shape cast matching s&box's TraceBody. Casts a box from `from` to `to` with given radius and height scale.
character_trace_body :: proc(c: ^RigidbodyCharacter, from: b3.Pos, to: b3.Pos, radius_scale: f32 = 1, height_scale: f32 = 1) -> TraceResult {
    result: TraceResult
    result.end_position = to
    result.normal = b3.Vec3_axisY
    result.hit_point = to
    result.fraction = 1
    result.hit = false
    result.started_solid = false

    translation: b3.Vec3 = to - from
    translation_len: f32 = b3.Length(translation)
    if translation_len < 1e-6 {
        return result
    }

    // Build box half extents matching s&box's BodyBox
    half_w: f32 = RB_BODY_RADIUS * 0.5 * radius_scale
    half_h: f32 = RB_TOTAL_HEIGHT * height_scale * 0.5
    half_d: f32 = RB_BODY_RADIUS * 0.5 * radius_scale

    // 8 corners of the box centered at `from`, with box bottom at from.y
    // s&box BodyBox: min=(-r*0.5*s, -r*0.5*s, 0), max=(r*0.5*s, r*0.5*s, height*hScale)
    // In box3d Y is up, so min.y=0 (feet), max.y=height*hScale (top)
    box_min_y: f32 = 0
    box_max_y: f32 = RB_TOTAL_HEIGHT * height_scale
    box_center_y: f32 = (box_min_y + box_max_y) * 0.5

    points: [8]b3.Vec3
    for i in 0 ..< 8 {
        sx: f32 = half_w if (i & 1) != 0 else -half_w
        sy: f32 = half_h if (i & 2) != 0 else -half_h
        sz: f32 = half_d if (i & 4) != 0 else -half_d
        points[i] = {sx, box_center_y + sy, sz}
    }

    proxy: b3.ShapeProxy
    proxy.points = raw_data(points[:])
    proxy.count = 8
    proxy.radius = 0

    cast_context: ClosestShapeCastContext
    for i in 0 ..< c.own_shape_count {
        cast_context.ignore_shapes[i] = c.own_shapes[i]
    }
    cast_context.ignore_count = c.own_shape_count
    cast_context.closest_fraction = 1
    cast_context.hit = false
    cast_context.started_solid = false
    cast_context.closest_shape = b3.nullShapeId

    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    _ = b3.World_CastShape(c.world, from, proxy, translation, filter, closest_shape_cast_callback, &cast_context)

    result.started_solid = cast_context.started_solid
    if cast_context.hit {
        result.hit = true
        result.fraction = cast_context.closest_fraction
        result.normal = cast_context.closest_normal
        result.hit_point = cast_context.closest_point
        result.end_position = from + cast_context.closest_fraction * translation
    }

    return result
}

character_is_standable_surface :: proc(normal: b3.Vec3) -> bool {
    max_slope_cos: f32 = math.cos(RB_MAX_SLOPE_ANGLE * b3.PI / 180)
    return b3.Dot(normal, b3.Vec3_axisY) >= max_slope_cos
}

// Get feet position from body center position
character_get_feet_position :: proc(c: ^RigidbodyCharacter) -> b3.Pos {
    pos: b3.Pos = b3.Body_GetPosition(c.body_id)
    return {pos.x, pos.y - RB_TOTAL_HEIGHT * 0.5, pos.z}
}

// CategorizeGround: s&box-style box cast with radius shrinking
character_categorize_ground :: proc(c: ^RigidbodyCharacter) {
    feet: b3.Pos = character_get_feet_position(c)

    // s&box: from = WorldPosition + Up*4, to = WorldPosition + Down*2 (Source units)
    from: b3.Pos = {feet.x, feet.y + 4 * SRC, feet.z}
    to: b3.Pos = {feet.x, feet.y - 2 * SRC, feet.z}

    radius_scale: f32 = 1
    tr: TraceResult = character_trace_body(c, from, to, radius_scale, 0.5)

    // Shrink radius if started solid or hit non-standable surface
    for tr.started_solid || (tr.hit && !character_is_standable_surface(tr.normal)) {
        radius_scale -= 0.1
        if radius_scale < 0.7 {
            character_update_ground(c, false, b3.Vec3_axisY)
            b3o.DrawLine(from, to, b3o.MakeColor(.Red))
            return
        }
        tr = character_trace_body(c, from, to, radius_scale, 0.5)
    }

    if !tr.started_solid && tr.hit && character_is_standable_surface(tr.normal) && c.jump_cooldown <= 0 {
        character_update_ground(c, true, tr.normal)
        b3o.DrawLine(from, tr.hit_point, b3o.MakeColor(.Green))
        b3o.DrawPoint(tr.hit_point, 5, b3o.MakeColor(.Green))
    } else {
        character_update_ground(c, false, b3.Vec3_axisY)
        b3o.DrawLine(from, to, b3o.MakeColor(.Gray))
    }
}

character_update_ground :: proc(c: ^RigidbodyCharacter, on_ground: bool, normal: b3.Vec3) {
    c.on_ground = on_ground
    c.ground_normal = normal
    if !on_ground {
        c.ground_velocity = b3.Vec3_zero
    }
}

// Reground / StickToGround: snap character to surface when on ground
character_reground :: proc(c: ^RigidbodyCharacter, step_size: f32) {
    if !c.on_ground {
        return
    }

    pos: b3.Pos = b3.Body_GetPosition(c.body_id)

    from: b3.Pos = {pos.x, pos.y + 0.05, pos.z}
    to: b3.Pos = {pos.x, pos.y - step_size, pos.z}

    radius_scale: f32 = 1
    tr: TraceResult = character_trace_body(c, from, to, radius_scale, 0.5)

    for tr.started_solid {
        radius_scale -= 0.1
        if radius_scale < 0.7 {
            return
        }
        tr = character_trace_body(c, from, to, radius_scale, 0.5)
    }

    if tr.hit {
        target_pos: b3.Pos = {tr.end_position.x, tr.end_position.y + 0.01, tr.end_position.z}
        delta_y: f32 = target_pos.y - pos.y

        rot: b3.Quat = b3.Body_GetRotation(c.body_id)
        b3.Body_SetTransform(c.body_id, target_pos, rot)

        // If we moved upward, kill vertical velocity to prevent bouncing
        if delta_y > 0.01 {
            vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)
            vel.y = 0
            b3.Body_SetLinearVelocity(c.body_id, vel)
        }

        b3o.DrawLine(from, tr.end_position, b3o.MakeColor(.Cyan))
    }
}

// TryStep: 4-phase trace-based step-up algorithm. Returns true if a step was taken and step_position was set.
character_try_step :: proc(c: ^RigidbodyCharacter, max_step_height: f32) -> bool {
    pos: b3.Pos = b3.Body_GetPosition(c.body_id)
    vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)

    // Only step when on ground and moving
    if !c.on_ground {
        return false
    }

    // Horizontal velocity direction
    h_vel: b3.Vec3 = {vel.x, 0, vel.z}
    h_speed: f32 = b3.Length(h_vel)
    if h_speed < 0.01 {
        return false
    }
    move_dir: b3.Vec3 = {h_vel.x / h_speed, 0, h_vel.z / h_speed}

    // Phase 1 - FORWARD: trace body forward in velocity direction. Start slightly behind (offset by skin)
    forward_dist: f32 = h_speed * (1.0 / 60.0) + RB_BODY_RADIUS // one frame of movement + radius
    forward_from: b3.Pos = pos - RB_SKIN * move_dir
    forward_to: b3.Pos = pos + forward_dist * move_dir

    radius_scale: f32 = 1
    tr_forward: TraceResult = character_trace_body(c, forward_from, forward_to, radius_scale)

    for tr_forward.started_solid {
        radius_scale -= 0.1
        if radius_scale < 0.6 {
            b3o.DrawLine(forward_from, forward_to, b3o.MakeColor(.Red))
            return false
        }
        tr_forward = character_trace_body(c, forward_from, forward_to, radius_scale)
    }

    if !tr_forward.hit {
        // No obstacle ahead, no step needed
        return false
    }

    b3o.DrawLine(forward_from, tr_forward.end_position, b3o.MakeColor(.Yellow))

    // Remaining velocity direction after hit
    hit_pos: b3.Pos = tr_forward.end_position

    // Phase 2 - UP: trace straight up from hit position
    up_from: b3.Pos = hit_pos
    up_to: b3.Pos = {hit_pos.x, hit_pos.y + max_step_height, hit_pos.z}
    tr_up: TraceResult = character_trace_body(c, up_from, up_to, radius_scale)

    if tr_up.started_solid {
        b3o.DrawLine(up_from, up_to, b3o.MakeColor(.Red))
        return false
    }

    top_pos: b3.Pos = tr_up.end_position if tr_up.hit else up_to
    up_distance: f32 = top_pos.y - up_from.y
    if up_distance < 0.005 {
        // Too tight to step up
        b3o.DrawLine(up_from, top_pos, b3o.MakeColor(.Red))
        return false
    }

    b3o.DrawLine(up_from, top_pos, b3o.MakeColor(.Yellow))

    // Phase 3 - ACROSS: from top position, trace in move direction
    across_dist: f32 = forward_dist * (1 - tr_forward.fraction) + RB_BODY_RADIUS * 0.5
    across_from: b3.Pos = top_pos
    across_to: b3.Pos = top_pos + across_dist * move_dir
    tr_across: TraceResult = character_trace_body(c, across_from, across_to, radius_scale)

    if tr_across.started_solid {
        b3o.DrawLine(across_from, across_to, b3o.MakeColor(.Red))
        return false
    }

    across_pos: b3.Pos = tr_across.end_position if tr_across.hit else across_to
    b3o.DrawLine(across_from, across_pos, b3o.MakeColor(.Yellow))

    // Phase 4 - DOWN: from across position, trace straight down
    down_from: b3.Pos = across_pos
    down_to: b3.Pos = {across_pos.x, across_pos.y - max_step_height, across_pos.z}
    tr_down: TraceResult = character_trace_body(c, down_from, down_to, radius_scale)

    if !tr_down.hit {
        b3o.DrawLine(down_from, down_to, b3o.MakeColor(.Red))
        return false
    }

    if !character_is_standable_surface(tr_down.normal) {
        b3o.DrawLine(down_from, tr_down.end_position, b3o.MakeColor(.Red))
        return false
    }

    // Check we actually stepped up (not just laterally)
    step_height: f32 = tr_down.end_position.y - pos.y
    if step_height < 0.01 {
        return false
    }

    b3o.DrawLine(down_from, tr_down.end_position, b3o.MakeColor(.Yellow))
    b3o.DrawPoint(tr_down.end_position, 8, b3o.MakeColor(.Yellow))

    // Teleport body to step position
    step_pos: b3.Pos = {tr_down.end_position.x, tr_down.end_position.y + 0.01, tr_down.end_position.z}
    rot: b3.Quat = b3.Body_GetRotation(c.body_id)
    b3.Body_SetTransform(c.body_id, step_pos, rot)

    // Kill vertical velocity, scale horizontal by 0.9
    new_vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)
    new_vel.x *= 0.9
    new_vel.y = 0
    new_vel.z *= 0.9
    b3.Body_SetLinearVelocity(c.body_id, new_vel)

    c.step_position = step_pos
    return true
}

character_restore_step :: proc(c: ^RigidbodyCharacter) {
    if !c.did_step {
        return
    }

    // After physics, restore to step position to prevent double-velocity
    rot: b3.Quat = b3.Body_GetRotation(c.body_id)
    b3.Body_SetTransform(c.body_id, c.step_position, rot)
    c.did_step = false
}

// AddClamped: add vector but cap the addition's magnitude
character_add_clamped :: proc(current: b3.Vec3, add: b3.Vec3, max_add_length: f32) -> b3.Vec3 {
    add_value: b3.Vec3 = add
    add_len: f32 = b3.Length(add_value)
    if add_len > max_add_length && add_len > 0 {
        add_value = (max_add_length / add_len) * add_value
    }
    return current + add_value
}

// UpdateMassCenter: s&box formula
character_update_mass_center :: proc(c: ^RigidbodyCharacter, wish_speed: f32) {
    mass_data: b3.MassData = b3.Body_GetMassData(c.body_id)
    half_height: f32 = RB_TOTAL_HEIGHT * 0.5

    if c.on_ground {
        // s&box: massCenter = clamp(WishSpeed, 0, halfHeight)
        center_offset: f32 = clamp(wish_speed, 0, half_height)
        mass_data.center = {0, center_offset - half_height, 0}
    } else {
        mass_data.center = {0, 0, 0}
    }

    b3.Body_SetMassData(c.body_id, mass_data)
}

// UpdateBody: set friction, gravity, damping per s&box
character_update_body :: proc(c: ^RigidbodyCharacter, wish_velocity: b3.Vec3) {
    wish_len: f32 = b3.Length(wish_velocity)
    vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)
    vel_len: f32 = b3.Length(vel)

    // Feet friction: s&box wantsBrakes when wish < 5 Source/s or wish < vel * 0.9
    feet_friction: f32 = 0
    if c.on_ground {
        wants_brakes: bool = wish_len < (5 * SRC) || wish_len < vel_len * 0.9
        if wants_brakes {
            // s&box: 1 + 100 * BrakePower * GroundFriction = 1 + 100 * 0.2 * 0.6 = 13.0
            feet_friction = 1 + 100 * RB_BRAKE_POWER * RB_SURFACE_FRICTION
        }
    }
    b3.Shape_SetFriction(c.feet_box_id, feet_friction)

    // Mass center
    character_update_mass_center(c, wish_len)

    // Gravity: s&box disables gravity when stationary on stable ground
    // s&box: wantsGravity if !onGround || velocity > 1 Source/s || groundVel > 1 Source/s
    wants_gravity: bool = false
    if !c.on_ground {
        wants_gravity = true
    }
    if vel_len > (1 * SRC) {
        wants_gravity = true
    }
    if b3.Length(c.ground_velocity) > (1 * SRC) {
        wants_gravity = true
    }
    b3.Body_SetGravityScale(c.body_id, (RB_CHARACTER_GRAVITY / 10) if wants_gravity else 0)

    // Linear damping: s&box: brakes when wish < 1 unit/s && groundVel < 1 unit/s
    wants_damping: bool = c.on_ground && wish_len < (1 * SRC) && b3.Length(c.ground_velocity) < (1 * SRC)
    b3.Body_SetLinearDamping(c.body_id, (10 * RB_BRAKE_POWER) if wants_damping else RB_AIR_FRICTION)
}

// AddVelocity: s&box's MoveMode.Walk velocity model
character_add_velocity :: proc(c: ^RigidbodyCharacter, wish_velocity: b3.Vec3) {
    // Walk mode strips vertical component
    wish: b3.Vec3 = {wish_velocity.x, 0, wish_velocity.z}
    wish_len: f32 = b3.Length(wish)
    if wish_len < 0.001 {
        return
    }

    ground_friction_factor: f32 = 0.25 + RB_SURFACE_FRICTION * 10
    vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)
    saved_y: f32 = vel.y

    velocity: b3.Vec3 = vel - c.ground_velocity
    speed: f32 = b3.Length(velocity)
    max_speed: f32 = max(wish_len, speed)

    if c.on_ground {
        amount: f32 = 1 * ground_friction_factor
        velocity = character_add_clamped(velocity, amount * wish, wish_len * amount)
    } else {
        amount: f32 = 0.05
        velocity = character_add_clamped(velocity, amount * wish, wish_len)
    }

    // Cap at max speed
    new_speed: f32 = b3.Length(velocity)
    if new_speed > max_speed && new_speed > 0 {
        velocity = (max_speed / new_speed) * velocity
    }

    velocity = velocity + c.ground_velocity
    if c.on_ground {
        velocity.y = saved_y
    }

    b3.Body_SetLinearVelocity(c.body_id, velocity)
}

// PreStep: UpdateBody + AddVelocity + TryStep
character_pre_step :: proc(c: ^RigidbodyCharacter, time_step: f32, forward: b3.Vec3, right: b3.Vec3, throttle: b3o.Vec2) {
    if c.jump_cooldown > 0 {
        c.jump_cooldown -= time_step
    }

    // Compute wish velocity from input
    max_speed: f32 = RB_RUN_SPEED if c.sprint else RB_WALK_SPEED
    wish_velocity: b3.Vec3 = max_speed * throttle.x * forward + max_speed * throttle.y * right
    wish_speed: f32 = b3.Length(wish_velocity)
    if wish_speed > max_speed {
        wish_velocity = (max_speed / wish_speed) * wish_velocity
    }
    c.last_wish_velocity = wish_velocity

    // 1. UpdateBody: set friction, mass center, gravity, damping
    character_update_body(c, wish_velocity)

    // 2. AddVelocity: apply wish velocity (s&box model)
    character_add_velocity(c, wish_velocity)

    // 3. TryStep: 4-phase step-up
    c.did_step = character_try_step(c, RB_STEP_UP_HEIGHT)

    c.mass_center_world = b3.Body_GetWorldCenter(c.body_id)
}

// PostStep: RestoreStep + Reground + CategorizeGround
character_post_step :: proc(c: ^RigidbodyCharacter, time_step: f32) {
    // 1. RestoreStep: teleport back to step position if we stepped
    character_restore_step(c)

    // 2. Reground / StickToGround
    character_reground(c, RB_STEP_DOWN_HEIGHT)

    // 3. CategorizeGround
    character_categorize_ground(c)
}

character_jump :: proc(c: ^RigidbodyCharacter) {
    if c.on_ground && c.jump_cooldown <= 0 {
        velocity: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)
        velocity.y = RB_JUMP_SPEED
        b3.Body_SetLinearVelocity(c.body_id, velocity)
        c.on_ground = false
        c.jump_cooldown = RB_JUMP_COOLDOWN_TIME
    }
}

character_draw_debug :: proc(c: ^RigidbodyCharacter) {
    pos: b3.Pos = b3.Body_GetPosition(c.body_id)
    vel: b3.Vec3 = b3.Body_GetLinearVelocity(c.body_id)

    // Draw velocity vector (purple)
    b3o.DrawLine(pos, b3.OffsetPos(pos, vel), b3o.MakeColor(.Purple))

    // Draw wish velocity (orange)
    b3o.DrawLine(pos, b3.OffsetPos(pos, c.last_wish_velocity), b3o.MakeColor(.Orange))

    // Draw mass center (yellow dot)
    b3o.DrawPoint(c.mass_center_world, 8, b3o.MakeColor(.Yellow))

    // Draw ground indicator
    if c.on_ground {
        bottom: b3.Pos = {pos.x, pos.y - RB_TOTAL_HEIGHT * 0.5, pos.z}
        b3o.DrawLine(bottom, b3.OffsetPos(bottom, 0.3 * c.ground_normal), b3o.MakeColor(.Green))
    }
}

// ------------------------------------------------------------------------------------------------
// The sample
// ------------------------------------------------------------------------------------------------

@(private = "file")
mesh_body :: proc(ctx: ^b3o.SampleContext, file: string, position: b3.Pos, scale: b3.Vec3) -> ^b3.MeshData {
    path_buffer: [256]u8
    mesh: ^b3.MeshData = shared.CreateMeshData(shared.MeshPath(file, path_buffer[:]), 1, false, false, true, true)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = position
    body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    if mesh != nil {
        _ = b3.CreateMeshShape(body, shape_def, mesh, scale)
    }
    return mesh
}

rigid_body_create :: proc(ctx: ^b3o.SampleContext) {
    start_position: b3.Pos = {7.5, 2, 9}

    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 5, start_position)
    }

    character_initialize(&rb_character, ctx.world, start_position)

    // Main level mesh (test_map01), stairs, high-poly building and the voxel meshes (dense triangle terrain)
    rb_level_mesh = mesh_body(ctx, "test_map01.obj", {0, 0, 0}, b3.Vec3_one)
    rb_stairs = mesh_body(ctx, "stairs.obj", {-10, 0, 0}, {0.75, 0.75, -1.5})
    rb_building = mesh_body(ctx, "building.obj", {-5, 0, -10}, b3.Vec3_one)
    rb_voxel01 = mesh_body(ctx, "voxel_mesh_01.obj", {10, 0, -10}, b3.Vec3_one)
    rb_voxel02 = mesh_body(ctx, "voxel_mesh_02.obj", {10, 0, 10}, b3.Vec3_one)

    // Height field terrain
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {20, 0, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        rb_height_field = b3.CreateWave(50, 50, b3.Vec3_one, 0.02, 0.04, true)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHeightFieldShape(body, shape_def, rb_height_field)
    }

    // Hull obstacles on top of mesh level
    hull_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    hull_shape_def.baseMaterial.friction = 0.6

    // Ramp (tilted box)
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {6, 1, 4}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, -20 * b3.DEG_TO_RAD)
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.OliveDrab)
        box: b3.BoxHull = b3.MakeBoxHull(3, 0.15, 1.5)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Steep ramp (too steep to stand on)
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {6, 2, -4}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, -50 * b3.DEG_TO_RAD)
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.IndianRed)
        box: b3.BoxHull = b3.MakeBoxHull(2.5, 0.15, 1.5)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Elevated platforms with gaps
    for i in 0 ..< 3 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-4 + 3.5 * f32(i), 1.2, -5}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
        box: b3.BoxHull = b3.MakeBoxHull(1.2, 0.15, 1.2)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Step-height test (increasing lip heights)
    for i in 0 ..< 5 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        lip_height: f32 = 0.05 + 0.08 * f32(i)
        body_def.position = {-8, lip_height, -1 + 2 * f32(i)}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.CornflowerBlue)
        box: b3.BoxHull = b3.MakeBoxHull(1, lip_height, 0.6)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Wall
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 1.5, 10}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.DarkSlateGray)
        box: b3.BoxHull = b3.MakeBoxHull(4, 1.5, 0.2)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Dynamic boxes to push around
    for i in 0 ..< 3 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {3 + 1.5 * f32(i), 0.5, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.Gold)
        box: b3.BoxHull = b3.MakeBoxHull(0.4, 0.4, 0.4)
        _ = b3.CreateHullShape(body, hull_shape_def, &box.base)
    }

    // Dynamic sphere
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-3, 1, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull_shape_def.baseMaterial.customColor = u32(b3.HexColor.Orange)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(body, hull_shape_def, &sphere)
    }

    ctx.third_person = true
    rb_show_debug = true
}

rigid_body_destroy :: proc(ctx: ^b3o.SampleContext) {
    ctx.third_person = false
    shared.DestroyMeshData(rb_level_mesh)
    shared.DestroyMeshData(rb_stairs)
    shared.DestroyMeshData(rb_building)
    shared.DestroyMeshData(rb_voxel01)
    shared.DestroyMeshData(rb_voxel02)
    b3.DestroyHeightField(rb_height_field)
    rb_level_mesh = nil
    rb_stairs = nil
    rb_building = nil
    rb_voxel01 = nil
    rb_voxel02 = nil
    rb_height_field = nil
}

rigid_body_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }

    if key == .V {
        rb_show_debug = !rb_show_debug
    }
}

// The C++ Step() runs code on both sides of Sample::Step(), so this sample steps the world itself (SampleStep)
rigid_body_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    hertz: f32 = ctx.hertz
    time_step: f32 = 1 / hertz if hertz > 0 else 0

    // Read input
    throttle: b3o.Vec2 = {0, 0}
    forward: b3.Vec3 = -ctx.camera.forward
    right: b3.Vec3 = ctx.camera.right
    forward.y = 0

    // Normalize forward to horizontal plane
    forward_len: f32 = b3.Length(forward)
    if forward_len > 0.001 {
        forward *= 1 / forward_len
    }

    if ctx.third_person {
        input: ^b3o.Input = ctx.input
        if input.key_down[.W] {
            throttle.x += 1
        }
        if input.key_down[.S] {
            throttle.x -= 1
        }
        if input.key_down[.A] {
            throttle.y -= 1
        }
        if input.key_down[.D] {
            throttle.y += 1
        }

        if input.key_down[.SPACE] {
            character_jump(&rb_character)
        }

        rb_character.sprint = rb_character.on_ground && b3o.InputShift(input)
    }

    // Pre-step: manipulate velocity before physics
    character_pre_step(&rb_character, time_step, forward, right, throttle)

    // Run physics
    b3o.SampleStep(ctx)

    // Post-step: re-categorize ground and apply corrections
    character_post_step(&rb_character, time_step)

    // Follow the character with the camera.
    char_pos: b3.Pos = b3.Body_GetPosition(rb_character.body_id)
    pos: b3.Pos = char_pos
    if ctx.third_person {
        ctx.camera.pivot = char_pos
        b3o.CameraUpdate(&ctx.camera)

        // Keep the eye from clipping through geometry. Cast from the character toward the eye and, on a hit, shorten the boom for this frame only.
        // Restoring the radius lets the next frame start from the user's chosen distance instead of ratcheting inward.
        camera_radius: f32 = 0.15
        translation: b3.Vec3 = b3o.PosToVec3(ctx.camera.eye - char_pos)
        desired_dist: f32 = b3.Length(translation)

        if desired_dist > 0.01 {
            filter: b3.QueryFilter = b3.DefaultQueryFilter()
            ray_result: b3.RayResult = b3.World_CastRayClosest(ctx.world, char_pos, translation, filter)

            if ray_result.hit {
                clamped_dist: f32 = ray_result.fraction * desired_dist - camera_radius
                if clamped_dist < 0.1 {
                    clamped_dist = 0.1
                }

                saved_radius: f32 = ctx.camera.radius
                ctx.camera.radius = min(saved_radius, clamped_dist)
                b3o.CameraUpdate(&ctx.camera)
                ctx.camera.radius = saved_radius
            }
        }
    }

    // Debug visualization
    if rb_show_debug {
        character_draw_debug(&rb_character)
    }

    // HUD text
    vel: b3.Vec3 = b3.Body_GetLinearVelocity(rb_character.body_id)
    speed: f32 = math.sqrt(vel.x * vel.x + vel.z * vel.z)
    b3o.DrawTextLine(ctx, "Rigid Body Character (s&box-style)")
    b3o.DrawTextLine(ctx, "position: %.2f %.2f %.2f", pos.x, pos.y, pos.z)
    b3o.DrawTextLine(ctx, "velocity: %.2f %.2f %.2f (horizontal: %.2f)", vel.x, vel.y, vel.z, speed)
    b3o.DrawTextLine(ctx, "on ground: %s | sprint: %s", "yes" if rb_character.on_ground else "no",
        "yes" if rb_character.sprint else "no")
    b3o.DrawTextLine(ctx, "WASD=move Space=jump Shift=sprint T=camera V=debug")
}

rigid_body_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes({{0, 0, 0.02}, b3.Quat_identity}, 2)
}

rigid_body_controls :: proc(ctx: ^b3o.SampleContext) {
    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ctx.ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }

    _ = b3o.UiCheckbox(ctx.ui, "Debug (V)", &rb_show_debug)

    b3o.UiSpace(ctx.ui)
    b3o.UiLabelf(ctx.ui, "Ground: %s", "YES" if rb_character.on_ground else "NO")

    vel: b3.Vec3 = b3.Body_GetLinearVelocity(rb_character.body_id)
    h_speed: f32 = math.sqrt(vel.x * vel.x + vel.z * vel.z)
    b3o.UiLabelf(ctx.ui, "Speed: %.2f m/s", h_speed)
    b3o.UiLabelf(ctx.ui, "Vertical: %.2f m/s", vel.y)

    mc: b3.Pos = rb_character.mass_center_world
    pos: b3.Pos = b3.Body_GetPosition(rb_character.body_id)
    b3o.UiLabelf(ctx.ui, "Mass center offset: %.2f", mc.y - pos.y)
}
