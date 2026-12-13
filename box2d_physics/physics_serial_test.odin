#+build !js
package box2d_odin

import "core:math"
import "core:testing"
import "core:sync"
import b2 "vendor:box2d"
import serial "../binary_serialization"

// --- Tests ---

@(private="file")
make_test_world :: proc() -> b2.WorldId {
    world_def: b2.WorldDef = b2.DefaultWorldDef()
    world_def.gravity = {0, -10}
    return b2.CreateWorld(world_def)
}

@(private="file")
TestDesc :: struct {
    bodies: [8]PhysicsBodyDesc,
    shapes: [16]PhysicsShapeDesc,
    joints: [4]PhysicsJointDesc,
    desc: PhysicsDesc,
}

@(private="file")
test_desc_init :: proc(storage: ^TestDesc) {
    storage.desc = {bodies = storage.bodies[:], shapes = storage.shapes[:], joints = storage.joints[:]}
}

// A small level: a ground chain, a character (capsule, fixed rotation), a crate, a ball, a pendulum with a hinge, a sensor
@(private="file")
build_level :: proc(storage: ^TestDesc) {
    test_desc_init(storage)
    desc: ^PhysicsDesc = &storage.desc

    ground, _ := PhysicsAddBody(desc, .staticBody, {0, 0})
    PhysicsAddChain(desc, ground, {{20, 0.5}, {5, 0.5}, {-5, 0}, {-20, 0}})      // a chain is one sided: right to left is solid on top
    PhysicsAddSegment(desc, ground, {-20, 10}, {-20, 0})

    character, _ := PhysicsAddBody(desc, .dynamicBody, {-8, 3}, 0, 100)
    desc.bodies[character].fixed_rotation = true
    desc.bodies[character].linear_damping = 0.1
    feet := PhysicsAddCapsule(desc, character, {0, -0.5}, {0, 0.5}, 0.3)
    feet.friction = 0.9
    feet.user_id = 101

    crate, _ := PhysicsAddBody(desc, .dynamicBody, {-4, 2}, 0.3, 200)
    PhysicsAddBox(desc, crate, 0.5, 0.5, {}, 0).restitution = 0.2
    PhysicsAddPolygon(desc, crate, {{-0.6, -0.1}, {0.6, -0.1}, {0.6, 0.1}, {-0.6, 0.1}}, 0.02)

    ball, _ := PhysicsAddBody(desc, .dynamicBody, {2, 5})
    PhysicsAddCircle(desc, ball, 0.4).restitution = 0.8
    desc.bodies[ball].bullet = true
    desc.bodies[ball].linear_velocity = {1, 0}

    pivot, _ := PhysicsAddBody(desc, .staticBody, {10, 6})
    arm, _ := PhysicsAddBody(desc, .dynamicBody, {12, 6})
    PhysicsAddBox(desc, arm, 1, 0.1)
    hinge := PhysicsAddRevolute(desc, pivot, arm, {10, 6})
    hinge.enable_limit = true
    hinge.lower_angle = -1
    hinge.upper_angle = 1
    hinge.user_id = 300

    trigger, _ := PhysicsAddBody(desc, .staticBody, {0, 1})
    zone := PhysicsAddBox(desc, trigger, 2, 1)
    zone.sensor = true
    zone.sensor_events = true
    zone.category = 8
    zone.mask = 2
    zone.group = -3
}

@(private="file")
save_desc :: proc(desc: PhysicsDesc, buffer: []byte) -> []byte {
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    PhysicsDescWrite(&writer, desc)
    return serial.FileEnd(&writer)
}

