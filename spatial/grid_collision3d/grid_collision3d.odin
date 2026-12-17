// Uniform grid broad phase and simple AABB narrow phase for 3D collisions, without allocations: the 3D counterpart of grid_collision2d.
// Colliders live in a static handle map (stable Handle for each collider), every grid cell holds a fixed capacity list of collider Handles that touch the cell.
// Besides the box queries and the move-and-slide of the 2D one it casts rays through the grid cell by cell (GridMapRaycast).
package grid_collision3d

import "core:math"
import hm "core:container/handle_map"
import gm "../geometry3d"

Handle :: hm.Handle32
HandleNone :Handle: {}

vec3 :: gm.vec3
vec3i :: [3]i32

// Axis aligned bounding box for an object
Collider :: struct {
    handle:   Handle,   // Required by handle map, set on GridMapAdd
    box:      gm.Box,
    ptr:      rawptr,   // Generic way to carry user facing data
    cell_min: vec3i,    // Runtime: grid cells occupied by the collider
    cell_max: vec3i,
}

// Holds Handles of all colliders occupying a grid cell
Slot :: struct($N: uint) {
    handles: [dynamic; N]Handle,
}

// X, Y, Z = cells along each axis, N = Handles per cell, C = colliders count (usable capacity is C - 1)
// Colliders outside of the grid are clamped into the border cells
GridMap :: struct($X: uint, $Y: uint, $Z: uint, $N: uint, $C: uint) {
    position:  vec3,    // World position of the minimum corner
    cell_size: vec3,
    colliders: hm.Static_Handle_Map(C, Collider, Handle),
    slots:     [X * Y * Z]Slot(N),
}

MoveResult :: struct {
    box:   gm.Box,      // Collider box after movement
    hit_x: bool,
    hit_y: bool,
    hit_z: bool,
}

// Set grid placement and remove all colliders
GridMapInit :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), position: vec3, cell_size: vec3) {
    assert(cell_size.x > 0 && cell_size.y > 0 && cell_size.z > 0)
    GridMapClear(grid)
    grid.position = position
    grid.cell_size = cell_size
}

// Remove all colliders, handles become invalid
GridMapClear :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C)) {
    hm.clear(&grid.colliders)
    for i: int = 0; i < len(grid.slots); i += 1 {
        clear(&grid.slots[i].handles)
    }
}

// World box of the whole grid
GridMapBox :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C)) -> gm.Box {
    return {grid.position, grid.position + vec3{f32(X), f32(Y), f32(Z)} * grid.cell_size}
}

// Cell coordinates covered by the box, clamped to the grid. Touching a cell border doesn't count as covering the next cell
GridMapCellRange :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), box: gm.Box) -> (cell_min: vec3i, cell_max: vec3i) {
    low: vec3 = (box.min - grid.position) / grid.cell_size
    high: vec3 = (box.max - grid.position) / grid.cell_size
    counts: vec3i = {i32(X), i32(Y), i32(Z)}
    for axis in 0 ..< 3 {
        cell_min[axis] = i32(math.floor(low[axis]))
        cell_max[axis] = max(i32(math.ceil(high[axis])) - 1, cell_min[axis])
        cell_min[axis] = clamp(cell_min[axis], 0, counts[axis] - 1)
        cell_max[axis] = clamp(cell_max[axis], 0, counts[axis] - 1)
    }
    return
}

// Add collider. Fails when collider or a cell is full, nothing is changed in that case
GridMapAdd :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), box: gm.Box, ptr: rawptr = nil) -> (handle: Handle, ok: bool) {
    collider: Collider = {box = box, ptr = ptr}
    collider.cell_min, collider.cell_max = GridMapCellRange(grid, box)
    if !slotsHaveSpace(grid, collider.cell_min, collider.cell_max, HandleNone) { return }
    handle, ok = hm.add(&grid.colliders, collider)
    if !ok { return }
    slotsInsert(grid, handle, collider.cell_min, collider.cell_max)
    return
}

