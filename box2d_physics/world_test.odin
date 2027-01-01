#+build !js
package box2d_odin

import b2 "vendor:box2d"
import "core:sync"
import "core:testing"

// --- Tests ---

@(private="file", thread_local)
sensor_begin_count: int
@(private="file", thread_local)
sensor_end_count: int

@(test)
test_world_steps_in_fixed_slices :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    ctx: WorldContext
    WorldInit(&ctx, 1, {0, -10})
    defer WorldFinit(&ctx)
    body: b2.BodyId = CreateBody(&ctx, {0, 0}, {10, 10}, .dynamicBody)
    CreateShapeBox(body, {10, 10}, 1)
    start: b2.Vec2 = b2.Body_GetPosition(body)

    WorldUpdate(&ctx, 0.005)                                                               // less than one slice: nothing is simulated
    testing.expect_value(t, b2.Body_GetPosition(body), start)
    WorldUpdate(&ctx, 0.005)
    testing.expect_value(t, b2.Body_GetPosition(body), start)
    WorldUpdate(&ctx, 0.01)                                                                // the leftover adds up to a full 1/60 s slice
    testing.expect(t, b2.Body_GetPosition(body).y < start.y, "gravity pulls it down")

    for _ in 0 ..< 60 { WorldUpdate(&ctx, 1.0 / 60) }
    testing.expect(t, b2.Body_GetPosition(body).y < start.y - 4, "after a second it fell about five metres")
}

@(test)
test_world_reports_sensor_events :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    sensor_begin_count = 0
    sensor_end_count = 0
    ctx: WorldContext
    WorldInit(&ctx, 1, {0, 0},
        proc(event: b2.SensorBeginTouchEvent) { sensor_begin_count += 1 },
        proc(event: b2.SensorEndTouchEvent) { sensor_end_count += 1 })
    defer WorldFinit(&ctx)

    zone: b2.BodyId = CreateBody(&ctx, {0, 0}, {40, 40}, .staticBody)
    CreateShapeBox(zone, {40, 40}, 1, isSensor = true, enableSensorEvents = true)
    visitor: b2.BodyId = CreateBody(&ctx, {10, 10}, {10, 10}, .dynamicBody)
    CreateShapeBox(visitor, {10, 10}, 2, enableSensorEvents = true)

    for _ in 0 ..< 5 { WorldUpdate(&ctx, 1.0 / 60) }
    testing.expect_value(t, sensor_begin_count, 1)
    testing.expect_value(t, sensor_end_count, 0)

    BodyLinearVelocity(visitor, {0, 0})
    b2.Body_SetTransform(visitor, {500, 500}, b2.MakeRot(0))                              // leaves the zone
    for _ in 0 ..< 5 { WorldUpdate(&ctx, 1.0 / 60) }
    testing.expect_value(t, sensor_end_count, 1)
}

// The float results of the C library are bit for bit the same on every processor: a stack of boxes settles for 3 seconds and the positions are hashed. The pinned value was made on
// x86 64; a phone (ARM64, another compiler flag set for the C code, fused multiply add) that differs shows it here, not in a game that needs its players to agree.
PINNED_STACK_HASH :: 0x66b9b1ef

@(test)
test_device_a_stack_settles_to_the_same_bits_on_every_processor :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    ctx: WorldContext
    WorldInit(&ctx, 1, {0, -10})
    defer WorldFinit(&ctx)
    ground: b2.BodyId = CreateBody(&ctx, {0, 0}, {200, 10}, .staticBody)
    CreateShapeBox(ground, {200, 10}, 1)
    bodies: [8]b2.BodyId
    for i in 0 ..< len(bodies) {
        bodies[i] = CreateBody(&ctx, {f32(i % 2) * 0.7, 12 + f32(i) * 11}, {10, 10}, .dynamicBody)
        CreateShapeBox(bodies[i], {10, 10}, 1)
    }
    for _ in 0 ..< 180 { WorldUpdate(&ctx, 1.0 / 60) }
    state: u32 = 2166136261
    for body in bodies {
        position: b2.Vec2 = b2.Body_GetPosition(body)
        rotation: f32 = b2.Rot_GetAngle(b2.Body_GetRotation(body))
        for value in ([3]f32{position.x, position.y, rotation}) {
            bits: u32 = transmute(u32)value
            for shift in ([4]u32{0, 8, 16, 24}) {
                state = (state ~ ((bits >> shift) & 0xff)) * 16777619
            }
        }
    }
    testing.expect_value(t, state, u32(PINNED_STACK_HASH))
}
