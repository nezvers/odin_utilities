package navmesh

import "core:mem"

// Splitting the walkable spans into regions that become simple polygons (Recast's RecastRegion.cpp): the distance field, the watershed flood, the monotone
// sweep and the layer sweep, and the merge and filter pass they share. Godot's `sample_partition_type` picks between WATERSHED, MONOTONE and LAYERS.

BORDER_REG :: u16(0x8000)

PartitionType :: enum {
    WATERSHED, // best regions, slowest, needs the distance field
    MONOTONE,  // fast, long thin regions
    LAYERS,    // for tiles with several floors: regions that never overlap in height
}

LevelEntry :: struct {
    x, z, index: int,
}

Region :: struct {
    span_count:         int,
    id:                 u16,
    area_type:          u8,
    remap:              bool,
    visited:            bool,
    overlap:            bool,
    connects_to_border: bool,
    ymin, ymax:         u16,
    connections:        [dynamic]int,
    floors:             [dynamic]int,
}

// append that notes a full scratch allocator instead of dropping the value silently
push :: proc(array: ^[dynamic]$T, value: T, failed: ^bool) {
    if _, err := append(array, value); err != nil {
        failed^ = true
    }
}

// the distance of every span to the nearest span of another area or an unconnected border, in half cells (2 per side, 3 per diagonal)
distanceField :: proc(chf: ^CompactHeightfield, src: []u16) -> u16 {
    w: int = chf.width
    h: int = chf.height
    for i in 0 ..< chf.span_count {
        src[i] = 0xffff
    }
    for z in 0 ..< h {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                area: u8 = chf.areas[i]
                connected: int = 0
                for dir in 0 ..< 4 {
                    if getCon(span, dir) != NOT_CONNECTED && area == chf.areas[neighbourSpan(chf, x, z, dir, span)] {
                        connected += 1
                    }
                }
                if connected != 4 {
                    src[i] = 0
                }
            }
        }
    }
    for sweep in 0 ..< 2 {
        forward: bool = sweep == 0
        pairs: [2][2]int = forward ? [2][2]int{{0, 3}, {3, 2}} : [2][2]int{{2, 1}, {1, 0}}
        for step in 0 ..< w * h {
            cell_index: int = forward ? step : w * h - 1 - step
            x: int = cell_index % w
            z: int = cell_index / w
            cell: CompactCell = chf.cells[cell_index]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                for pair in pairs {
                    if getCon(span, pair[0]) == NOT_CONNECTED {
                        continue
                    }
                    ax: int = x + dirX(pair[0])
                    az: int = z + dirZ(pair[0])
                    a: int = neighbourSpan(chf, x, z, pair[0], span)
                    if int(src[a]) + 2 < int(src[i]) {
                        src[i] = src[a] + 2
                    }
                    a_span: CompactSpan = chf.spans[a]
                    if getCon(a_span, pair[1]) != NOT_CONNECTED {
                        b: int = neighbourSpan(chf, ax, az, pair[1], a_span)
                        if int(src[b]) + 3 < int(src[i]) {
                            src[i] = src[b] + 3
                        }
                    }
                }
            }
        }
    }
    max_dist: u16 = 0
    for i in 0 ..< chf.span_count {
        max_dist = max(max_dist, src[i])
    }
    return max_dist
}

// A 3x3 blur of the distance field, so the watershed does not start a region at every bump
boxBlur :: proc(chf: ^CompactHeightfield, threshold: int, src, dst: []u16) {
    w: int = chf.width
    thr: int = threshold * 2
    for z in 0 ..< chf.height {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                centre: int = int(src[i])
                if centre <= thr {
                    dst[i] = src[i]
                    continue
                }
                total: int = centre
                for dir in 0 ..< 4 {
                    if getCon(span, dir) == NOT_CONNECTED {
                        total += centre * 2
                        continue
                    }
                    ax: int = x + dirX(dir)
                    az: int = z + dirZ(dir)
                    a: int = neighbourSpan(chf, x, z, dir, span)
                    total += int(src[a])
                    a_span: CompactSpan = chf.spans[a]
                    dir2: int = (dir + 1) & 3
                    if getCon(a_span, dir2) != NOT_CONNECTED {
                        total += int(src[neighbourSpan(chf, ax, az, dir2, a_span)])
                    } else {
                        total += centre
                    }
                }
                dst[i] = u16((total + 5) / 9)
            }
        }
    }
}

