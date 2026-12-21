// Port of box3d/shared/overflow_color.c
package box3d_shared

import "core:math"
import b3 "vendor:box3d"

OVERFLOW_PILE_RING_COUNT :: 5
OVERFLOW_PILE_PER_RING :: 5

// One heavy dynamic hub surrounded by enough dynamic neighbors that the degree of the hub in the dynamic contact graph exceeds the dynamic
// color count: the excess contacts land in the overflow color (GRAPH_COLOR_COUNT - 1), a solver path that no other scene reaches.
OverflowColorPileData :: struct {
    ground_shape_id: b3.ShapeId,
    hub_id: b3.BodyId,
    neighbor_count: int,
}

CreateOverflowColorPile :: proc(world_id: b3.WorldId) -> OverflowColorPileData {
    data: OverflowColorPileData
    data.neighbor_count = OVERFLOW_PILE_RING_COUNT * OVERFLOW_PILE_PER_RING

    // Static ground (top surface at y = 0)
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id: b3.BodyId = b3.CreateBody(world_id, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(20, 1, 20)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        data.ground_shape_id = b3.CreateHullShape(ground_id, shape_def, &box.base)
    }

    // Tall, heavy hub. Tall so neighbors can ring around it in multiple vertical layers; heavy so it stays roughly still under uneven inward
    // pressure from the ring.
    hub_half_x: f32 = 0.5
    hub_half_y: f32 = 2.5
    hub_half_z: f32 = 0.5
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, hub_half_y, 0}
        data.hub_id = b3.CreateBody(world_id, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(hub_half_x, hub_half_y, hub_half_z)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 50
        _ = b3.CreateHullShape(data.hub_id, shape_def, &box.base)
    }

    // Neighbors: vertical rings around the hub, each box slightly overlapping the hub so a contact exists on the very first step.
    neighbor_half: f32 = 0.2
    ring_radius: f32 = hub_half_x + neighbor_half - 0.03

    neighbor_box: b3.BoxHull = b3.MakeBoxHull(neighbor_half, neighbor_half, neighbor_half)
    neighbor_shape: b3.ShapeDef = b3.DefaultShapeDef()

    ring_spacing: f32 = 0.5
    base_y: f32 = neighbor_half + 0.05

    for ring in 0 ..< OVERFLOW_PILE_RING_COUNT {
        y: f32 = base_y + ring_spacing * f32(ring)

        // Offset alternate rings by half a slot so neighbors don't sit directly above each other.
        theta_offset: f32 = 0
        if ring & 1 != 0 {
            theta_offset = b3.PI / OVERFLOW_PILE_PER_RING
        }

        for slot in 0 ..< OVERFLOW_PILE_PER_RING {
            theta: f32 = theta_offset + (2 * b3.PI * f32(slot)) / OVERFLOW_PILE_PER_RING

            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.type = .dynamicBody
            body_def.position = {ring_radius * math.cos(theta), y, ring_radius * math.sin(theta)}
            body_id: b3.BodyId = b3.CreateBody(world_id, body_def)

            _ = b3.CreateHullShape(body_id, neighbor_shape, &neighbor_box.base)
        }
    }

    return data
}
