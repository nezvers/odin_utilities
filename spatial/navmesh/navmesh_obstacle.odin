package navmesh

import geo "../geometry3d"

// Godot's NavigationObstacle3D with `affect_navigation_mesh`: a polygon with a height that the baker cuts out of the floor (grown by the agent radius, or cut as it
// is with `carve`), that can be placed, moved and taken away while the game runs. An `ObstacleSet` keeps the obstacles in the caller's storage and says which box
// every change touched; the game gives that box to `NavMeshRebakeTiles` or `RebakeJobAdd`, which bake only the tiles under it, with `ObstacleObstructions` as
// their obstructions. (Avoidance obstacles, the walls that agents steer round without any rebake, are `AvoidWall`s: this is for the mesh itself.)

ObstacleId :: struct {
    index:      i32,
    generation: u32, // an id of a removed obstacle never matches the next one in its slot
}

ObstacleItem :: struct {
    used:       bool,
    generation: u32,
    count:      int,
    elevation:  f32,
    height:     f32,
    carve:      bool,
    box:        geo.Box,
}

ObstacleSet :: struct {
    items:       []ObstacleItem,
    points:      []vec3, // `max_corners` per obstacle
    max_corners: int,
}

ObstacleSetMake :: proc(max_obstacles: int, max_corners: int = 16, allocator := context.allocator) -> ObstacleSet {
    return ObstacleSet{items = make([]ObstacleItem, max_obstacles, allocator), points = make([]vec3, max_obstacles * max_corners, allocator), max_corners = max_corners}
}

ObstacleSetFree :: proc(set: ObstacleSet, allocator := context.allocator) {
    delete(set.items, allocator)
    delete(set.points, allocator)
}

obstacleOf :: proc(set: ^ObstacleSet, id: ObstacleId) -> ^ObstacleItem {
    if id.index < 0 || int(id.index) >= len(set.items) {
        return nil
    }
    item: ^ObstacleItem = &set.items[id.index]
    if !item.used || item.generation != id.generation {
        return nil
    }
    return item
}

obstacleBox :: proc(set: ^ObstacleSet, index: int) -> geo.Box {
    item: ObstacleItem = set.items[index]
    box: geo.Box = {{max(f32), item.elevation, max(f32)}, {min(f32), item.elevation + item.height, min(f32)}}
    for p in set.points[index * set.max_corners:][:item.count] {
        box.min.x, box.min.z = min(box.min.x, p.x), min(box.min.z, p.z)
        box.max.x, box.max.z = max(box.max.x, p.x), max(box.max.z, p.z)
    }
    return box
}

boxUnion :: proc(a, b: geo.Box) -> geo.Box {
    return {{min(a.min.x, b.min.x), min(a.min.y, b.min.y), min(a.min.z, b.min.z)}, {max(a.max.x, b.max.x), max(a.max.y, b.max.y), max(a.max.z, b.max.z)}}
}

// Put an obstacle down. `changed` is the box to rebake. False when the set is full or the outline has too few or too many corners.
ObstacleAdd :: proc(set: ^ObstacleSet, outline: []vec3, elevation, height: f32, carve: bool = false) -> (id: ObstacleId, changed: geo.Box, ok: bool) {
    if len(outline) < 3 || len(outline) > set.max_corners {
        return {}, {}, false
    }
    for i in 0 ..< len(set.items) {
        if set.items[i].used {
            continue
        }
        item: ^ObstacleItem = &set.items[i]
        item.used = true
        item.count, item.elevation, item.height, item.carve = len(outline), elevation, height, carve
        copy(set.points[i * set.max_corners:], outline)
        item.box = obstacleBox(set, i)
        return ObstacleId{index = i32(i), generation = item.generation}, item.box, true
    }
    return {}, {}, false
}

// Take it away; the box is where the floor comes back
ObstacleRemove :: proc(set: ^ObstacleSet, id: ObstacleId) -> (changed: geo.Box, ok: bool) {
    item: ^ObstacleItem = obstacleOf(set, id)
    if item == nil {
        return {}, false
    }
    changed = item.box
    item.used = false
    item.generation += 1
    return changed, true
}

// Replace the outline (an obstacle that was moved or turned): the changed box holds the old place and the new one, both need a rebake
ObstacleSetOutline :: proc(set: ^ObstacleSet, id: ObstacleId, outline: []vec3) -> (changed: geo.Box, ok: bool) {
    item: ^ObstacleItem = obstacleOf(set, id)
    if item == nil || len(outline) < 3 || len(outline) > set.max_corners {
        return {}, false
    }
    old: geo.Box = item.box
    item.count = len(outline)
    copy(set.points[int(id.index) * set.max_corners:], outline)
    item.box = obstacleBox(set, int(id.index))
    return boxUnion(old, item.box), true
}

// Move by `delta` (the outline keeps its shape)
ObstacleMove :: proc(set: ^ObstacleSet, id: ObstacleId, delta: vec3) -> (changed: geo.Box, ok: bool) {
    item: ^ObstacleItem = obstacleOf(set, id)
    if item == nil {
        return {}, false
    }
    old: geo.Box = item.box
    base: int = int(id.index) * set.max_corners
    for i in 0 ..< item.count {
        set.points[base + i] += delta
    }
    item.elevation += delta.y
    item.box = obstacleBox(set, int(id.index))
    return boxUnion(old, item.box), true
}

// The obstacles as the baker's obstructions (their outlines are slices of the set: valid until the next change). Gives how many; `out` too small stops early.
ObstacleObstructions :: proc(set: ^ObstacleSet, out: []Obstruction) -> int {
    n: int = 0
    for i in 0 ..< len(set.items) {
        if !set.items[i].used {
            continue
        }
        if n >= len(out) {
            break
        }
        item: ObstacleItem = set.items[i]
        out[n] = Obstruction{outline = set.points[i * set.max_corners:][:item.count], elevation = item.elevation, height = item.height, carve = item.carve}
        n += 1
    }
    return n
}