// Grow a new region from one span over spans at least `level - 2` from the border; a span that touches another region is left to it
floodRegion :: proc(chf: ^CompactHeightfield, x, z, index: int, level, region: u16, src_reg, src_dist: []u16, stack: ^[dynamic]LevelEntry, failed: ^bool) -> bool {
    area: u8 = chf.areas[index]
    clear(stack)
    push(stack, LevelEntry{x, z, index}, failed)
    src_reg[index] = region
    src_dist[index] = 0
    lev: u16 = level >= 2 ? level - 2 : 0
    count: int = 0
    for len(stack) > 0 {
        back: LevelEntry = pop(stack)
        span: CompactSpan = chf.spans[back.index]
        other: u16 = 0
        for dir in 0 ..< 4 {
            if getCon(span, dir) == NOT_CONNECTED {
                continue
            }
            ax: int = back.x + dirX(dir)
            az: int = back.z + dirZ(dir)
            a: int = neighbourSpan(chf, back.x, back.z, dir, span)
            if chf.areas[a] != area {
                continue
            }
            nr: u16 = src_reg[a]
            if nr & BORDER_REG != 0 {
                continue
            }
            if nr != 0 && nr != region {
                other = nr
                break
            }
            a_span: CompactSpan = chf.spans[a]
            dir2: int = (dir + 1) & 3
            if getCon(a_span, dir2) != NOT_CONNECTED {
                a2: int = neighbourSpan(chf, ax, az, dir2, a_span)
                if chf.areas[a2] != area {
                    continue
                }
                nr2: u16 = src_reg[a2]
                if nr2 != 0 && nr2 != region {
                    other = nr2
                    break
                }
            }
        }
        if other != 0 {
            src_reg[back.index] = 0
            continue
        }
        count += 1
        for dir in 0 ..< 4 {
            if getCon(span, dir) == NOT_CONNECTED {
                continue
            }
            a: int = neighbourSpan(chf, back.x, back.z, dir, span)
            if chf.areas[a] != area {
                continue
            }
            if chf.dist[a] >= lev && src_reg[a] == 0 {
                src_reg[a] = region
                src_dist[a] = 0
                push(stack, LevelEntry{back.x + dirX(dir), back.z + dirZ(dir), a}, failed)
            }
        }
    }
    return count > 0
}

DirtyEntry :: struct {
    index:     int,
    region:    u16,
    distance2: u16,
}

// Let the regions grow into the spans next to them, a few steps at a time (`max_iter`), so they meet halfway
expandRegions :: proc(chf: ^CompactHeightfield, max_iter: int, level: u16, src_reg, src_dist: []u16, stack: ^[dynamic]LevelEntry, fill_stack: bool, dirty: ^[dynamic]DirtyEntry, failed: ^bool) {
    w: int = chf.width
    if fill_stack {
        clear(stack)
        for z in 0 ..< chf.height {
            for x in 0 ..< w {
                cell: CompactCell = chf.cells[x + z * w]
                for i in int(cell.index) ..< int(cell.index + cell.count) {
                    if chf.dist[i] >= level && src_reg[i] == 0 && chf.areas[i] != AREA_NULL {
                        push(stack, LevelEntry{x, z, i}, failed)
                    }
                }
            }
        }
    } else {
        for j in 0 ..< len(stack) {
            if src_reg[stack[j].index] != 0 {
                stack[j].index = -1
            }
        }
    }
    iteration: int = 0
    for len(stack) > 0 {
        fails: int = 0
        clear(dirty)
        for j in 0 ..< len(stack) {
            x: int = stack[j].x
            z: int = stack[j].z
            i: int = stack[j].index
            if i < 0 {
                fails += 1
                continue
            }
            r: u16 = src_reg[i]
            d2: u16 = 0xffff
            area: u8 = chf.areas[i]
            span: CompactSpan = chf.spans[i]
            for dir in 0 ..< 4 {
                if getCon(span, dir) == NOT_CONNECTED {
                    continue
                }
                a: int = neighbourSpan(chf, x, z, dir, span)
                if chf.areas[a] != area {
                    continue
                }
                if src_reg[a] > 0 && src_reg[a] & BORDER_REG == 0 {
                    if int(src_dist[a]) + 2 < int(d2) {
                        r = src_reg[a]
                        d2 = src_dist[a] + 2
                    }
                }
            }
            if r != 0 {
                stack[j].index = -1
                push(dirty, DirtyEntry{i, r, d2}, failed)
            } else {
                fails += 1
            }
        }
        for d in dirty {
            src_reg[d.index] = d.region
            src_dist[d.index] = d.distance2
        }
        if fails == len(stack) {
            break
        }
        if level > 0 {
            iteration += 1
            if iteration >= max_iter {
                break
            }
        }
    }
}