// Returns false when handle is not valid
GridMapRemove :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle) -> bool {
    collider: ^Collider = hm.get(&grid.colliders, handle) or_return
    slotsRemove(grid, handle, collider.cell_min, collider.cell_max)
    return hm.remove(&grid.colliders, handle)
}

GridMapGet :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle) -> (collider: ^Collider, ok: bool) {
    return hm.get(&grid.colliders, handle)
}

GridMapLen :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C)) -> uint {
    return hm.len(grid.colliders)
}

// Change collider box and update occupied cells. Fails when new cells are full, collider is not changed in that case.
// Use it for teleporting, for moving with collision use GridMapMoveAndSlide
GridMapMove :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle, box: gm.Box) -> bool {
    collider: ^Collider = hm.get(&grid.colliders, handle) or_return
    cell_min, cell_max := GridMapCellRange(grid, box)
    if cell_min == collider.cell_min && cell_max == collider.cell_max {
        collider.box = box
        return true
    }
    // Cells that collider already occupies don't need a free space
    if !slotsHaveSpace(grid, cell_min, cell_max, handle) { return false }
    slotsRemove(grid, handle, collider.cell_min, collider.cell_max)
    slotsInsert(grid, handle, cell_min, cell_max)
    collider.box = box
    collider.cell_min = cell_min
    collider.cell_max = cell_max
    return true
}

// Broad phase. Writes unique Handles of colliders that share cells with the box, doesn't check actual overlap.
// Returns count, extra colliders that don't fit into out are skipped
GridMapQueryBroad :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), box: gm.Box, out: []Handle, ignore: Handle = HandleNone) -> (count: int) {
    cell_min, cell_max := GridMapCellRange(grid, box)
    for z: i32 = cell_min.z; z <= cell_max.z; z += 1 {
        for y: i32 = cell_min.y; y <= cell_max.y; y += 1 {
            for x: i32 = cell_min.x; x <= cell_max.x; x += 1 {
                for handle in grid.slots[cellIndex(grid, {x, y, z})].handles {
                    if handle == ignore { continue }
                    if count >= len(out) { return }
                    if handlesContain(out[:count], handle) { continue }
                    out[count] = handle
                    count += 1
                }
            }
        }
    }
    return
}

// Broad phase followed by narrow phase. Writes Handles of colliders that overlap the box (touching does not count)
GridMapQuery :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), box: gm.Box, out: []Handle, ignore: Handle = HandleNone) -> (count: int) {
    candidates: int = GridMapQueryBroad(grid, box, out, ignore)
    for i: int = 0; i < candidates; i += 1 {
        collider: ^Collider = hm.get(&grid.colliders, out[i]) or_continue
        if !BoxOverlaps(box, collider.box) { continue }
        out[count] = out[i]
        count += 1
    }
    return
}

