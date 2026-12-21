package isosurface3d

// More ways to edit the field than the ball brush: a box, a level, a blur. They work like their 2D counterparts in `marching_squares`; each returns the samples it touched
// (to give to IsoSurfaceMarkDirty). The ground of Level is below `height` along y, as the demo and a side view have it.

import "core:math"

@(private)
regionOf :: proc(size: Vec3i, low, high: Vec3) -> Region {
    region: Region
    for axis in 0 ..< 3 {
        region.min[axis] = max(int(math.floor(low[axis])), 0)
        region.max[axis] = min(int(math.ceil(high[axis])), size[axis] - 1)
        if region.min[axis] > region.max[axis] { return {{0, 0, 0}, {-1, -1, -1}} }
    }
    return region
}

// A box (`low` to `high`, corners in sample units) pushed to `value`, with a soft edge of `soft` samples around it (0: the samples inside only): a room dug out or a
// platform built. The weight is 1 inside and falls to 0 over `soft`, the sample moves that fraction of the way to `value`. With `materials`, a box that builds
// (`value` above the sample) lays `material` where it raised a sample.
IsoSurfaceSetBox :: proc(field: []f32, size: Vec3i, low, high: Vec3, value: f32, soft: f32 = 0, materials: []u8 = nil, material: u8 = 0) -> Region {
    assert(len(field) >= size.x * size.y * size.z)
    region: Region = regionOf(size, low - soft, high + soft)
    if region.min.x > region.max.x { return region }
    for z in region.min.z ..= region.max.z {
        for y in region.min.y ..= region.max.y {
            for x in region.min.x ..= region.max.x {
                point: Vec3 = {f32(x), f32(y), f32(z)}
                outside: Vec3 = {max(low.x - point.x, 0, point.x - high.x), max(low.y - point.y, 0, point.y - high.y), max(low.z - point.z, 0, point.z - high.z)}
                distance: f32 = math.sqrt(outside.x * outside.x + outside.y * outside.y + outside.z * outside.z)
                weight: f32 = 1
                if distance > 0 {
                    if soft <= 0 || distance >= soft { continue }
                    weight = 1 - distance / soft
                    weight = weight * weight * (3 - 2 * weight)
                }
                index: int = sampleIndex(size, x, y, z)
                if materials != nil && value > field[index] && weight > 0 { materials[index] = material }
                field[index] += (value - field[index]) * weight
            }
        }
    }
    return region
}

// Levels the ground to a height (y of the surface, ground below): within the radius of `center` the samples above `height` are pushed towards `low` (empty) and the ones
// below towards `high` (solid) by `strength` times the falloff of a soft ball. A building site: dig the hill, fill the hole, in one stroke. With `materials`, the samples
// it raised get `material`.
IsoSurfaceLevel :: proc(
    field: []f32, size: Vec3i, center: Vec3, radius: f32, height: f32, strength: f32, low: f32 = 0, high: f32 = 1, materials: []u8 = nil, material: u8 = 0,
) -> Region {
    assert(len(field) >= size.x * size.y * size.z)
    assert(radius > 0)
    region: Region = regionOf(size, center - radius, center + radius)
    if region.min.x > region.max.x { return region }
    for z in region.min.z ..= region.max.z {
        for y in region.min.y ..= region.max.y {
            for x in region.min.x ..= region.max.x {
                distance: f32 = math.sqrt(distanceSquared({f32(x), f32(y), f32(z)}, center))
                if distance >= radius { continue }
                falloff: f32 = 1 - distance / radius
                falloff = falloff * falloff * (3 - 2 * falloff)
                // the target is smooth across the height, so the new surface does not stair step
                target: f32 = clamp((height - f32(y)) + 0.5, 0, 1) * (high - low) + low
                index: int = sampleIndex(size, x, y, z)
                weight: f32 = clamp(strength * falloff, 0, 1)
                if materials != nil && target > field[index] && weight > 0 { materials[index] = material }
                field[index] += (target - field[index]) * weight
            }
        }
    }
    return region
}

// The scratch IsoSurfaceSmooth needs for a brush of this radius.
IsoSurfaceSmoothScratch :: proc(radius: f32) -> int {
    side: int = 2 * int(math.ceil(radius)) + 5
    return side * side * side
}

// Blurs the field under a round brush: every sample moves `strength` (0 .. 1, times the falloff) of the way to the average of its 3 x 3 x 3 neighbours, the average taken from
// the field as it was before the call (`scratch` keeps that copy, IsoSurfaceSmoothScratch(radius) entries). Rough dug edges become round.
IsoSurfaceSmooth :: proc(field: []f32, size: Vec3i, center: Vec3, radius: f32, strength: f32, scratch: []f32) -> Region {
    assert(len(field) >= size.x * size.y * size.z)
    assert(radius > 0)
    region: Region = regionOf(size, center - radius, center + radius)
    if region.min.x > region.max.x { return region }
    // a copy of the region and its one sample border
    copy_min: Vec3i
    copy_max: Vec3i
    for axis in 0 ..< 3 {
        copy_min[axis] = max(region.min[axis] - 1, 0)
        copy_max[axis] = min(region.max[axis] + 1, size[axis] - 1)
    }
    width: int = copy_max.x - copy_min.x + 1
    height: int = copy_max.y - copy_min.y + 1
    assert(len(scratch) >= width * height * (copy_max.z - copy_min.z + 1), "scratch is too small: IsoSurfaceSmoothScratch")
    for z in copy_min.z ..= copy_max.z {
        for y in copy_min.y ..= copy_max.y {
            for x in copy_min.x ..= copy_max.x {
                scratch[(x - copy_min.x) + (y - copy_min.y) * width + (z - copy_min.z) * width * height] = field[sampleIndex(size, x, y, z)]
            }
        }
    }
    for z in region.min.z ..= region.max.z {
        for y in region.min.y ..= region.max.y {
            for x in region.min.x ..= region.max.x {
                distance: f32 = math.sqrt(distanceSquared({f32(x), f32(y), f32(z)}, center))
                if distance >= radius { continue }
                falloff: f32 = 1 - distance / radius
                sum: f32
                count: f32
                for dz in -1 ..= 1 {
                    for dy in -1 ..= 1 {
                        for dx in -1 ..= 1 {
                            nx, ny, nz := x + dx, y + dy, z + dz
                            if nx < copy_min.x || ny < copy_min.y || nz < copy_min.z || nx > copy_max.x || ny > copy_max.y || nz > copy_max.z { continue }
                            sum += scratch[(nx - copy_min.x) + (ny - copy_min.y) * width + (nz - copy_min.z) * width * height]
                            count += 1
                        }
                    }
                }
                index: int = sampleIndex(size, x, y, z)
                field[index] += (sum / count - field[index]) * clamp(strength * falloff, 0, 1)
            }
        }
    }
    return region
}
