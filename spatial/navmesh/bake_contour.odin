package navmesh

import "core:mem"
import "core:slice"

// Region outlines (Recast's RecastContour.cpp): trace the border of every region over the voxel corners, simplify it to a polygon with the error Godot calls
// `edge_max_error`, cut long walls at `edge_max_length`, and join the holes of a region to its outline.

BORDER_VERTEX :: 0x10000
AREA_BORDER :: 0x20000
CONTOUR_REG_MASK :: 0xffff

// A contour: four ints per corner (x, y, z in voxels, and the region on the other side with the flags above)
Contour :: struct {
    verts: [dynamic]int,
    reg:   u16,
    area:  u8,
}

ContourSet :: struct {
    contours:    [dynamic]Contour,
    bmin, bmax:  vec3,
    cs, ch:      f32,
    width, height: int,
    border_size: int,
    max_error:   f32,
}

// The height of the voxel corner a contour passes: the highest floor of the four spans around it. Also notes the corner where two borders of the tile meet
cornerHeight :: proc(chf: ^CompactHeightfield, x, z, i, dir: int, is_border_vertex: ^bool) -> int {
    span: CompactSpan = chf.spans[i]
    ch: int = int(span.y)
    dirp: int = (dir + 1) & 3
    regs: [4]u32
    regs[0] = u32(span.reg) | u32(chf.areas[i]) << 16
    if getCon(span, dir) != NOT_CONNECTED {
        ax: int = x + dirX(dir)
        az: int = z + dirZ(dir)
        a: int = neighbourSpan(chf, x, z, dir, span)
        a_span: CompactSpan = chf.spans[a]
        ch = max(ch, int(a_span.y))
        regs[1] = u32(a_span.reg) | u32(chf.areas[a]) << 16
        if getCon(a_span, dirp) != NOT_CONNECTED {
            a2: int = neighbourSpan(chf, ax, az, dirp, a_span)
            ch = max(ch, int(chf.spans[a2].y))
            regs[2] = u32(chf.spans[a2].reg) | u32(chf.areas[a2]) << 16
        }
    }
    if getCon(span, dirp) != NOT_CONNECTED {
        ax: int = x + dirX(dirp)
        az: int = z + dirZ(dirp)
        a: int = neighbourSpan(chf, x, z, dirp, span)
        a_span: CompactSpan = chf.spans[a]
        ch = max(ch, int(a_span.y))
        regs[3] = u32(a_span.reg) | u32(chf.areas[a]) << 16
        if getCon(a_span, dir) != NOT_CONNECTED {
            a2: int = neighbourSpan(chf, ax, az, dir, a_span)
            ch = max(ch, int(chf.spans[a2].y))
            regs[2] = u32(chf.spans[a2].reg) | u32(chf.areas[a2]) << 16
        }
    }
    for j in 0 ..< 4 {
        a: int = j
        b: int = (j + 1) & 3
        c: int = (j + 2) & 3
        d: int = (j + 3) & 3
        two_same_exts: bool = (regs[a] & regs[b] & u32(BORDER_REG)) != 0 && regs[a] == regs[b]
        two_ints: bool = ((regs[c] | regs[d]) & u32(BORDER_REG)) == 0
        ints_same_area: bool = (regs[c] >> 16) == (regs[d] >> 16)
        no_zeros: bool = regs[a] != 0 && regs[b] != 0 && regs[c] != 0 && regs[d] != 0
        if two_same_exts && two_ints && ints_same_area && no_zeros {
            is_border_vertex^ = true
            break
        }
    }
    return ch
}

