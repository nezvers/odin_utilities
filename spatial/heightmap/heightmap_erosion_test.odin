#+build !js
package heightmap

import "core:math"
import "core:testing"

@(private = "file")
hills :: proc(map_: ^Heightmap, store: []f32, size: int) {
    HeightmapInit(map_, store, size, size, 2)
    for iz in 0 ..< size {
        for ix in 0 ..< size {
            x, z: f32 = f32(ix), f32(iz)
            map_.heights[iz * size + ix] = 12 * (math.sin(x * 0.21) * math.cos(z * 0.17) + 0.5 * math.sin(x * 0.53 + z * 0.41)) + x * 0.1 + 20
        }
    }
    HeightmapRefresh(map_)
}

@(private = "file")
total :: proc(map_: ^Heightmap) -> f64 {
    sum: f64
    for h in map_.heights { sum += f64(h) }
    return sum
}

@(test)
test_hydraulic_erosion_keeps_the_total_and_is_repeatable :: proc(t: ^testing.T) {
    store_a, store_b: [96 * 96]f32
    a, b: Heightmap
    hills(&a, store_a[:], 96)
    hills(&b, store_b[:], 96)
    before: f64 = total(&a)
    HeightmapErodeHydraulic(&a, 20000, 5)
    HeightmapErodeHydraulic(&b, 20000, 5)
    testing.expectf(t, abs(total(&a) - before) < before * 1e-5, "the total moved from %v to %v", before, total(&a))
    same: bool = true
    changed: int
    for i in 0 ..< len(store_a) {
        if store_a[i] != store_b[i] { same = false }
    }
    testing.expect(t, same, "the same seed must rain the same")
    hills(&b, store_b[:], 96)
    for i in 0 ..< len(store_a) {
        if abs(store_a[i] - store_b[i]) > 1e-3 { changed += 1 }
        testing.expect(t, !math.is_nan(store_a[i]) && abs(store_a[i]) < 1e4)
    }
    testing.expect(t, changed > 500, "the rain should have moved earth")
    // another seed rains elsewhere
    hills(&b, store_b[:], 96)
    HeightmapErodeHydraulic(&b, 20000, 6)
    differs: bool
    for i in 0 ..< len(store_a) { if store_a[i] != store_b[i] { differs = true } }
    testing.expect(t, differs)
}

@(test)
test_hydraulic_erosion_wears_a_peak_down_and_fills_below :: proc(t: ^testing.T) {
    store: [64 * 64]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 64, 64, 1)
    // one cone, flat ground around it
    for iz in 0 ..< 64 {
        for ix in 0 ..< 64 {
            d: f32 = math.sqrt(f32((ix - 32) * (ix - 32) + (iz - 32) * (iz - 32)))
            map_.heights[iz * 64 + ix] = max(0, 20 - d * 1.2)
        }
    }
    HeightmapRefresh(&map_)
    peak: f32 = map_.high
    HeightmapErodeHydraulic(&map_, 60000, 9)
    testing.expectf(t, map_.high < peak - 0.5, "the peak stayed at %v of %v", map_.high, peak)
    // the silt came to rest below: the ground at the foot of the cone is higher than it was
    raised: int
    for iz in 0 ..< 64 { for ix in 0 ..< 64 { if map_.heights[iz * 64 + ix] > 0.05 && math.sqrt(f32((ix - 32) * (ix - 32) + (iz - 32) * (iz - 32))) > 17 { raised += 1 } } }
    testing.expect(t, raised > 20, "the silt should settle around the cone")
}
