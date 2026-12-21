// Port of box3d/samples/sample_determinism.cpp
package box3d_sample_determinism

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_determinism :: proc "contextless" () {
    b3o.RegisterSample({category = "Determinism", name = "Falling Ragdolls", create = falling_ragdolls_create, render = falling_ragdolls_render, destroy = falling_ragdolls_destroy})
    b3o.RegisterSample({category = "Determinism", name = "Wave Pile", create = wave_pile_create, render = wave_pile_render, destroy = wave_pile_destroy})
    b3o.RegisterSample({category = "Determinism", name = "Query Spawn", create = query_spawn_create, render = query_spawn_render, destroy = query_spawn_destroy})
    b3o.RegisterSample({category = "Determinism", name = "Mesh Drop", create = mesh_drop_create, render = mesh_drop_render, destroy = mesh_drop_destroy})
}

// The sleep step and hash are printed to the console by the C++ samples when they are known; here the text line shows them (not ported: printf).

// ------------------------------------------------------------------------------------------------
// Falling Ragdolls
// ------------------------------------------------------------------------------------------------

@(private = "file") ragdolls_data: shared.FallingRagdollData
@(private = "file") ragdolls_done: bool

falling_ragdolls_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 40, b3.Pos_zero)
    }

    shared.CreateFallingRagdolls(&ragdolls_data, ctx.world)
    ragdolls_done = false
}

falling_ragdolls_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyFallingRagdolls(&ragdolls_data)
}

// Code after Sample::Step() of the C++
falling_ragdolls_render :: proc(ctx: ^b3o.SampleContext) {
    // the C++ tests pause == false || singleStep > 0 after the base step; did_step says the same (the single step is used up by then)
    if !ragdolls_done && ctx.did_step {
        ragdolls_done = shared.UpdateFallingRagdolls(ctx.world, &ragdolls_data)
    }
    if ragdolls_done {
        b3o.DrawTextLine(ctx, "sleep step = %d, hash = 0x%08X", ragdolls_data.sleepStep, ragdolls_data.hash)
    }
}

// ------------------------------------------------------------------------------------------------
// Wave Pile
// ------------------------------------------------------------------------------------------------

@(private = "file") wave_pile_data: shared.WavePileData
@(private = "file") wave_pile_done: bool

wave_pile_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 25, b3.Pos_zero)
    }

    wave_pile_data = shared.CreateWavePile(ctx.world)
    wave_pile_done = false
}

wave_pile_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyWavePile(&wave_pile_data)
}

wave_pile_render :: proc(ctx: ^b3o.SampleContext) {
    if !wave_pile_done {
        // Only advance the scenario on real steps, else pausing would skew the step count
        if ctx.did_step {
            wave_pile_done = shared.UpdateWavePile(ctx.world, &wave_pile_data)
        }
    }
    if wave_pile_done {
        b3o.DrawTextLine(ctx, "sleep step = %d, hash = 0x%08X", wave_pile_data.sleepStep, wave_pile_data.hash)
    }
}

// ------------------------------------------------------------------------------------------------
// Query Spawn
// ------------------------------------------------------------------------------------------------

@(private = "file") query_data: shared.QuerySpawnData
@(private = "file") query_frame_count: i32
@(private = "file") query_done: bool

query_spawn_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 30, b3.Pos_zero)
    }

    query_data = shared.CreateQuerySpawn(ctx.world)
    query_frame_count = 0
    query_done = false
}

query_spawn_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyQuerySpawn(&query_data)
}

query_spawn_render :: proc(ctx: ^b3o.SampleContext) {
    if !query_done {
        // Advance every 10th step so each query lingers on screen. This diverges from the unit test cadence, so the hashes differ from
        // the pinned constants.
        if ctx.did_step {
            query_frame_count += 1
            if query_frame_count % 10 == 1 {
                query_done = shared.UpdateQuerySpawn(ctx.world, &query_data)
            }
        }

        b3o.DrawTextLine(ctx, "spawned = %d of %d, query hits = %d", query_data.spawnCount, shared.QUERY_SPAWN_COUNT, query_data.queryHitCount)
        b3o.DrawTextLine(ctx, "ray = yellow, overlap box = magenta, sphere cast = cyan, spawn = white")
    } else {
        b3o.DrawTextLine(ctx, "sleep step = %d, hash = 0x%08X", query_data.sleepStep, query_data.hash)
        b3o.DrawTextLine(ctx, "query hits = %d, query hash = 0x%08X", query_data.queryHitCount, query_data.queryHash)
    }

    // Sample::Render() of the base is the host's: the drawing of the query follows it
    if query_data.spawnCount == 0 {
        return
    }

    // Ray with hit point and normal, red end point on a miss
    b3o.DrawLine(query_data.rayOrigin, query_data.rayPoint, b3o.MakeColor(.Yellow))
    b3o.DrawPoint(query_data.rayOrigin, 5, b3o.MakeColor(.Yellow))
    if query_data.rayDidHit {
        b3o.DrawPoint(query_data.rayPoint, 8, b3o.MakeColor(.Green))
        b3o.DrawLine(query_data.rayPoint, b3.OffsetPos(query_data.rayPoint, query_data.rayNormal), b3o.MakeColor(.Green))
    } else {
        b3o.DrawPoint(query_data.rayPoint, 5, b3o.MakeColor(.Red))
    }

    b3o.DrawBounds(query_data.overlapBounds, 0, b3o.MakeColor(.Magenta))

    // Swept sphere stopped at its cast fraction, gray when it reached full length
    cast_center: b3.Pos = b3.OffsetPos(query_data.rayOrigin, query_data.castFraction * query_data.rayTranslation)
    cast_sphere: b3.Sphere = {b3.Vec3_zero, shared.QUERY_SPAWN_CAST_RADIUS}
    cast_color: b3o.Vec4 = b3o.MakeColor(.Cyan) if query_data.castFraction < 1 else b3o.MakeColor(.Gray)
    b3o.DrawWireSphere({cast_center, b3.Quat_identity}, cast_sphere, 24, cast_color)

    b3o.DrawCross(query_data.lastSpawnPosition, 0.5, b3o.MakeColor(.White))
}

// ------------------------------------------------------------------------------------------------
// Mesh Drop
// ------------------------------------------------------------------------------------------------

@(private = "file") mesh_data: shared.StabilityMeshDropData
@(private = "file") mesh_done: bool

mesh_drop_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 20, b3.Pos_zero)
        ctx.debug_draw.forceScale = 0.1
    }

    mesh_data = shared.CreateStabilityMeshDrop(ctx.world, b3.Pos_zero)
    mesh_done = false
}

mesh_drop_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyStabilityMeshDrop(&mesh_data)
    // the scale of the force arrows belongs to this sample only
    ctx.debug_draw.forceScale = 1
}

mesh_drop_render :: proc(ctx: ^b3o.SampleContext) {
    if !mesh_done {
        if ctx.did_step {
            mesh_done = shared.UpdateStabilityMeshDrop(ctx.world, &mesh_data)
        }
    }
    if mesh_done {
        b3o.DrawTextLine(ctx, "sleep step = %d, hash = 0x%08X", mesh_data.sleepStep, mesh_data.hash)
    }
}