NB_STACKS :: 8

sortCellsByLevel :: proc(start_level: u16, chf: ^CompactHeightfield, src_reg: []u16, stacks: ^[NB_STACKS][dynamic]LevelEntry, failed: ^bool) {
    w: int = chf.width
    start: int = int(start_level) >> 1
    for j in 0 ..< NB_STACKS {
        clear(&stacks[j])
    }
    for z in 0 ..< chf.height {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if chf.areas[i] == AREA_NULL || src_reg[i] != 0 {
                    continue
                }
                level: int = int(chf.dist[i]) >> 1
                id: int = start - level
                if id >= NB_STACKS {
                    continue
                }
                if id < 0 {
                    id = 0
                }
                push(&stacks[id], LevelEntry{x, z, i}, failed)
            }
        }
    }
}

appendStack :: proc(source: [dynamic]LevelEntry, destination: ^[dynamic]LevelEntry, src_reg: []u16, failed: ^bool) {
    for entry in source {
        if entry.index < 0 || src_reg[entry.index] != 0 {
            continue
        }
        push(destination, entry, failed)
    }
}

paintRect :: proc(chf: ^CompactHeightfield, min_x, max_x, min_z, max_z: int, id: u16, src_reg: []u16) {
    for z in min_z ..< max_z {
        for x in min_x ..< max_x {
            cell: CompactCell = chf.cells[x + z * chf.width]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if chf.areas[i] != AREA_NULL {
                    src_reg[i] = id
                }
            }
        }
    }
}

paintBorders :: proc(chf: ^CompactHeightfield, border: int, id: ^u16, src_reg: []u16) {
    if border <= 0 {
        return
    }
    w: int = chf.width
    h: int = chf.height
    bw: int = min(w, border)
    bh: int = min(h, border)
    paintRect(chf, 0, bw, 0, h, id^ | BORDER_REG, src_reg)
    id^ += 1
    paintRect(chf, w - bw, w, 0, h, id^ | BORDER_REG, src_reg)
    id^ += 1
    paintRect(chf, 0, w, 0, bh, id^ | BORDER_REG, src_reg)
    id^ += 1
    paintRect(chf, 0, w, h - bh, h, id^ | BORDER_REG, src_reg)
    id^ += 1
}

removeAdjacentNeighbours :: proc(reg: ^Region) {
    i: int = 0
    for i < len(reg.connections) && len(reg.connections) > 1 {
        next: int = (i + 1) % len(reg.connections)
        if reg.connections[i] == reg.connections[next] {
            ordered_remove(&reg.connections, i)
        } else {
            i += 1
        }
    }
}

replaceNeighbour :: proc(reg: ^Region, old_id, new_id: u16) {
    changed: bool = false
    for i in 0 ..< len(reg.connections) {
        if reg.connections[i] == int(old_id) {
            reg.connections[i] = int(new_id)
            changed = true
        }
    }
    for i in 0 ..< len(reg.floors) {
        if reg.floors[i] == int(old_id) {
            reg.floors[i] = int(new_id)
        }
    }
    if changed {
        removeAdjacentNeighbours(reg)
    }
}