@(test)
test_physics_description_round_trip_is_exact :: proc(t: ^testing.T) {
    original := new(TestDesc)
    loaded := new(TestDesc)
    defer { free(original); free(loaded) }
    build_level(original)

    buffer := make([]byte, 16384)
    defer delete(buffer)
    bytes: []byte = save_desc(original.desc, buffer)
    testing.expect(t, bytes != nil)
    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)

    test_desc_init(loaded)
    testing.expect(t, PhysicsDescRead(file, &loaded.desc))
    testing.expect_value(t, loaded.desc.body_count, original.desc.body_count)
    testing.expect_value(t, loaded.desc.shape_count, original.desc.shape_count)
    testing.expect_value(t, loaded.desc.joint_count, original.desc.joint_count)
    for i in 0 ..< original.desc.body_count { testing.expectf(t, loaded.bodies[i] == original.bodies[i], "body %d", i) }
    for i in 0 ..< original.desc.shape_count {
        // the points that are not in use are not saved, compare what matters
        a: PhysicsShapeDesc = original.shapes[i]
        b: PhysicsShapeDesc = loaded.shapes[i]
        same: bool = a.kind == b.kind && a.body == b.body && a.a == b.a && a.b == b.b && a.half == b.half && a.angle == b.angle
        same &&= a.radius == b.radius && a.point_count == b.point_count && a.is_loop == b.is_loop && a.density == b.density
        same &&= a.friction == b.friction && a.restitution == b.restitution && a.rolling_resistance == b.rolling_resistance
        same &&= a.category == b.category && a.mask == b.mask && a.group == b.group && a.sensor == b.sensor
        same &&= a.sensor_events == b.sensor_events && a.contact_events == b.contact_events && a.hit_events == b.hit_events && a.user_id == b.user_id
        for p in 0 ..< int(a.point_count) { same &&= a.points[p] == b.points[p] }
        testing.expectf(t, same, "shape %d", i)
    }
    for i in 0 ..< original.desc.joint_count { testing.expectf(t, loaded.joints[i] == original.joints[i], "joint %d", i) }
}

@(test)
test_created_from_a_loaded_file_behaves_exactly_like_the_original :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    original := new(TestDesc)
    loaded := new(TestDesc)
    defer { free(original); free(loaded) }
    build_level(original)
    buffer := make([]byte, 16384)
    defer delete(buffer)
    file, _, _ := serial.FileOpen(save_desc(original.desc, buffer))
    test_desc_init(loaded)
    testing.expect(t, PhysicsDescRead(file, &loaded.desc))

    world_a: b2.WorldId = make_test_world()
    world_b: b2.WorldId = make_test_world()
    defer { b2.DestroyWorld(world_a); b2.DestroyWorld(world_b) }
    bodies_a, bodies_b: [8]b2.BodyId
    skipped_a, ok_a := PhysicsCreate(world_a, original.desc, bodies_a[:])
    skipped_b, ok_b := PhysicsCreate(world_b, loaded.desc, bodies_b[:])
    testing.expect(t, ok_a && ok_b)
    testing.expect_value(t, skipped_a, 0)
    testing.expect_value(t, skipped_b, 0)

    for _ in 0 ..< 240 {
        b2.World_Step(world_a, 1.0 / 60, 4)
        b2.World_Step(world_b, 1.0 / 60, 4)
    }
    for i in 0 ..< original.desc.body_count {
        position_a: Vec2 = b2.Body_GetPosition(bodies_a[i])
        position_b: Vec2 = b2.Body_GetPosition(bodies_b[i])
        testing.expectf(t, position_a == position_b, "body %d: %v and %v", i, position_a, position_b)    // same inputs, same simulation
    }

    // the level is a working level: the character landed on the ground and did not tip over, the pendulum is inside its limit
    character: Vec2 = b2.Body_GetPosition(bodies_b[1])
    testing.expectf(t, character.y < 1.3 && character.y > 0.5, "the character stands on the ground, it is at %v", character)
    testing.expect(t, abs(b2.Rot_GetAngle(b2.Body_GetRotation(bodies_b[1]))) < 1e-4, "fixed rotation was kept")
    arm_angle: f32 = b2.Rot_GetAngle(b2.Body_GetRotation(bodies_b[5]))
    testing.expect(t, arm_angle > -1.05 && arm_angle < 1.05, "the hinge limit was kept")
}