// The first collider a ray hits within `max_distance` (the cells are walked in order along the ray, the walk stops at the first cell that starts after the best hit). A ray that starts inside a
// collider hits it at 0. The ray must be inside or cross the grid: colliders clamped into the border cells are found only where the ray passes those cells.
// Returns the collider's handle and the hit (distance, point and the face normal, see geometry3d.RaycastBox). `ignore` is skipped.
GridMapRaycast :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), ray: gm.Ray, max_distance: f32 = math.F32_MAX, ignore: Handle = HandleNone) -> (handle: Handle, hit: gm.Hit, ok: bool) {
    start: f32
    world: gm.Box = GridMapBox(grid)
    if !gm.ContainsBoxPoint(world, ray.origin) {
        enter, crosses := gm.RaycastBox(ray, world, max_distance)
        if !crosses { return }
        start = enter.t
    }
    // the first cell: where the ray is at `start` (clamped into the grid: the division can land on the far edge)
    point: vec3 = gm.RayAt(ray, start)
    counts: vec3i = {i32(X), i32(Y), i32(Z)}
    cell: vec3i
    step: vec3i
    next: vec3        // the distance along the ray where it leaves the current cell on each axis
    delta: vec3       // the distance along the ray between two cell borders of an axis
    for axis in 0 ..< 3 {
        local: f32 = (point[axis] - grid.position[axis]) / grid.cell_size[axis]
        cell[axis] = clamp(i32(math.floor(local)), 0, counts[axis] - 1)
        direction: f32 = ray.direction[axis]
        if abs(direction) < gm.EPSILON {
            step[axis], next[axis], delta[axis] = 0, math.F32_MAX, math.F32_MAX
            continue
        }
        step[axis] = 1 if direction > 0 else -1
        border: f32 = grid.position[axis] + f32(cell[axis] + (1 if direction > 0 else 0)) * grid.cell_size[axis]
        next[axis] = start + (border - point[axis]) / direction
        delta[axis] = grid.cell_size[axis] / abs(direction)
    }
    limit: f32 = max_distance
    for {
        leave: f32 = min(next.x, next.y, next.z)
        for candidate in grid.slots[cellIndex(grid, cell)].handles {
            if candidate == ignore { continue }
            collider: ^Collider = hm.get(&grid.colliders, candidate) or_continue
            if h, got := gm.RaycastBox(ray, collider.box, limit); got && (!ok || h.t < hit.t) {
                handle, hit, ok = candidate, h, true
                limit = h.t
            }
        }
        // anything in the cells ahead starts at `leave` or later
        if leave > limit { break }
        axis: int = 0
        if next.y < next[axis] { axis = 1 }
        if next.z < next[axis] { axis = 2 }
        if step[axis] == 0 { break }
        cell[axis] += step[axis]
        if cell[axis] < 0 || cell[axis] >= counts[axis] { break }
        next[axis] += delta[axis]
    }
    return
}

// Move collider by delta and stop on other colliders, axes are resolved separately so collider slides along walls and floors.
// Long movement is split in steps smaller than half a cell to not tunnel through thin colliders.
// buffer holds query results, it limits how many colliders are checked at once
GridMapMoveAndSlide :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle, delta: vec3, buffer: []Handle) -> (result: MoveResult, ok: bool) {
    collider: ^Collider = hm.get(&grid.colliders, handle) or_return
    box: gm.Box = collider.box
    step_limit: f32 = min(grid.cell_size.x, grid.cell_size.y, grid.cell_size.z) * 0.5
    longest: f32 = max(abs(delta.x), abs(delta.y), abs(delta.z))
    steps: int = 1
    if longest > step_limit { steps = int(math.ceil(longest / step_limit)) }
    step: vec3 = delta / f32(steps)
    for _ in 0 ..< steps {
        for axis in 0 ..< 3 {
            if step[axis] == 0 { continue }
            box.min[axis] += step[axis]
            box.max[axis] += step[axis]
            if resolveAxis(grid, &box, handle, step[axis], axis, buffer) {
                switch axis {
                case 0: result.hit_x = true
                case 1: result.hit_y = true
                case 2: result.hit_z = true
                }
            }
        }
    }
    result.box = box
    // Fails when new cells are full, collider stays at the previous position
    ok = GridMapMove(grid, handle, box)
    if !ok { result.box = collider.box }
    return
}

// Narrow phase. Touching faces are not overlapping
BoxOverlaps :: proc(a: gm.Box, b: gm.Box) -> bool {
    return a.min.x < b.max.x && a.max.x > b.min.x && a.min.y < b.max.y && a.max.y > b.min.y && a.min.z < b.max.z && a.max.z > b.min.z
}

// A point on the minimum faces counts as inside, on the maximum faces not
BoxContainsPoint :: proc(box: gm.Box, point: vec3) -> bool {
    return point.x >= box.min.x && point.x < box.max.x && point.y >= box.min.y && point.y < box.max.y && point.z >= box.min.z && point.z < box.max.z
}