canMergeWithRegion :: proc(a, b: ^Region) -> bool {
    if a.area_type != b.area_type {
        return false
    }
    n: int = 0
    for c in a.connections {
        if c == int(b.id) {
            n += 1
        }
    }
    if n > 1 {
        return false
    }
    for f in a.floors {
        if f == int(b.id) {
            return false
        }
    }
    return true
}

addUniqueFloorRegion :: proc(reg: ^Region, n: int, failed: ^bool) {
    for f in reg.floors {
        if f == n {
            return
        }
    }
    push(&reg.floors, n, failed)
}

addUniqueConnection :: proc(reg: ^Region, n: int, failed: ^bool) {
    for c in reg.connections {
        if c == n {
            return
        }
    }
    push(&reg.connections, n, failed)
}

mergeRegions :: proc(a, b: ^Region, allocator: mem.Allocator, failed: ^bool) -> bool {
    a_id: int = int(a.id)
    b_id: int = int(b.id)
    a_connections: [dynamic]int = make([dynamic]int, len(a.connections), allocator)
    copy(a_connections[:], a.connections[:])
    insert_a: int = -1
    for c, i in a_connections {
        if c == b_id {
            insert_a = i
            break
        }
    }
    if insert_a == -1 {
        return false
    }
    insert_b: int = -1
    for c, i in b.connections {
        if c == a_id {
            insert_b = i
            break
        }
    }
    if insert_b == -1 {
        return false
    }
    clear(&a.connections)
    na: int = len(a_connections)
    for i in 0 ..< na - 1 {
        push(&a.connections, a_connections[(insert_a + 1 + i) % na], failed)
    }
    nb: int = len(b.connections)
    for i in 0 ..< nb - 1 {
        push(&a.connections, b.connections[(insert_b + 1 + i) % nb], failed)
    }
    removeAdjacentNeighbours(a)
    for f in b.floors {
        addUniqueFloorRegion(a, f, failed)
    }
    a.span_count += b.span_count
    b.span_count = 0
    clear(&b.connections)
    return true
}

isSolidEdge :: proc(chf: ^CompactHeightfield, src_reg: []u16, x, z, i, dir: int) -> bool {
    span: CompactSpan = chf.spans[i]
    r: u16 = 0
    if getCon(span, dir) != NOT_CONNECTED {
        r = src_reg[neighbourSpan(chf, x, z, dir, span)]
    }
    return r != src_reg[i]
}

// The regions met around the outline of a region, in order (what becomes its list of neighbours)
walkRegionContour :: proc(chf: ^CompactHeightfield, x0, z0, i0, dir0: int, src_reg: []u16, contour: ^[dynamic]int, failed: ^bool) {
    x, z, i, dir: int = x0, z0, i0, dir0
    start_dir: int = dir
    start_i: int = i
    current: u16 = 0
    first: CompactSpan = chf.spans[i]
    if getCon(first, dir) != NOT_CONNECTED {
        current = src_reg[neighbourSpan(chf, x, z, dir, first)]
    }
    push(contour, int(current), failed)
    for _ in 0 ..< 40000 {
        span: CompactSpan = chf.spans[i]
        if isSolidEdge(chf, src_reg, x, z, i, dir) {
            r: u16 = 0
            if getCon(span, dir) != NOT_CONNECTED {
                r = src_reg[neighbourSpan(chf, x, z, dir, span)]
            }
            if r != current {
                current = r
                push(contour, int(current), failed)
            }
            dir = (dir + 1) & 3
        } else {
            ni: int = -1
            nx: int = x + dirX(dir)
            nz: int = z + dirZ(dir)
            if getCon(span, dir) != NOT_CONNECTED {
                ni = int(chf.cells[nx + nz * chf.width].index) + int(getCon(span, dir))
            }
            if ni == -1 {
                return
            }
            x, z, i = nx, nz, ni
            dir = (dir + 3) & 3
        }
        if start_i == i && start_dir == dir {
            break
        }
    }
    if len(contour) > 1 {
        j: int = 0
        for j < len(contour) {
            next: int = (j + 1) % len(contour)
            if contour[j] == contour[next] {
                ordered_remove(contour, j)
            } else {
                j += 1
            }
        }
    }
}