@(test)
test_entities_link_to_their_bodies_and_shapes :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    storage := new(TestDesc)
    defer free(storage)
    build_level(storage)
    world: b2.WorldId = make_test_world()
    defer b2.DestroyWorld(world)
    bodies: [8]b2.BodyId
    PhysicsCreate(world, storage.desc, bodies[:])

    testing.expect_value(t, uintptr(b2.Body_GetUserData(bodies[1])), uintptr(100))   // the character
    testing.expect_value(t, uintptr(b2.Body_GetUserData(bodies[2])), uintptr(200))   // the crate
    testing.expect_value(t, b2.Body_GetType(bodies[0]), b2.BodyType.staticBody)
    testing.expect_value(t, b2.Body_GetShapeCount(bodies[0]), i32(4))                // the 3 segments of the chain and the wall segment
    testing.expect_value(t, b2.Body_GetShapeCount(bodies[2]), i32(2))                // box and polygon
    testing.expect(t, b2.Body_IsBullet(bodies[3]))

    shapes: [4]b2.ShapeId
    found: []b2.ShapeId = b2.Body_GetShapes(bodies[1], shapes[:])
    testing.expect_value(t, len(found), 1)
    testing.expect_value(t, uintptr(b2.Shape_GetUserData(shapes[0])), uintptr(101))
    testing.expect_value(t, b2.Shape_GetFriction(shapes[0]), f32(0.9))
    testing.expect(t, b2.Body_GetMotionLocks(bodies[1]).angularZ)

    sensor_shapes: [2]b2.ShapeId
    sensor_found: []b2.ShapeId = b2.Body_GetShapes(bodies[6], sensor_shapes[:])
    testing.expect_value(t, len(sensor_found), 1)
    testing.expect(t, b2.Shape_IsSensor(sensor_found[0]))
    filter: b2.Filter = b2.Shape_GetFilter(sensor_found[0])
    testing.expect_value(t, filter.categoryBits, u64(8))
    testing.expect_value(t, filter.groupIndex, i32(-3))
}

@(test)
test_a_description_can_take_the_settled_state_of_a_world :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    storage := new(TestDesc)
    defer free(storage)
    test_desc_init(storage)
    desc: ^PhysicsDesc = &storage.desc
    floor, _ := PhysicsAddBody(desc, .staticBody, {0, 0})
    PhysicsAddSegment(desc, floor, {-10, 0}, {10, 0})
    prop, _ := PhysicsAddBody(desc, .dynamicBody, {0, 4})
    PhysicsAddBox(desc, prop, 0.5, 0.5)

    world: b2.WorldId = make_test_world()
    defer b2.DestroyWorld(world)
    bodies: [4]b2.BodyId
    PhysicsCreate(world, desc^, bodies[:])
    for _ in 0 ..< 240 { b2.World_Step(world, 1.0 / 60, 4) }

    PhysicsDescUpdateFromWorld(desc, bodies[:])
    testing.expect(t, abs(desc.bodies[prop].position.y - 0.5) < 0.05, "the crate rests on the floor now")
    testing.expect(t, abs(desc.bodies[prop].linear_velocity.y) < 0.01)
    testing.expect_value(t, desc.bodies[floor].position, Vec2{0, 0})
}

@(test)
test_shapes_that_box2d_cannot_make_are_skipped_and_counted :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    storage := new(TestDesc)
    defer free(storage)
    test_desc_init(storage)
    desc: ^PhysicsDesc = &storage.desc
    body, _ := PhysicsAddBody(desc, .dynamicBody, {0, 0})
    PhysicsAddPolygon(desc, body, {{0, 0}, {1, 0}, {2, 0}})                          // in a line: no hull
    PhysicsAddCircle(desc, body, 0.5)

    world: b2.WorldId = make_test_world()
    defer b2.DestroyWorld(world)
    bodies: [4]b2.BodyId
    skipped, ok := PhysicsCreate(world, desc^, bodies[:])
    testing.expect(t, ok)
    testing.expect_value(t, skipped, 1)
    testing.expect_value(t, b2.Body_GetShapeCount(bodies[0]), i32(1))                // the circle was still made

    none: [0]b2.BodyId
    _, small_ok := PhysicsCreate(world, desc^, none[:])
    testing.expect(t, !small_ok, "bodies_out cannot hold the bodies")
}