// Follow the border of one region from a span with an open edge, writing x, y, z and the neighbour region of every corner
traceContour :: proc(chf: ^CompactHeightfield, x0, z0, i0: int, flags: []u8, points: ^[dynamic]int, failed: ^bool) {
    x, z, i: int = x0, z0, i0
    dir: int = 0
    for flags[i] & (1 << u32(dir)) == 0 {
        dir += 1
    }
    start_dir: int = dir
    start_i: int = i
    area: u8 = chf.areas[i]
    for _ in 0 ..< 40000 {
        if flags[i] & (1 << u32(dir)) != 0 {
            is_border_vertex: bool = false
            is_area_border: bool = false
            px: int = x
            py: int = cornerHeight(chf, x, z, i, dir, &is_border_vertex)
            pz: int = z
            switch dir {
            case 0:
                pz += 1
            case 1:
                px += 1
                pz += 1
            case 2:
                px += 1
            }
            r: int = 0
            span: CompactSpan = chf.spans[i]
            if getCon(span, dir) != NOT_CONNECTED {
                a: int = neighbourSpan(chf, x, z, dir, span)
                r = int(chf.spans[a].reg)
                if area != chf.areas[a] {
                    is_area_border = true
                }
            }
            if is_border_vertex {
                r |= BORDER_VERTEX
            }
            if is_area_border {
                r |= AREA_BORDER
            }
            push(points, px, failed)
            push(points, py, failed)
            push(points, pz, failed)
            push(points, r, failed)
            flags[i] &= ~(u8(1) << u32(dir))
            dir = (dir + 1) & 3
        } else {
            ni: int = -1
            nx: int = x + dirX(dir)
            nz: int = z + dirZ(dir)
            span: CompactSpan = chf.spans[i]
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
}

distancePointSegment :: proc(x, z, px, pz, qx, qz: int) -> f32 {
    pqx: f32 = f32(qx - px)
    pqz: f32 = f32(qz - pz)
    dx: f32 = f32(x - px)
    dz: f32 = f32(z - pz)
    d: f32 = pqx * pqx + pqz * pqz
    t: f32 = pqx * dx + pqz * dz
    if d > 0 {
        t /= d
    }
    t = clamp(t, 0, 1)
    dx = f32(px) + t * pqx - f32(x)
    dz = f32(pz) + t * pqz - f32(z)
    return dx * dx + dz * dz
}

insertPoint :: proc(simplified: ^[dynamic]int, at: int, points: []int, source: int, failed: ^bool) {
    // make room for one corner (four ints) after corner `at`
    for _ in 0 ..< 4 {
        push(simplified, 0, failed)
    }
    if failed^ {
        return
    }
    n: int = len(simplified) / 4
    for j := n - 1; j > at; j -= 1 {
        for k in 0 ..< 4 {
            simplified[j * 4 + k] = simplified[(j - 1) * 4 + k]
        }
    }
    simplified[(at + 1) * 4 + 0] = points[source * 4 + 0]
    simplified[(at + 1) * 4 + 1] = points[source * 4 + 1]
    simplified[(at + 1) * 4 + 2] = points[source * 4 + 2]
    simplified[(at + 1) * 4 + 3] = source
}

// Ramer Douglas Peucker on the traced corners, keeping every corner where the neighbour region or area changes, then splitting walls longer than `max_edge_len`
simplifyContour :: proc(points: []int, simplified: ^[dynamic]int, max_error: f32, max_edge_len: int, failed: ^bool) {
    pn: int = len(points) / 4
    has_connections: bool = false
    for i := 0; i < len(points); i += 4 {
        if points[i + 3] & CONTOUR_REG_MASK != 0 {
            has_connections = true
            break
        }
    }
    if has_connections {
        for i in 0 ..< pn {
            ii: int = (i + 1) % pn
            different_regs: bool = (points[i * 4 + 3] & CONTOUR_REG_MASK) != (points[ii * 4 + 3] & CONTOUR_REG_MASK)
            area_borders: bool = (points[i * 4 + 3] & AREA_BORDER) != (points[ii * 4 + 3] & AREA_BORDER)
            if different_regs || area_borders {
                push(simplified, points[i * 4 + 0], failed)
                push(simplified, points[i * 4 + 1], failed)
                push(simplified, points[i * 4 + 2], failed)
                push(simplified, i, failed)
            }
        }
    }
    if len(simplified) == 0 {
        llx, lly, llz, lli: int = points[0], points[1], points[2], 0
        urx, ury, urz, uri: int = points[0], points[1], points[2], 0
        for i := 0; i < len(points); i += 4 {
            x, y, z: int = points[i], points[i + 1], points[i + 2]
            if x < llx || (x == llx && z < llz) {
                llx, lly, llz, lli = x, y, z, i / 4
            }
            if x > urx || (x == urx && z > urz) {
                urx, ury, urz, uri = x, y, z, i / 4
            }
        }
        for v in ([8]int{llx, lly, llz, lli, urx, ury, urz, uri}) {
            push(simplified, v, failed)
        }
    }
    i: int = 0
    for i < len(simplified) / 4 && !failed^ {
        ii: int = (i + 1) % (len(simplified) / 4)
        ax, az, ai: int = simplified[i * 4], simplified[i * 4 + 2], simplified[i * 4 + 3]
        bx, bz, bi: int = simplified[ii * 4], simplified[ii * 4 + 2], simplified[ii * 4 + 3]
        max_d: f32 = 0
        max_i: int = -1
        ci, cinc, end_i: int
        // walk the original corners between the two ends, always in the direction of increasing x so a shared edge is simplified the same from both sides
        if bx > ax || (bx == ax && bz > az) {
            cinc = 1
            ci = (ai + cinc) % pn
            end_i = bi
        } else {
            cinc = pn - 1
            ci = (bi + cinc) % pn
            end_i = ai
            ax, bx = bx, ax
            az, bz = bz, az
        }
        // only walls (no region on the other side) and area borders are simplified
        if points[ci * 4 + 3] & CONTOUR_REG_MASK == 0 || points[ci * 4 + 3] & AREA_BORDER != 0 {
            for ci != end_i {
                d: f32 = distancePointSegment(points[ci * 4], points[ci * 4 + 2], ax, az, bx, bz)
                if d > max_d {
                    max_d = d
                    max_i = ci
                }
                ci = (ci + cinc) % pn
            }
        }
        if max_i != -1 && max_d > max_error * max_error {
            insertPoint(simplified, i, points, max_i, failed)
        } else {
            i += 1
        }
    }
    if max_edge_len > 0 {
        i = 0
        for i < len(simplified) / 4 && !failed^ {
            ii: int = (i + 1) % (len(simplified) / 4)
            ax, az, ai: int = simplified[i * 4], simplified[i * 4 + 2], simplified[i * 4 + 3]
            bx, bz, bi: int = simplified[ii * 4], simplified[ii * 4 + 2], simplified[ii * 4 + 3]
            max_i: int = -1
            ci: int = (ai + 1) % pn
            if points[ci * 4 + 3] & CONTOUR_REG_MASK == 0 {
                dx: int = bx - ax
                dz: int = bz - az
                if dx * dx + dz * dz > max_edge_len * max_edge_len {
                    n: int = bi < ai ? bi + pn - ai : bi - ai
                    if n > 1 {
                        if bx > ax || (bx == ax && bz > az) {
                            max_i = (ai + n / 2) % pn
                        } else {
                            max_i = (ai + (n + 1) / 2) % pn
                        }
                    }
                }
            }
            if max_i != -1 {
                insertPoint(simplified, i, points, max_i, failed)
            } else {
                i += 1
            }
        }
    }
    for k in 0 ..< len(simplified) / 4 {
        ai: int = (simplified[k * 4 + 3] + 1) % pn
        bi: int = simplified[k * 4 + 3]
        simplified[k * 4 + 3] = (points[ai * 4 + 3] & (CONTOUR_REG_MASK | AREA_BORDER)) | (points[bi * 4 + 3] & BORDER_VERTEX)
    }
}

polygonArea2D :: proc(verts: []int) -> int {
    n: int = len(verts) / 4
    area: int = 0
    j: int = n - 1
    for i in 0 ..< n {
        area += verts[i * 4] * verts[j * 4 + 2] - verts[j * 4] * verts[i * 4 + 2]
        j = i
    }
    return (area + 1) / 2
}

prevIndex :: proc(i, n: int) -> int {
    return i - 1 >= 0 ? i - 1 : n - 1
}

nextIndex :: proc(i, n: int) -> int {
    return i + 1 < n ? i + 1 : 0
}

// the integer geometry of a contour on the xz plane: twice the signed area of a, b, c (b - a) x (c - a), negative when c is left of a to b
area2 :: proc(a, b, c: []int) -> int {
    return (b[0] - a[0]) * (c[2] - a[2]) - (c[0] - a[0]) * (b[2] - a[2])
}

leftOf :: proc(a, b, c: []int) -> bool {
    return area2(a, b, c) < 0
}

leftOrOn :: proc(a, b, c: []int) -> bool {
    return area2(a, b, c) <= 0
}

collinear :: proc(a, b, c: []int) -> bool {
    return area2(a, b, c) == 0
}

intersectProper :: proc(a, b, c, d: []int) -> bool {
    if collinear(a, b, c) || collinear(a, b, d) || collinear(c, d, a) || collinear(c, d, b) {
        return false
    }
    return (leftOf(a, b, c) != leftOf(a, b, d)) && (leftOf(c, d, a) != leftOf(c, d, b))
}

between :: proc(a, b, c: []int) -> bool {
    if !collinear(a, b, c) {
        return false
    }
    if a[0] != b[0] {
        return (a[0] <= c[0] && c[0] <= b[0]) || (a[0] >= c[0] && c[0] >= b[0])
    }
    return (a[2] <= c[2] && c[2] <= b[2]) || (a[2] >= c[2] && c[2] >= b[2])
}

intersectSegments :: proc(a, b, c, d: []int) -> bool {
    return intersectProper(a, b, c, d) || between(a, b, c) || between(a, b, d) || between(c, d, a) || between(c, d, b)
}

sameXZ4 :: proc(a, b: []int) -> bool {
    return a[0] == b[0] && a[2] == b[2]
}

intersectSegContour :: proc(d0, d1: []int, i, n: int, verts: []int) -> bool {
    for k in 0 ..< n {
        k1: int = nextIndex(k, n)
        if i == k || i == k1 {
            continue
        }
        p0: []int = verts[k * 4:]
        p1: []int = verts[k1 * 4:]
        if sameXZ4(d0, p0) || sameXZ4(d1, p0) || sameXZ4(d0, p1) || sameXZ4(d1, p1) {
            continue
        }
        if intersectSegments(d0, d1, p0, p1) {
            return true
        }
    }
    return false
}

inCone :: proc(i, n: int, verts: []int, pj: []int) -> bool {
    pi: []int = verts[i * 4:]
    pi1: []int = verts[nextIndex(i, n) * 4:]
    pin1: []int = verts[prevIndex(i, n) * 4:]
    if leftOrOn(pin1, pi, pi1) {
        return leftOf(pi, pj, pin1) && leftOf(pj, pi, pi1)
    }
    return !(leftOrOn(pi, pj, pi1) && leftOrOn(pj, pi, pin1))
}

removeDegenerateSegments :: proc(simplified: ^[dynamic]int) {
    count: int = len(simplified) / 4
    i: int = 0
    for i < count {
        ni: int = nextIndex(i, count)
        if sameXZ4(simplified[i * 4:], simplified[ni * 4:]) {
            for _ in 0 ..< 4 {
                ordered_remove(simplified, i * 4)
            }
            count -= 1
        } else {
            i += 1
        }
    }
}

// Join the hole `hb` to the outline `a` along the diagonal ia to ib (mergeContours)
mergeContours :: proc(a, b: ^Contour, ia, ib: int, allocator: mem.Allocator, failed: ^bool) {
    na: int = len(a.verts) / 4
    nb: int = len(b.verts) / 4
    merged: [dynamic]int = make([dynamic]int, 0, (na + nb + 2) * 4, allocator)
    for i in 0 ..= na {
        for k in 0 ..< 4 {
            push(&merged, a.verts[((ia + i) % na) * 4 + k], failed)
        }
    }
    for i in 0 ..= nb {
        for k in 0 ..< 4 {
            push(&merged, b.verts[((ib + i) % nb) * 4 + k], failed)
        }
    }
    a.verts = merged
    clear(&b.verts)
}

ContourHole :: struct {
    contour:  int, // index in the set
    min_x, min_z, leftmost: int,
}

PotentialDiagonal :: struct {
    vert, dist: int,
}

findLeftmostVertex :: proc(c: ^Contour) -> (min_x, min_z, leftmost: int) {
    min_x = c.verts[0]
    min_z = c.verts[2]
    for i in 1 ..< len(c.verts) / 4 {
        x: int = c.verts[i * 4]
        z: int = c.verts[i * 4 + 2]
        if x < min_x || (x == min_x && z < min_z) {
            min_x, min_z, leftmost = x, z, i
        }
    }
    return
}

// A region with holes is one polygon with bridges to the holes: find, for each hole from the left, the nearest outline corner it can see and splice it in
mergeRegionHoles :: proc(set: ^ContourSet, outline_index: int, holes: []ContourHole, allocator: mem.Allocator, failed: ^bool) {
    for &hole in holes {
        hole.min_x, hole.min_z, hole.leftmost = findLeftmostVertex(&set.contours[hole.contour])
    }
    slice.sort_by(holes, proc(a, b: ContourHole) -> bool {
        if a.min_x == b.min_x {
            return a.min_z < b.min_z
        }
        return a.min_x < b.min_x
    })
    outline: ^Contour = &set.contours[outline_index]
    max_verts: int = len(outline.verts) / 4
    for hole in holes {
        max_verts += len(set.contours[hole.contour].verts) / 4
    }
    diagonals: []PotentialDiagonal = scratchMake(PotentialDiagonal, max_verts, allocator, failed)
    if failed^ {
        return
    }
    for i in 0 ..< len(holes) {
        hole: ^Contour = &set.contours[holes[i].contour]
        hole_count: int = len(hole.verts) / 4
        index: int = -1
        best_vertex: int = holes[i].leftmost
        for _ in 0 ..< hole_count {
            outline_count: int = len(outline.verts) / 4
            diagonal_count: int = 0
            corner: []int = hole.verts[best_vertex * 4:]
            for j in 0 ..< outline_count {
                if inCone(j, outline_count, outline.verts[:], corner) {
                    dx: int = outline.verts[j * 4] - corner[0]
                    dz: int = outline.verts[j * 4 + 2] - corner[2]
                    diagonals[diagonal_count] = PotentialDiagonal{j, dx * dx + dz * dz}
                    diagonal_count += 1
                }
            }
            slice.sort_by(diagonals[:diagonal_count], proc(a, b: PotentialDiagonal) -> bool {return a.dist < b.dist})
            index = -1
            for j in 0 ..< diagonal_count {
                pt: []int = outline.verts[diagonals[j].vert * 4:]
                // as in Recast, the skipped corner is that of diagonal i (not j): kept so the result matches the reference
                crosses: bool = intersectSegContour(pt, corner, diagonals[min(i, diagonal_count - 1)].vert, outline_count, outline.verts[:])
                for k := i; k < len(holes) && !crosses; k += 1 {
                    other: ^Contour = &set.contours[holes[k].contour]
                    crosses = crosses || intersectSegContour(pt, corner, -1, len(other.verts) / 4, other.verts[:])
                }
                if !crosses {
                    index = diagonals[j].vert
                    break
                }
            }
            if index != -1 {
                break
            }
            best_vertex = (best_vertex + 1) % hole_count
        }
        if index == -1 {
            continue
        }
        mergeContours(outline, hole, index, best_vertex, allocator, failed)
    }
}

// Trace and simplify the outline of every region (rcBuildContours)
buildContours :: proc(set: ^ContourSet, chf: ^CompactHeightfield, max_error: f32, max_edge_len: int, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    w: int = chf.width
    h: int = chf.height
    border: int = chf.border_size
    set^ = ContourSet{bmin = chf.bmin, bmax = chf.bmax, cs = chf.cs, ch = chf.ch, border_size = border, max_error = max_error}
    set.contours = make([dynamic]Contour, 0, max(chf.max_regions, 8), allocator)
    if border > 0 {
        pad: f32 = f32(border) * chf.cs
        set.bmin.x += pad
        set.bmin.z += pad
        set.bmax.x -= pad
        set.bmax.z -= pad
    }
    set.width = chf.width - border * 2
    set.height = chf.height - border * 2
    flags: []u8 = scratchMake(u8, chf.span_count, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    for z in 0 ..< h {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: CompactSpan = chf.spans[i]
                if span.reg == 0 || span.reg & BORDER_REG != 0 {
                    flags[i] = 0
                    continue
                }
                res: u8 = 0
                for dir in 0 ..< 4 {
                    r: u16 = 0
                    if getCon(span, dir) != NOT_CONNECTED {
                        r = chf.spans[neighbourSpan(chf, x, z, dir, span)].reg
                    }
                    if r == span.reg {
                        res |= u8(1) << u32(dir)
                    }
                }
                flags[i] = res ~ 0xf
            }
        }
    }
    verts: [dynamic]int = make([dynamic]int, 0, 256, allocator)
    simplified: [dynamic]int = make([dynamic]int, 0, 64, allocator)
    for z in 0 ..< h {
        for x in 0 ..< w {
            cell: CompactCell = chf.cells[x + z * w]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if flags[i] == 0 || flags[i] == 0xf {
                    flags[i] = 0
                    continue
                }
                reg: u16 = chf.spans[i].reg
                if reg == 0 || reg & BORDER_REG != 0 {
                    continue
                }
                clear(&verts)
                clear(&simplified)
                traceContour(chf, x, z, i, flags, &verts, &failed)
                simplifyContour(verts[:], &simplified, max_error, max_edge_len, &failed)
                removeDegenerateSegments(&simplified)
                if failed {
                    return .OUT_OF_MEMORY
                }
                if len(simplified) / 4 >= 3 {
                    contour: Contour = Contour{reg = reg, area = chf.areas[i]}
                    contour.verts = make([dynamic]int, len(simplified), allocator)
                    copy(contour.verts[:], simplified[:])
                    if border > 0 {
                        for j in 0 ..< len(contour.verts) / 4 {
                            contour.verts[j * 4] -= border
                            contour.verts[j * 4 + 2] -= border
                        }
                    }
                    push(&set.contours, contour, &failed)
                }
            }
        }
    }
    if len(set.contours) > 0 {
        winding: []i8 = scratchMake(i8, len(set.contours), allocator, &failed)
        if failed {
            return .OUT_OF_MEMORY
        }
        hole_count: int = 0
        for &contour, i in set.contours {
            winding[i] = polygonArea2D(contour.verts[:]) < 0 ? -1 : 1
            if winding[i] < 0 {
                hole_count += 1
            }
        }
        if hole_count > 0 {
            region_count: int = chf.max_regions + 1
            outlines: []int = scratchMake(int, region_count, allocator, &failed)
            hole_totals: []int = scratchMake(int, region_count, allocator, &failed)
            hole_starts: []int = scratchMake(int, region_count, allocator, &failed)
            hole_fill: []int = scratchMake(int, region_count, allocator, &failed)
            holes: []ContourHole = scratchMake(ContourHole, len(set.contours), allocator, &failed)
            if failed {
                return .OUT_OF_MEMORY
            }
            for i in 0 ..< region_count {
                outlines[i] = -1
            }
            for contour, i in set.contours {
                if winding[i] > 0 {
                    outlines[contour.reg] = i
                } else {
                    hole_totals[contour.reg] += 1
                }
            }
            index: int = 0
            for i in 0 ..< region_count {
                if hole_totals[i] > 0 {
                    hole_starts[i] = index
                    index += hole_totals[i]
                }
            }
            for contour, i in set.contours {
                if winding[i] < 0 {
                    holes[hole_starts[contour.reg] + hole_fill[contour.reg]] = ContourHole{contour = i}
                    hole_fill[contour.reg] += 1
                }
            }
            for i in 0 ..< region_count {
                if hole_totals[i] == 0 || outlines[i] < 0 {
                    continue
                }
                mergeRegionHoles(set, outlines[i], holes[hole_starts[i]:hole_starts[i] + hole_totals[i]], allocator, &failed)
            }
            if failed {
                return .OUT_OF_MEMORY
            }
        }
    }
    return .NONE
}