makeRegions :: proc(count: int, allocator: mem.Allocator, failed: ^bool) -> []Region {
    regions: []Region = scratchMake(Region, count, allocator, failed)
    for i in 0 ..< len(regions) {
        regions[i] = Region{id = u16(i), ymin = 0xffff, connections = make([dynamic]int, 0, 0, allocator), floors = make([dynamic]int, 0, 0, allocator)}
    }
    return regions
}

// Number the surviving regions 1, 2, 3, ... and write the numbers into the spans
remapRegions :: proc(chf: ^CompactHeightfield, regions: []Region, src_reg: []u16) -> u16 {
    count: int = len(regions)
    for i in 0 ..< count {
        regions[i].remap = regions[i].id != 0 && regions[i].id & BORDER_REG == 0
    }
    generator: u16 = 0
    for i in 0 ..< count {
        if !regions[i].remap {
            continue
        }
        old_id: u16 = regions[i].id
        generator += 1
        for j in i ..< count {
            if regions[j].id == old_id {
                regions[j].id = generator
                regions[j].remap = false
            }
        }
    }
    for i in 0 ..< chf.span_count {
        if src_reg[i] & BORDER_REG == 0 {
            src_reg[i] = regions[src_reg[i]].id
        }
    }
    return generator
}

// Drop islands smaller than `min_area` and merge small regions into the smallest neighbour that can take them (mergeAndFilterRegions)
mergeAndFilterRegions :: proc(chf: ^CompactHeightfield, min_area, merge_size: int, max_region: ^u16, src_reg: []u16, allocator: mem.Allocator, failed: ^bool) {
    w: int = chf.width
    count: int = int(max_region^) + 1
    regions: []Region = makeRegions(count, allocator, failed)
    if failed^ {
        return
    }
    for z in 0 ..< chf.height {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                r: u16 = src_reg[i]
                if r == 0 || int(r) >= count {
                    continue
                }
                reg: ^Region = &regions[r]
                reg.span_count += 1
                for j in int(cell.index) ..< int(cell.index + cell.count) {
                    if i == j {
                        continue
                    }
                    floor_id: u16 = src_reg[j]
                    if floor_id == 0 || int(floor_id) >= count {
                        continue
                    }
                    if floor_id == r {
                        reg.overlap = true
                    }
                    addUniqueFloorRegion(reg, int(floor_id), failed)
                }
                if len(reg.connections) > 0 {
                    continue
                }
                reg.area_type = chf.areas[i]
                ndir: int = -1
                for dir in 0 ..< 4 {
                    if isSolidEdge(chf, src_reg, x, z, i, dir) {
                        ndir = dir
                        break
                    }
                }
                if ndir != -1 {
                    walkRegionContour(chf, x, z, i, ndir, src_reg, &reg.connections, failed)
                }
            }
        }
    }
    stack: [dynamic]int = make([dynamic]int, 0, 32, allocator)
    trace: [dynamic]int = make([dynamic]int, 0, 32, allocator)
    for i in 0 ..< count {
        reg: ^Region = &regions[i]
        if reg.id == 0 || reg.id & BORDER_REG != 0 || reg.span_count == 0 || reg.visited {
            continue
        }
        connects_to_border: bool = false
        span_count: int = 0
        clear(&stack)
        clear(&trace)
        reg.visited = true
        push(&stack, i, failed)
        for len(stack) > 0 {
            ri: int = pop(&stack)
            creg: ^Region = &regions[ri]
            span_count += creg.span_count
            push(&trace, ri, failed)
            for c in creg.connections {
                if u16(c) & BORDER_REG != 0 {
                    connects_to_border = true
                    continue
                }
                neighbour: ^Region = &regions[c]
                if neighbour.visited || neighbour.id == 0 || neighbour.id & BORDER_REG != 0 {
                    continue
                }
                push(&stack, int(neighbour.id), failed)
                neighbour.visited = true
            }
        }
        if span_count < min_area && !connects_to_border {
            for t in trace {
                regions[t].span_count = 0
                regions[t].id = 0
            }
        }
    }
    merged: int = 1
    for merged > 0 {
        merged = 0
        for i in 0 ..< count {
            reg: ^Region = &regions[i]
            if reg.id == 0 || reg.id & BORDER_REG != 0 || reg.overlap || reg.span_count == 0 {
                continue
            }
            touches_border: bool = false
            for c in reg.connections {
                if c == 0 {
                    touches_border = true
                }
            }
            if reg.span_count > merge_size && touches_border {
                continue
            }
            smallest: int = 0xfffffff
            merge_id: u16 = reg.id
            for c in reg.connections {
                if u16(c) & BORDER_REG != 0 {
                    continue
                }
                other: ^Region = &regions[c]
                if other.id == 0 || other.id & BORDER_REG != 0 || other.overlap {
                    continue
                }
                if other.span_count < smallest && canMergeWithRegion(reg, other) && canMergeWithRegion(other, reg) {
                    smallest = other.span_count
                    merge_id = other.id
                }
            }
            if merge_id != reg.id {
                old_id: u16 = reg.id
                target: ^Region = &regions[merge_id]
                if mergeRegions(target, reg, allocator, failed) {
                    for j in 0 ..< count {
                        if regions[j].id == 0 || regions[j].id & BORDER_REG != 0 {
                            continue
                        }
                        if regions[j].id == old_id {
                            regions[j].id = merge_id
                        }
                        replaceNeighbour(&regions[j], old_id, merge_id)
                    }
                    merged += 1
                }
            }
        }
    }
    max_region^ = remapRegions(chf, regions, src_reg)
}