// Smallest translation that moves `a` out of `b`
BoxPushOut :: proc(a: gm.Box, b: gm.Box) -> (push: vec3, hit: bool) {
    overlap: vec3
    for axis in 0 ..< 3 { overlap[axis] = min(a.max[axis], b.max[axis]) - max(a.min[axis], b.min[axis]) }
    if overlap.x <= 0 || overlap.y <= 0 || overlap.z <= 0 { return }
    hit = true
    axis: int = 0
    if overlap.y < overlap[axis] { axis = 1 }
    if overlap.z < overlap[axis] { axis = 2 }
    below: bool = a.min[axis] + a.max[axis] < b.min[axis] + b.max[axis]
    push[axis] = -overlap[axis] if below else overlap[axis]
    return
}

@(private)
cellIndex :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), cell: vec3i) -> int {
    return int(cell.x) + int(cell.y) * int(X) + int(cell.z) * int(X) * int(Y)
}

@(private)
handlesContain :: proc(list: []Handle, handle: Handle) -> bool {
    for item in list {
        if item == handle { return true }
    }
    return false
}

// Push the box out of overlapping colliders along one axis, direction is taken from the movement
@(private)
resolveAxis :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), box: ^gm.Box, handle: Handle, step: f32, axis: int, buffer: []Handle) -> (hit: bool) {
    count: int = GridMapQuery(grid, box^, buffer, handle)
    for i: int = 0; i < count; i += 1 {
        other: ^Collider = hm.get(&grid.colliders, buffer[i]) or_continue
        // Previous push could already move the box away
        if !BoxOverlaps(box^, other.box) { continue }
        hit = true
        size: f32 = box.max[axis] - box.min[axis]
        if step > 0 {
            box.min[axis] = other.box.min[axis] - size
            box.max[axis] = other.box.min[axis]
        } else {
            box.min[axis] = other.box.max[axis]
            box.max[axis] = other.box.max[axis] + size
        }
    }
    return
}

// Cells where handle is already stored don't need space
@(private)
slotsHaveSpace :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), cell_min: vec3i, cell_max: vec3i, handle: Handle) -> bool {
    for z: i32 = cell_min.z; z <= cell_max.z; z += 1 {
        for y: i32 = cell_min.y; y <= cell_max.y; y += 1 {
            for x: i32 = cell_min.x; x <= cell_max.x; x += 1 {
                slot: ^Slot(N) = &grid.slots[cellIndex(grid, {x, y, z})]
                if len(slot.handles) < cap(slot.handles) { continue }
                if handle != HandleNone && handlesContain(slot.handles[:], handle) { continue }
                return false
            }
        }
    }
    return true
}

@(private)
slotsInsert :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle, cell_min: vec3i, cell_max: vec3i) {
    for z: i32 = cell_min.z; z <= cell_max.z; z += 1 {
        for y: i32 = cell_min.y; y <= cell_max.y; y += 1 {
            for x: i32 = cell_min.x; x <= cell_max.x; x += 1 {
                append(&grid.slots[cellIndex(grid, {x, y, z})].handles, handle)
            }
        }
    }
}

@(private)
slotsRemove :: proc(grid: ^GridMap($X, $Y, $Z, $N, $C), handle: Handle, cell_min: vec3i, cell_max: vec3i) {
    for z: i32 = cell_min.z; z <= cell_max.z; z += 1 {
        for y: i32 = cell_min.y; y <= cell_max.y; y += 1 {
            for x: i32 = cell_min.x; x <= cell_max.x; x += 1 {
                slot: ^Slot(N) = &grid.slots[cellIndex(grid, {x, y, z})]
                for i: int = 0; i < len(slot.handles); i += 1 {
                    if slot.handles[i] == handle {
                        unordered_remove(&slot.handles, i)
                        break
                    }
                }
            }
        }
    }
}
