#+build !js
package box2d_odin

import b2 "vendor:box2d"
import "core:sync"
import "core:testing"

// --- Tests ---

@(test)
test_compute_energy :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    world_def: b2.WorldDef = b2.DefaultWorldDef()
    world_def.gravity = {0, -10}
    world: b2.WorldId = b2.CreateWorld(world_def)
    defer b2.DestroyWorld(world)

    // a unit box of density 2 weighs 2 kg, held 5 m high and moving at 3 m/s
    body: b2.BodyId = CreateDynamicPolygon(world, {0, 5}, b2.MakeBox(0.5, 0.5), 2)
    b2.Body_SetLinearVelocity(body, {3, 0})
    linear, angular, potential := ComputeEnergy(world, []b2.BodyId{body})
    testing.expect(t, abs(linear - 9) < 1e-3, "1/2 * 2 * 3^2")
    testing.expect(t, abs(angular) < 1e-6)
    testing.expect(t, abs(potential - 100) < 1e-3, "2 kg * 10 * 5 m")

    b2.Body_SetAngularVelocity(body, 2)
    _, spinning, _ := ComputeEnergy(world, []b2.BodyId{body})
    testing.expect(t, spinning > 0, "a spinning body has rotational energy")

    none_l, none_a, none_p := ComputeEnergy(world, nil)
    testing.expect(t, none_l == 0 && none_a == 0 && none_p == 0)

    tracker: EnergyTracker
    EnergyStart(&tracker, world, []b2.BodyId{body})
    testing.expect(t, tracker.start > 100)
    testing.expect_value(t, tracker.peak, tracker.start)
}