// The layer version: regions of one layer may not overlap in height, small ones are dropped (mergeAndFilterLayerRegions)
mergeAndFilterLayerRegions :: proc(chf: ^CompactHeightfield, min_area: int, max_region: ^u16, src_reg: []u16, allocator: mem.Allocator, failed: ^bool) {
    w: int = chf.width
    count: int = int(max_region^) + 1
    regions: []Region = makeRegions(count, allocator, failed)
    if failed^ {
        return
    }
    layer_regions: [dynamic]int = make([dynamic]int, 0, 32, allocator)
    for z in 0 ..< chf.height {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            clear(&layer_regions)
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                ri: u16 = src_reg[i]
                if ri == 0 || int(ri) >= count {
                    continue
                }
                reg: ^Region = &regions[ri]
                reg.span_count += 1
                reg.area_type = chf.areas[i]
                reg.ymin = min(reg.ymin, span.y)
                reg.ymax = max(reg.ymax, span.y)
                push(&layer_regions, int(ri), failed)
                for dir in 0 ..< 4 {
                    if getCon(span, dir) == NOT_CONNECTED {
                        continue
                    }
                    rai: u16 = src_reg[neighbourSpan(chf, x, z, dir, span)]
                    if rai > 0 && int(rai) < count && rai != ri {
                        addUniqueConnection(reg, int(rai), failed)
                    }
                    if rai & BORDER_REG != 0 {
                        reg.connects_to_border = true
                    }
                }
            }
            for i in 0 ..< len(layer_regions) - 1 {
                for j in i + 1 ..< len(layer_regions) {
                    if layer_regions[i] != layer_regions[j] {
                        addUniqueFloorRegion(&regions[layer_regions[i]], layer_regions[j], failed)
                        addUniqueFloorRegion(&regions[layer_regions[j]], layer_regions[i], failed)
                    }
                }
            }
        }
    }
    layer_id: u16 = 1
    for i in 0 ..< count {
        regions[i].id = 0
    }
    stack: [dynamic]int = make([dynamic]int, 0, 32, allocator)
    for i in 1 ..< count {
        root: ^Region = &regions[i]
        if root.id != 0 {
            continue
        }
        root.id = layer_id
        clear(&stack)
        push(&stack, i, failed)
        for len(stack) > 0 {
            reg: ^Region = &regions[stack[0]]
            ordered_remove(&stack, 0)
            for nei in reg.connections {
                regn: ^Region = &regions[nei]
                if regn.id != 0 || reg.area_type != regn.area_type {
                    continue
                }
                overlaps: bool = false
                for f in root.floors {
                    if f == nei {
                        overlaps = true
                        break
                    }
                }
                if overlaps {
                    continue
                }
                push(&stack, nei, failed)
                regn.id = layer_id
                for f in regn.floors {
                    addUniqueFloorRegion(root, f, failed)
                }
                root.ymin = min(root.ymin, regn.ymin)
                root.ymax = max(root.ymax, regn.ymax)
                root.span_count += regn.span_count
                regn.span_count = 0
                root.connects_to_border = root.connects_to_border || regn.connects_to_border
            }
        }
        layer_id += 1
    }
    for i in 0 ..< count {
        if regions[i].span_count > 0 && regions[i].span_count < min_area && !regions[i].connects_to_border {
            reg_id: u16 = regions[i].id
            for j in 0 ..< count {
                if regions[j].id == reg_id {
                    regions[j].id = 0
                }
            }
        }
    }
    max_region^ = remapRegions(chf, regions, src_reg)
}

