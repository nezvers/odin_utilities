package terrain_lod

// The culling hook of `Select` for a perspective camera: a chunk is kept when its box (the world rectangle, the ground's heights over it) meets the view frustum. Pass `ViewVisible` as the
// `visible` proc and a pointer to a `View` as `user`; the same `range` as `Params.range` gives the heights.

import geo "../geometry3d"

View :: struct {
    frustum:    geo.Frustum,
    range:      proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32),
    range_user: rawptr,
    pad:        f32,                  // how far above the ground things stand (trees, buildings) so they are not cut at the top of the box
}

ViewVisible :: proc(user: rawptr, low, high: [2]f32) -> bool {
    view: ^View = cast(^View)user
    lowest, highest: f32 = 0, 0
    if view.range != nil { lowest, highest = view.range(view.range_user, low, high) }
    return geo.OverlapsFrustumBox(view.frustum, {{low.x, lowest, low.y}, {high.x, highest + view.pad, high.y}})
}
