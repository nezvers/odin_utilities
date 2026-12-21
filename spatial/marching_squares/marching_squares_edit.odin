package marching_squares

// More ways to edit a field than the round brush: a box, a polygon, levelling to a height, smoothing, and a field made from a tile mask. Each edit returns the
// samples it touched (a `Region`), to give to MarchingSquaresMarkDirty. Positions are in sample units.

import "core:math"

@(private)
emptyRegion :: proc() -> Region {
    return {{0, 0}, {-1, -1}}
}

@(private)
regionOf :: proc(size: Vec2i, low, high: Vec2) -> Region {
    region: Region = {
        {max(int(math.floor(low.x)), 0), max(int(math.floor(low.y)), 0)},
        {min(int(math.ceil(high.x)), size.x - 1), min(int(math.ceil(high.y)), size.y - 1)},
    }
    if region.min.x > region.max.x || region.min.y > region.max.y {
        return emptyRegion()
    }
    return region
}

// A rectangle (`low` to `high`, corners in sample units) pushed to `value`, with a soft edge of `soft` samples around it (0: the samples inside only): a room dug out
// or a platform built. The weight is 1 inside and falls to 0 over `soft`, the sample moves that fraction of the way to `value`.
MarchingSquaresSetBox :: proc(field: []f32, size: Vec2i, low, high: Vec2, value: f32, soft: f32 = 0) -> Region {
    assert(len(field) >= size.x * size.y)
    region: Region = regionOf(size, low - soft, high + soft)
    if region.min.x > region.max.x { return region }
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            outside: Vec2 = {max(low.x - f32(x), 0, f32(x) - high.x), max(low.y - f32(y), 0, f32(y) - high.y)}
            distance: f32 = math.hypot(outside.x, outside.y)
            weight: f32 = 1 if distance == 0 else (clamp(1 - distance / soft, 0, 1) if soft > 0 else 0)
            if weight == 0 { continue }
            index: int = x + y * size.x
            field[index] += (value - field[index]) * weight
        }
    }
    return region
}

// The samples inside of a polygon (even-odd rule, `points` in order) set to `value`: a hard edge, the outline then follows the polygon as far as the grid allows.
MarchingSquaresSetPolygon :: proc(field: []f32, size: Vec2i, polygon: []Vec2, value: f32) -> Region {
    assert(len(field) >= size.x * size.y)
    if len(polygon) < 3 { return emptyRegion() }
    low: Vec2 = polygon[0]
    high: Vec2 = polygon[0]
    for p in polygon {
        low = {min(low.x, p.x), min(low.y, p.y)}
        high = {max(high.x, p.x), max(high.y, p.y)}
    }
    region: Region = regionOf(size, low, high)
    if region.min.x > region.max.x { return region }
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            inside: bool
            j: int = len(polygon) - 1
            for i in 0 ..< len(polygon) {
                a: Vec2 = polygon[i]
                b: Vec2 = polygon[j]
                if (a.y > f32(y)) != (b.y > f32(y)) && f32(x) < (b.x - a.x) * (f32(y) - a.y) / (b.y - a.y) + a.x {
                    inside = !inside
                }
                j = i
            }
            if inside {
                field[x + y * size.x] = value
            }
        }
    }
    return region
}

// Levels the ground to a height (y of the surface, ground below it as in a side view): within the radius the samples above `height` are pushed towards `low`
// (empty) and the ones below towards `high` (solid) by `strength` times the falloff of a soft brush. A building site: dig the hill, fill the hole, in one stroke.
MarchingSquaresLevel :: proc(field: []f32, size: Vec2i, center: Vec2, radius: f32, height: f32, strength: f32, low: f32 = 0, high: f32 = 1) -> Region {
    assert(len(field) >= size.x * size.y)
    assert(radius > 0)
    region: Region = regionOf(size, center - radius, center + radius)
    if region.min.x > region.max.x { return region }
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            distance: f32 = math.hypot(f32(x) - center.x, f32(y) - center.y)
            if distance >= radius { continue }
            falloff: f32 = 1 - distance / radius
            falloff = falloff * falloff * (3 - 2 * falloff)
            // the target is smooth across the height, so the new surface does not stair step
            target: f32 = clamp((f32(y) - height) + 0.5, 0, 1) * (high - low) + low
            index: int = x + y * size.x
            field[index] += (target - field[index]) * clamp(strength * falloff, 0, 1)
        }
    }
    return region
}

// The scratch MarchingSquaresSmooth needs for a brush of this radius.
MarchingSquaresSmoothScratch :: proc(radius: f32) -> int {
    side: int = 2 * int(math.ceil(radius)) + 5
    return side * side
}

