// Port of the WheelStack sample of box3d/samples/sample_issues.cpp (the vertex data is in issues_wheel_data.odin)
package box3d_sample_issues

import b3 "vendor:box3d"
import b3o "../.."

WHEEL_HULL_COUNT :: 37
WHEEL_COUNT :: 30

@(private = "file") wheel_hulls: [WHEEL_HULL_COUNT]^b3.HullData

// 30 metal_wheel1 props (37-piece convex decompositions) stacked. Body-pair contact merging lets them settle and sleep instead of wobbling.
wheel_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 12, 5, {0, 0.85, 0})
    }

    b3o.AddGroundBox(ctx, 10)

    N :: 512
    buffer: [N]b3.Vec3
    buffer_count: int = 0
    for h in 0 ..< WHEEL_HULL_COUNT {
        span: WheelHullSpan = metal_wheel1_hulls[h]
        wheel_hulls[h] = b3.CreateHull(raw_data(metal_wheel1_verts[span.offset:]), i32(span.count), i32(span.count))

        points: [^]b3.Vec3 = cast([^]b3.Vec3)b3.GetHullPoints(wheel_hulls[h]).?
        for j in 0 ..< int(wheel_hulls[h].vertexCount) {
            if buffer_count >= N {
                break
            }
            buffer[buffer_count] = points[j]
            buffer_count += 1
        }
    }

    // Create a single hull that wraps the input hulls.
    wheel_hull: ^b3.HullData = b3.CreateHull(raw_data(buffer[:]), i32(buffer_count), i32(buffer_count))

    height: f32 = 0.171
    spacing: f32 = height + 0.006
    start_y: f32 = 0.5 * height + 0.004

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.6

    for i in 0 ..< WHEEL_COUNT {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.name = "wheel"
        body_def.position = {0, start_y + f32(i) * spacing, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        // Using a single hull improves the simulation (one hull shape per piece is the commented out alternative in the C++ file).
        _ = b3.CreateHullShape(body_id, shape_def, wheel_hull)
    }

    b3.DestroyHull(wheel_hull)

    b3.World_SetContactTuning(ctx.world, 240, 10, 3)
}

wheel_stack_destroy :: proc(ctx: ^b3o.SampleContext) {
    for h in 0 ..< WHEEL_HULL_COUNT {
        b3.DestroyHull(wheel_hulls[h])
        wheel_hulls[h] = nil
    }
}

wheel_stack_render :: proc(ctx: ^b3o.SampleContext) {
    p: b3.Profile = b3.World_GetProfile(ctx.world)
    substep_rate: f32 = ctx.hertz * f32(ctx.sub_steps)

    b3o.DrawTextLine(ctx, "wheels %d, hull pieces/wheel %d (%d total shapes)", WHEEL_COUNT, WHEEL_HULL_COUNT, WHEEL_COUNT * WHEEL_HULL_COUNT)
    b3o.DrawTextLine(ctx, "step %.0f hz, sub-steps %d -> substep rate %.0f hz", ctx.hertz, ctx.sub_steps, substep_rate)
    b3o.DrawTextLine(ctx, "eff contact hz = min(240, %.0f) = %.0f", 0.125 * substep_rate, min(f32(240), 0.125 * substep_rate))
    b3o.DrawTextLine(ctx, "step %.3f ms | collide %.3f ms (%.0f%%) | solve %.3f ms (%.0f%%)", p.step, p.collide,
                     100 * p.collide / p.step if p.step > 0 else 0, p.solve, 100 * p.solve / p.step if p.step > 0 else 0)
}