SweepSpan :: struct {
    id:  u16, // region id
    ns:  u16, // number of samples
    nei: u16, // neighbour id
}

NULL_NEIGHBOUR :: u16(0xffff)

// The monotone sweep: rows of spans joined into regions that have no holes (rcBuildRegionsMonotone); `merge` is false for the layer partition, which
// filters with its own pass
sweepRegions :: proc(chf: ^CompactHeightfield, border: int, src_reg: []u16, allocator: mem.Allocator, failed: ^bool) -> u16 {
    w: int = chf.width
    h: int = chf.height
    id: u16 = 1
    sweeps: []SweepSpan = scratchMake(SweepSpan, max(w, h) + 2, allocator, failed)
    paintBorders(chf, border, &id, src_reg)
    chf.border_size = border
    // region ids are 16 bit and one id is made per sweep span at most, so this is the largest array a row can need
    prev: []int = scratchMake(int, min(chf.span_count, 0xffff) + 8, allocator, failed)
    if failed^ {
        return 0
    }
    for z in border ..< h - border {
        if int(id) + 1 > len(prev) {
            failed^ = true
            return 0
        }
        for k in 0 ..< int(id) + 1 {
            prev[k] = 0
        }
        rid: u16 = 1
        for x in border ..< w - border {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                if chf.areas[i] == AREA_NULL {
                    continue
                }
                previd: u16 = 0
                if getCon(span, 0) != NOT_CONNECTED {
                    a: int = neighbourSpan(chf, x, z, 0, span)
                    if src_reg[a] & BORDER_REG == 0 && chf.areas[i] == chf.areas[a] {
                        previd = src_reg[a]
                    }
                }
                if previd == 0 {
                    previd = rid
                    rid += 1
                    sweeps[previd] = SweepSpan{}
                }
                if getCon(span, 3) != NOT_CONNECTED {
                    a: int = neighbourSpan(chf, x, z, 3, span)
                    if src_reg[a] != 0 && src_reg[a] & BORDER_REG == 0 && chf.areas[i] == chf.areas[a] {
                        nr: u16 = src_reg[a]
                        if sweeps[previd].nei == 0 || sweeps[previd].nei == nr {
                            sweeps[previd].nei = nr
                            sweeps[previd].ns += 1
                            prev[nr] += 1
                        } else {
                            sweeps[previd].nei = NULL_NEIGHBOUR
                        }
                    }
                }
                src_reg[i] = previd
            }
        }
        for i in 1 ..< int(rid) {
            if sweeps[i].nei != NULL_NEIGHBOUR && sweeps[i].nei != 0 && prev[sweeps[i].nei] == int(sweeps[i].ns) {
                sweeps[i].id = sweeps[i].nei
            } else {
                sweeps[i].id = id
                id += 1
                if int(id) + 1 > len(prev) {
                    failed^ = true
                    return 0
                }
            }
        }
        for x in border ..< w - border {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if src_reg[i] > 0 && src_reg[i] < rid {
                    src_reg[i] = sweeps[src_reg[i]].id
                }
            }
        }
    }
    return id
}

