package heightmap

// Where water runs: every sample drains to a neighbour, and the catchment of a sample is its own cell plus everything that drains through it. Rivers are the samples whose catchment is big.
// A game reads it for fords, swimming, mills, boats; a generator paints it. The drainage is found by priority flood (Barnes): starting from the outlets (the border of the map and every
// sample at or below `outlet`, the sea) the lowest known sample is taken first and its undiscovered neighbours drain into it, so every sample reaches an outlet: a hollow fills up to its
// lowest rim and its water leaves over it, which is what a lake does, and rivers do not stop in the small pits that noise is full of.

import "core:math"

// The scratch `HeightmapFlow` needs: (ints, floats), one float and two ints per sample (a heap and the order the samples were reached in)
HeightmapFlowScratch :: proc(map_: ^Heightmap) -> (ints, floats: int) {
    return 2 * map_.width * map_.depth, map_.width * map_.depth
}

// The catchment of every sample in `flow` (in the map's area units: a sample alone is cell * cell) and the sample each one drains to in `drain` (an index into `heights`, -1 for an outlet).
// `outlet`: samples at or below this height are outlets too (pass the sea level; the default has only the border). No sort and no recursion.
HeightmapFlow :: proc(map_: ^Heightmap, flow: []f32, drain: []i32, scratch_ints: []i32, scratch_floats: []f32, outlet: f32 = -math.F32_MAX) {
    count: int = map_.width * map_.depth
    assert(len(flow) >= count && len(drain) >= count && len(scratch_ints) >= 2 * count && len(scratch_floats) >= count)
    heap: []i32 = scratch_ints[:count]
    order: []i32 = scratch_ints[count:2 * count]
    filled: []f32 = scratch_floats[:count]          // the height a sample holds water up to: its own, or the rim of the hollow it is in
    area: f32 = map_.cell * map_.cell
    for i in 0 ..< count {
        flow[i] = area
        drain[i] = -1
        filled[i] = math.F32_MAX
    }
    heap_size, reached: int
    for iz in 0 ..< map_.depth {
        for ix in 0 ..< map_.width {
            i: int = iz * map_.width + ix
            if ix == 0 || iz == 0 || ix == map_.width - 1 || iz == map_.depth - 1 || map_.heights[i] <= outlet {
                filled[i] = map_.heights[i]
                heapPush(heap, &heap_size, filled, i32(i))
            }
        }
    }
    for heap_size > 0 {
        here: int = int(heapPop(heap, &heap_size, filled))
        order[reached] = i32(here)
        reached += 1
        hx, hz: int = here % map_.width, here / map_.width
        for dz in -1 ..= 1 {
            for dx in -1 ..= 1 {
                nx, nz: int = hx + dx, hz + dz
                if (dx == 0 && dz == 0) || nx < 0 || nz < 0 || nx >= map_.width || nz >= map_.depth { continue }
                there: int = nz * map_.width + nx
                if filled[there] != math.F32_MAX { continue }
                filled[there] = max(map_.heights[there], filled[here])
                drain[there] = i32(here)
                heapPush(heap, &heap_size, filled, i32(there))
            }
        }
    }
    // the last reached drains into an earlier one: from the end, each sample's water is complete before it is passed on
    for k := reached - 1; k >= 0; k -= 1 {
        i: int = int(order[k])
        if d := drain[i]; d >= 0 { flow[d] += flow[i] }
    }
}

@(private = "file")
heapPush :: proc(heap: []i32, size: ^int, key: []f32, item: i32) {
    i: int = size^
    heap[i] = item
    size^ += 1
    for i > 0 {
        parent: int = (i - 1) / 2
        if key[heap[parent]] <= key[heap[i]] { break }
        heap[parent], heap[i] = heap[i], heap[parent]
        i = parent
    }
}

@(private = "file")
heapPop :: proc(heap: []i32, size: ^int, key: []f32) -> i32 {
    top: i32 = heap[0]
    size^ -= 1
    heap[0] = heap[size^]
    i: int
    for {
        left, right: int = 2 * i + 1, 2 * i + 2
        smallest: int = i
        if left < size^ && key[heap[left]] < key[heap[smallest]] { smallest = left }
        if right < size^ && key[heap[right]] < key[heap[smallest]] { smallest = right }
        if smallest == i { break }
        heap[smallest], heap[i] = heap[i], heap[smallest]
        i = smallest
    }
    return top
}

// The catchment at a world point (the nearest sample), 0 outside the map
HeightmapFlowAt :: proc(map_: ^Heightmap, flow: []f32, x, z: f32) -> f32 {
    gx: f32 = (x - map_.origin.x) / map_.cell
    gz: f32 = (z - map_.origin.y) / map_.cell
    if gx < -0.5 || gz < -0.5 || gx > f32(map_.width - 1) + 0.5 || gz > f32(map_.depth - 1) + 0.5 { return 0 }
    ix: int = clamp(int(math.round(gx)), 0, map_.width - 1)
    iz: int = clamp(int(math.round(gz)), 0, map_.depth - 1)
    return flow[iz * map_.width + ix]
}

// The way the water runs at a world point as a unit vector on the ground plane (x, z), zero at an outlet: for a current that pushes a swimmer or a boat
HeightmapFlowDirection :: proc(map_: ^Heightmap, drain: []i32, x, z: f32) -> [2]f32 {
    gx: f32 = (x - map_.origin.x) / map_.cell
    gz: f32 = (z - map_.origin.y) / map_.cell
    ix: int = clamp(int(math.round(gx)), 0, map_.width - 1)
    iz: int = clamp(int(math.round(gz)), 0, map_.depth - 1)
    to: int = int(drain[iz * map_.width + ix])
    if to < 0 { return {} }
    dx: f32 = f32(to % map_.width - ix)
    dz: f32 = f32(to / map_.width - iz)
    length: f32 = math.sqrt(dx * dx + dz * dz)
    return {dx / length, dz / length}
}

// Follows the drains from a world point downstream and writes every `every`th sample's x and z to `out`, until an outlet or until `out` is full: returns how many. A start for an artist
// to move the points of a river from, not a river (the path of the water is rough: pass a bigger `every` for fewer points).
HeightmapFlowTrace :: proc(map_: ^Heightmap, drain: []i32, x, z: f32, out: [][2]f32, every: int = 4) -> (count: int) {
    gx: f32 = (x - map_.origin.x) / map_.cell
    gz: f32 = (z - map_.origin.y) / map_.cell
    at: int = clamp(int(math.round(gz)), 0, map_.depth - 1) * map_.width + clamp(int(math.round(gx)), 0, map_.width - 1)
    steps: int
    for count < len(out) {
        if steps % max(every, 1) == 0 || drain[at] < 0 {
            out[count] = {map_.origin.x + f32(at % map_.width) * map_.cell, map_.origin.y + f32(at / map_.width) * map_.cell}
            count += 1
        }
        if drain[at] < 0 { break }
        at = int(drain[at])
        steps += 1
    }
    return
}