// Blurs the field under a round brush: every sample moves `strength` (0 .. 1, times the falloff) of the way to the average of its 3 x 3 neighbours, the average
// taken from the field as it was before the call (`scratch` keeps that copy, MarchingSquaresSmoothScratch(radius) entries). Rough dug edges become round.
MarchingSquaresSmooth :: proc(field: []f32, size: Vec2i, center: Vec2, radius: f32, strength: f32, scratch: []f32) -> Region {
    assert(len(field) >= size.x * size.y)
    assert(radius > 0)
    region: Region = regionOf(size, center - radius, center + radius)
    if region.min.x > region.max.x { return region }
    // a copy of the region and its one sample border, indexed from (min - 1)
    copy_min: Vec2i = {max(region.min.x - 1, 0), max(region.min.y - 1, 0)}
    copy_max: Vec2i = {min(region.max.x + 1, size.x - 1), min(region.max.y + 1, size.y - 1)}
    width: int = copy_max.x - copy_min.x + 1
    assert(len(scratch) >= width * (copy_max.y - copy_min.y + 1), "scratch is too small: MarchingSquaresSmoothScratch")
    for y in copy_min.y ..= copy_max.y {
        for x in copy_min.x ..= copy_max.x {
            scratch[(x - copy_min.x) + (y - copy_min.y) * width] = field[x + y * size.x]
        }
    }
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            distance: f32 = math.hypot(f32(x) - center.x, f32(y) - center.y)
            if distance >= radius { continue }
            falloff: f32 = 1 - distance / radius
            sum: f32
            count: f32
            for dy in -1 ..= 1 {
                for dx in -1 ..= 1 {
                    nx: int = x + dx
                    ny: int = y + dy
                    if nx < copy_min.x || ny < copy_min.y || nx > copy_max.x || ny > copy_max.y { continue }
                    sum += scratch[(nx - copy_min.x) + (ny - copy_min.y) * width]
                    count += 1
                }
            }
            index: int = x + y * size.x
            field[index] += (sum / count - field[index]) * clamp(strength * falloff, 0, 1)
        }
    }
    return region
}

// ---------------------------------------------------------------------------------------------------------------------- from tiles

// A field from a mask of tiles (`mask_size` tiles, nonzero is solid): one sample per tile corner, so the field has (width + 1) x (height + 1) samples, each the share of
// solid tiles around the corner (0, 0.25, 0.5 ... 1; tiles outside of the mask count as the nearest tile, so solid ground reaches the border). With the level 0.5 the
// outline cuts the corners of the tile blocks into slopes. Sample units are tile units: the corner between tiles (x - 1) and x is at x. Write the field with this once,
// edit it with the brushes, or call it again after a tile changed (`MarchingSquaresFromMaskIn`).
MarchingSquaresFromMask :: proc(mask: []u8, mask_size: Vec2i, field: []f32) -> Region {
    return MarchingSquaresFromMaskIn(mask, mask_size, field, {{0, 0}, {mask_size.x - 1, mask_size.y - 1}})
}

// Only the corners around the tiles in `tiles` (a region of tile coordinates, max in): what a changed tile needs. Returns the samples written.
MarchingSquaresFromMaskIn :: proc(mask: []u8, mask_size: Vec2i, field: []f32, tiles: Region) -> Region {
    assert(len(mask) >= mask_size.x * mask_size.y)
    assert(len(field) >= (mask_size.x + 1) * (mask_size.y + 1))
    region: Region = {
        {max(tiles.min.x, 0), max(tiles.min.y, 0)},
        {min(tiles.max.x + 1, mask_size.x), min(tiles.max.y + 1, mask_size.y)},
    }
    if region.min.x > region.max.x || region.min.y > region.max.y { return emptyRegion() }
    samples_width: int = mask_size.x + 1
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            total: f32
            for oy in -1 ..= 0 {
                for ox in -1 ..= 0 {
                    tx: int = clamp(x + ox, 0, mask_size.x - 1)
                    ty: int = clamp(y + oy, 0, mask_size.y - 1)
                    if mask[tx + ty * mask_size.x] != 0 { total += 0.25 }
                }
            }
            field[x + y * samples_width] = total
        }
    }
    return region
}

// ---------------------------------------------------------------------------------------------------------------------- scrolling

// A window onto a world that is larger than the field: the window moves by `shift` samples, the content moves the other way, the samples that leave are given to
// `unload` (to save them) and the new ones come from `load` (to generate or read them). Both get the index in the array (x, y) the sample has in the old (unload) or the new
// (load) position; you keep the world position of the window's corner yourself and add `shift` to it. Everything the window shows moved in the array, so every chunk is
// dirty afterwards (or shift your chunk caches by a whole number of chunks and give the window a shift of the same size). The brush and the other edits work on the
// window as before.
MarchingSquaresScroll :: proc(
    field: []f32, size: Vec2i, shift: Vec2i, user: rawptr,
    unload: proc(user: rawptr, x, y: int, value: f32), load: proc(user: rawptr, x, y: int) -> f32,
) {
    assert(len(field) >= size.x * size.y)
    if shift == {0, 0} { return }
    // the samples that will leave: the ones whose new position (index - shift) is outside of the array
    if unload != nil {
        for y in 0 ..< size.y {
            for x in 0 ..< size.x {
                nx: int = x - shift.x
                ny: int = y - shift.y
                if nx < 0 || ny < 0 || nx >= size.x || ny >= size.y {
                    unload(user, x, y, field[x + y * size.x])
                }
            }
        }
    }
    // move the content: copy in an order that never overwrites what is still to be read
    y_start, y_end, y_step: int = 0, size.y, 1
    if shift.y < 0 { y_start, y_end, y_step = size.y - 1, -1, -1 }
    for y := y_start; y != y_end; y += y_step {
        source_y: int = y + shift.y
        for x in 0 ..< size.x {
            source_x: int = x + shift.x
            inside: bool = source_x >= 0 && source_y >= 0 && source_x < size.x && source_y < size.y
            if inside {
                if shift.x >= 0 { field[x + y * size.x] = field[source_x + source_y * size.x] }
            }
        }
        if shift.x < 0 {
            for x := size.x - 1; x >= 0; x -= 1 {
                source_x: int = x + shift.x
                if source_x >= 0 && source_y >= 0 && source_y < size.y {
                    field[x + y * size.x] = field[source_x + source_y * size.x]
                }
            }
        }
    }
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            source_x: int = x + shift.x
            source_y: int = y + shift.y
            if source_x < 0 || source_y < 0 || source_x >= size.x || source_y >= size.y {
                field[x + y * size.x] = load(user, x, y) if load != nil else 0
            }
        }
    }
}