@(private="file")
read_back :: proc(bytes: []byte, storage: ^TestDesc) -> bool {
    file, _, opened := serial.FileOpen(bytes)
    if !opened { return false }
    test_desc_init(storage)
    return PhysicsDescRead(file, &storage.desc)
}

// A file that is valid in every way except for one value in the physics chunk
@(private="file")
file_with_one_value :: proc(storage: ^TestDesc, buffer: []byte, change: proc(desc: ^PhysicsDesc)) -> []byte {
    build_level(storage)
    change(&storage.desc)
    return save_desc(storage.desc, buffer)
}

@(test)
test_values_that_would_hurt_a_simulation_are_refused :: proc(t: ^testing.T) {
    storage := new(TestDesc)
    reader_storage := new(TestDesc)
    defer { free(storage); free(reader_storage) }
    buffer := make([]byte, 16384)
    defer delete(buffer)

    testing.expect(t, read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) {}), reader_storage), "the unchanged level reads")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.bodies[1].position.x = math.nan_f32() }), reader_storage), "NaN position")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.bodies[1].linear_velocity.y = math.INF_F32 }), reader_storage), "infinite velocity")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.bodies[1].linear_damping = -1 }), reader_storage), "negative damping")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[1].body = 99 }), reader_storage), "a shape on a body that does not exist")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[2].radius = -0.3 }), reader_storage), "negative radius")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[2].density = math.nan_f32() }), reader_storage), "NaN density")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[4].point_count = 2 }), reader_storage), "a polygon with 2 points")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[0].point_count = 1 }), reader_storage), "a chain with 1 point")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.joints[0].body_b = desc.joints[0].body_a }), reader_storage), "a joint from a body to itself")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.joints[0].body_a = 50 }), reader_storage), "a joint to a body that does not exist")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.joints[0].lower_angle = 2 }), reader_storage), "limits the wrong way round")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.bodies[1].type = b2.BodyType(9) }), reader_storage), "a body type that does not exist")
    testing.expect(t, !read_back(file_with_one_value(storage, buffer, proc(desc: ^PhysicsDesc) { desc.shapes[0].kind = PhysicsShapeKind(77) }), reader_storage), "a shape kind that does not exist")
}

@(test)
test_a_description_that_does_not_fit_the_slices_is_refused :: proc(t: ^testing.T) {
    storage := new(TestDesc)
    defer free(storage)
    build_level(storage)
    buffer := make([]byte, 16384)
    defer delete(buffer)
    file, _, _ := serial.FileOpen(save_desc(storage.desc, buffer))

    small_bodies: [3]PhysicsBodyDesc
    small: PhysicsDesc = {bodies = small_bodies[:], shapes = storage.shapes[:], joints = storage.joints[:]}
    testing.expect(t, !PhysicsDescRead(file, &small), "7 bodies do not fit 3 slots")

    no_chunk_buffer: [64]byte
    writer: serial.Writer
    serial.WriterInit(&writer, no_chunk_buffer[:])
    serial.FileBegin(&writer)
    empty_file, _, _ := serial.FileOpen(serial.FileEnd(&writer))
    testing.expect(t, !PhysicsDescRead(empty_file, &small), "no physics chunk in the file")
}

@(test)
test_garbage_in_the_physics_chunk_never_crashes :: proc(t: ^testing.T) {
    state: u32 = 88172645
    next :: proc(state: ^u32) -> u32 {
        state^ ~= state^ << 13
        state^ ~= state^ >> 17
        state^ ~= state^ << 5
        return state^
    }
    storage := new(TestDesc)
    defer free(storage)
    for _ in 0 ..< 3000 {
        buffer: [600]byte
        writer: serial.Writer
        serial.WriterInit(&writer, buffer[:])
        serial.FileBegin(&writer)
        serial.ChunkBegin(&writer, PHYSICS_TAG(), 1)
        length: int = int(next(&state) % 500)
        for _ in 0 ..< length {
            // plausible small counts first, so the parser gets past the counts into the values
            serial.WriteU8(&writer, u8(next(&state)) if length > 8 else 1)
        }
        serial.ChunkEnd(&writer)
        read_back(serial.FileEnd(&writer), storage)
    }
    testing.expect(t, true, "no crash")
}