// Build the regions of `partition` and write them into the spans
buildRegions :: proc(chf: ^CompactHeightfield, partition: PartitionType, border, min_area, merge_area: int, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    src_reg: []u16 = scratchMake(u16, chf.span_count, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    max_region: u16 = 0
    switch partition {
    case .MONOTONE, .LAYERS:
        max_region = sweepRegions(chf, border, src_reg, allocator, &failed)
        if failed {
            return .OUT_OF_MEMORY
        }
        if partition == .MONOTONE {
            mergeAndFilterRegions(chf, min_area, merge_area, &max_region, src_reg, allocator, &failed)
        } else {
            mergeAndFilterLayerRegions(chf, min_area, &max_region, src_reg, allocator, &failed)
        }
    case .WATERSHED:
        src_dist: []u16 = scratchMake(u16, chf.span_count, allocator, &failed)
        blurred: []u16 = scratchMake(u16, chf.span_count, allocator, &failed)
        if failed {
            return .OUT_OF_MEMORY
        }
        chf.dist = scratchMake(u16, chf.span_count, allocator, &failed)
        if failed {
            return .OUT_OF_MEMORY
        }
        chf.max_distance = int(distanceField(chf, blurred))
        boxBlur(chf, 1, blurred, chf.dist)
        stacks: [NB_STACKS][dynamic]LevelEntry
        for i in 0 ..< NB_STACKS {
            stacks[i] = make([dynamic]LevelEntry, 0, 256, allocator)
        }
        stack: [dynamic]LevelEntry = make([dynamic]LevelEntry, 0, 256, allocator)
        dirty: [dynamic]DirtyEntry = make([dynamic]DirtyEntry, 0, 256, allocator)
        region_id: u16 = 1
        level: u16 = u16((chf.max_distance + 1) & ~int(1))
        EXPAND_ITERATIONS :: 8
        paintBorders(chf, border, &region_id, src_reg)
        chf.border_size = border
        stack_id: int = -1
        for level > 0 {
            level = level >= 2 ? level - 2 : 0
            stack_id = (stack_id + 1) & (NB_STACKS - 1)
            if stack_id == 0 {
                sortCellsByLevel(level, chf, src_reg, &stacks, &failed)
            } else {
                appendStack(stacks[stack_id - 1], &stacks[stack_id], src_reg, &failed)
            }
            expandRegions(chf, EXPAND_ITERATIONS, level, src_reg, src_dist, &stacks[stack_id], false, &dirty, &failed)
            for j in 0 ..< len(stacks[stack_id]) {
                current: LevelEntry = stacks[stack_id][j]
                if current.index >= 0 && src_reg[current.index] == 0 {
                    if floodRegion(chf, current.x, current.z, current.index, level, region_id, src_reg, src_dist, &stack, &failed) {
                        if region_id == 0xffff {
                            return .OUT_OF_MEMORY
                        }
                        region_id += 1
                    }
                }
            }
            if failed {
                return .OUT_OF_MEMORY
            }
        }
        expandRegions(chf, EXPAND_ITERATIONS * 8, 0, src_reg, src_dist, &stack, true, &dirty, &failed)
        max_region = region_id
        mergeAndFilterRegions(chf, min_area, merge_area, &max_region, src_reg, allocator, &failed)
    }
    if failed {
        return .OUT_OF_MEMORY
    }
    chf.max_regions = int(max_region)
    for i in 0 ..< chf.span_count {
        chf.spans[i].reg = src_reg[i]
    }
    return .NONE
}
