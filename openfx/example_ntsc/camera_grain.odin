package ntsc

import "core:testing"

// The grain of a one-chip sensor (`sensor_grain` of NTSCRT). Noise is added at every photosite and put through the sensor's own colour reconstruction (the reconstruction is linear, so the picture's and
// the noise's can be made apart and added): each colour is pieced together from several photosites, so the colour noise comes out in blotches a few pixels across, which colour subsampling cannot
// average away, while the brightness grain is finer and weaker. The noise of a photosite is drawn from the row, the frame and the plane alone (the same sequence as NTSCRT), so a row of grain is made when
// the pixels stage reaches it, from the noise rows it reconstructs from; nothing but a few rows of the scratch plane of the band is used.

PHOTOSITE_NOISE :: 15.1             // code values (0 .. 255) of grain at one photosite for a noise of 100%
GRAIN_SLOT_ROWS :: 10               // rows of scratch the camcorder needs (two noise rows, the brightness, the two colour signals, the three results and the colour signals of the last two lines of each parity)
GRAIN_SLOT_PAD :: 8                 // a row of the camcorder has five more photosites than the picture has pixels

// The rows of scratch a band needs for grain (a row more than the streaks the pixels stage keeps in the first row of the scratch). A picture with fewer rows than that has plain noise, and the bands of the
// pixels stage are no smaller, so the picture does not depend on the number of threads.
grainMinRows :: proc(width: int) -> int {
    if width < 4 { return max(int) }
    return 2 + (GRAIN_SLOT_ROWS * (width + GRAIN_SLOT_PAD) + width + width - 1) / width
}

grainFits :: proc(rows: ^Rows) -> bool {
    return rows.width >= 4 && len(rows.scratch) >= rows.width + GRAIN_SLOT_ROWS * (rows.width + GRAIN_SLOT_PAD)
}

// A row of unit noise of the plane `tag`: two uniform numbers summed, scaled to a spread of one. The row's seed is hashed first, since SplitMix steps its state by the constant the row number is multiplied by
// (unhashed, each row would replay the row above a few photosites along, streaks instead of grain).
@(private="file")
grainNoise :: proc(frame, y, tag: int, out: []f32) {
    seeder: SplitMix = {(u64(frame) * 0x2545F4914F6CDD1D) ~ (u64(y) * 0x9E3779B97F4A7C15) ~ (u64(tag) * 0xD6E8FEB86659FD93)}
    rng: SplitMix = {splitNext(&seeder)}
    done: int
    done = grainNoiseWide(rng.state, out)
    rng.state += u64(2 * done) * SPLIT_GAMMA
    for x in done ..< len(out) {
        a, b: f64 = splitUnit(&rng), splitUnit(&rng)
        out[x] = f32(a + b - 1) * 2.449
    }
}

SPLIT_GAMMA :: 0x9E3779B97F4A7C15


// What the rows of scratch already hold when the next line of a band is asked for: the noise rows of the mosaic (by their row mod 3) and the colour signal of the camcorder's last lines of each parity,
// so that a line costs one new noise row (mosaic) or two (camcorder) instead of three or four. Made empty at the start of a band.
GrainState :: struct {
    noise: [3]int,
    line: [2]int,
}

grainStateNew :: proc() -> GrainState {
    return {noise = {-100, -100, -100}, line = {-100, -100}}
}

@(private="file")
grainSlot :: proc(rows: ^Rows, slot: int) -> []f32 {
    width: int = rows.width
    return rows.scratch[width + slot * (width + GRAIN_SLOT_PAD):][:width + GRAIN_SLOT_PAD]
}

// The mirrored line or column past an edge
@(private="file")
grainMirror :: proc(v, count: int) -> int {
    if v < 0 { return -v }
    if v >= count { return 2 * count - 2 - v }
    return v
}

// The grain of the webcam's mosaic at line y (`mosaic_colors` of NTSCRT): into slots 3, 4, 5 as red, green and blue
@(private="file")
grainMosaic :: proc(rows: ^Rows, state: ^GrainState, frame, y, height: int) -> [3][]f32 {
    width: int = rows.width
    site: [3][]f32
    for k in 0 ..< 3 {
        at: int = grainMirror(y - 1 + k, height)
        site[k] = grainSlot(rows, at % 3)[:width]
        if state.noise[at % 3] != at {
            grainNoise(frame, at, 1, site[k])
            state.noise[at % 3] = at
        }
    }
    out: [3][]f32 = {grainSlot(rows, 3)[:width], grainSlot(rows, 4)[:width], grainSlot(rows, 5)[:width]}
    up, mid, down: []f32 = site[0], site[1], site[2]
    even_y: bool = y % 2 == 0
    for x in 0 ..< width {
        left, right: int = grainMirror(x - 1, width), grainMirror(x + 1, width)
        even_x: bool = x % 2 == 0
        if even_x == even_y {
            cross: f32 = (mid[left] + mid[right] + up[x] + down[x]) / 4
            diagonal: f32 = (up[left] + up[right] + down[left] + down[right]) / 4
            out[1][x] = cross
            out[0][x] = mid[x] if even_x else diagonal
            out[2][x] = diagonal if even_x else mid[x]
        } else {
            across: f32 = (mid[left] + mid[right]) / 2
            along: f32 = (up[x] + down[x]) / 2
            out[1][x] = mid[x]
            out[0][x] = across if even_y else along
            out[2][x] = along if even_y else across
        }
    }
    return out
}

// One line of the camcorder: the brightness and the colour signal (2R - G or 2B - G by line) from the photosites of the line and the one below it. Even and odd lines are two exposures of their own.
@(private="file")
grainLine :: proc(rows: ^Rows, frame, y: int, luma, color: []f32) {
    width: int = rows.width
    n0, n1: []f32 = grainSlot(rows, 0)[:width + 5], grainSlot(rows, 1)[:width + 5]
    tag: int = 2 if y & 1 == 0 else 3
    grainNoise(frame, y, tag, n0)
    grainNoise(frame, y + 1, tag, n1)
    for k in 0 ..< width + 5 { n0[k] += n1[k] }
    red_line: bool = y & 3 < 2
    // the step between neighbouring photosites with the sign of its colour (the filters alternate along the line), made once so that the sums below have no branch and run on vectors; the
    // sums are the same four terms in the same order as before (a sign flip is exact)
    signed: []f32 = grainSlot(rows, 7)[:width + 4]            // a slot of the results, which are made after the two lines
    for j in 0 ..< width + 4 {
        step: f32 = n0[j + 1] - n0[j]
        signed[j] = step if ((j - 2) & 1 == 0) == red_line else -step
    }
    if luma != nil {
        for x in 0 ..< width { luma[x] = (n0[x + 1] + 2 * n0[x + 2] + n0[x + 3]) / 4 }
    }
    for x in 0 ..< width {
        acc: f32 = 1 * signed[x]
        acc += 3 * signed[x + 1]
        acc += 3 * signed[x + 2]
        acc += 1 * signed[x + 3]
        color[x] = acc / 8
    }
}

// The grain of the camcorder at line y (`complementary_colors`): red, green and blue into slots 5, 6 and 7. The colour signal the line lacks comes from the line two away in its field.
@(private="file")
grainCamcorder :: proc(rows: ^Rows, state: ^GrainState, frame, y: int) -> [3][]f32 {
    width: int = rows.width
    luma, own, other: []f32 = grainSlot(rows, 2)[:width], grainSlot(rows, 3)[:width], grainSlot(rows, 4)[:width]
    grainLine(rows, frame, y, luma, own)
    ring: []f32 = grainSlot(rows, 8 + (y & 1))[:width]
    if y >= 2 && state.line[y & 1] == y - 2 {
        copy(other, ring)
    } else {
        grainLine(rows, frame, y + 2 if y < 2 else y - 2, nil, other)
    }
    copy(ring, own)
    state.line[y & 1] = y
    out: [3][]f32 = {grainSlot(rows, 5)[:width], grainSlot(rows, 6)[:width], grainSlot(rows, 7)[:width]}
    red_line: bool = y & 3 < 2
    for x in 0 ..< width {
        cr, cb: f32 = own[x], other[x]
        if !red_line { cr, cb = other[x], own[x] }
        green: f32 = (2 * luma[x] - cr - cb) / 5
        out[1][x] = green
        out[0][x] = (cr + green) / 2
        out[2][x] = (cb + green) / 2
    }
    return out
}

// The grain of the line `y` (of `height`) of a one-chip sensor as unit red, green and blue noise; the slices stay valid until the next call
grainRow :: proc(rows: ^Rows, state: ^GrainState, sensor: CameraSensor, frame, y, height: int) -> (grain: [3][]f32, ok: bool) {
    switch sensor {
    case .THREE_CHIPS: return
    case .MOSAIC: if rows.width >= 2 && height >= 2 { return grainMosaic(rows, state, frame, y, height), true }
    case .CAMCORDER: if rows.width >= 4 && height >= 4 { return grainCamcorder(rows, state, frame, y), true }
    }
    return
}

@(test)
test_the_grain_of_a_one_chip_sensor_comes_in_blotches_and_is_the_same_for_a_frame :: proc(t: ^testing.T) {
    width, height :: 64, 32
    storage: [4 * width * height]f32
    rows: Rows = {width = width, count = height, y = storage[0:width * height], i = storage[width * height:2 * width * height], q = storage[2 * width * height:3 * width * height], scratch = storage[3 * width * height:]}
    testing.expect(t, grainFits(&rows), "the scratch plane has room")
    for sensor in ([]CameraSensor{.MOSAIC, .CAMCORDER}) {
        // the correlation of the red grain of neighbours along a row: independent specks give 0, a reconstruction from shared photosites gives a lot
        along, same: f64
        state: GrainState = grainStateNew()
        for y in 4 ..< height - 4 {
            grain, ok := grainRow(&rows, &state, sensor, 3, y, height)
            kept: [width]f32
            copy(kept[:], grain[2][:width])
            fresh: GrainState = grainStateNew()
            again, _ := grainRow(&rows, &fresh, sensor, 3, y, height)           // the rows kept from the line before are the rows made again
            for x in 0 ..< width { testing.expect_value(t, again[2][x], kept[x]) }
            grain, _ = grainRow(&rows, &state, sensor, 3, y + 0, height)   // asked again with the state it has: the same
            testing.expect(t, ok, "a one-chip sensor has grain")
            for x in 1 ..< width - 1 {
                along += f64(grain[0][x] * grain[0][x + 1])
                same += f64(grain[0][x] * grain[0][x])
            }
        }
        testing.expectf(t, along / same > 0.1, "the grain of %v has neighbours that agree: %v", sensor, along / same)
        state = grainStateNew()
        a, _ := grainRow(&rows, &state, sensor, 3, 10, height)
        first: [width]f32
        copy(first[:], a[1][:width])
        state = grainStateNew()
        b, _ := grainRow(&rows, &state, sensor, 3, 10, height)
        same_row: bool = true
        for x in 0 ..< width { if b[1][x] != first[x] { same_row = false } }
        testing.expect(t, same_row, "a frame has one grain")
        state = grainStateNew()
        c, _ := grainRow(&rows, &state, sensor, 4, 10, height)
        differs: bool
        for x in 0 ..< width { if c[1][x] != first[x] { differs = true } }
        testing.expect(t, differs, "the next frame has another")
    }
    none: GrainState = grainStateNew()
    _, ok := grainRow(&rows, &none, .THREE_CHIPS, 3, 10, height)
    testing.expect(t, !ok, "three chips have no sensor grain")
}

@(test)
test_the_pixels_stage_gives_the_same_grain_in_bands_as_in_one_piece :: proc(t: ^testing.T) {
    width, height :: 24, 40
    whole_storage, band_storage: [4 * width * height]f32
    camera: Camera = {enabled = true, saturation = 1, halo = 1, noise = 0.8, sensor = .CAMCORDER}
    meter: CameraMeter = {gain = {1, 1, 1}, noise = 0.8}
    ctx: Context = {frame = 7}
    streak: [width]f32
    for pass in 0 ..< 2 {
        storage: []f32 = whole_storage[:] if pass == 0 else band_storage[:]
        plane: int = width * height
        for k in 0 ..< plane { storage[k] = 0.4 }
        rows: Rows = {width = width, count = height, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
        if pass == 0 {
            passCameraPixels(&ctx, &rows, camera, meter, streak[:], height)
        } else {
            for part in 0 ..< 2 {
                from, to: int = height * part / 2, height * (part + 1) / 2
                band: Rows = {width = width, count = to - from, first = from, y = rows.y[from * width:to * width], i = rows.i[from * width:to * width], q = rows.q[from * width:to * width], scratch = rows.scratch[from * width:to * width]}
                passCameraPixels(&ctx, &band, camera, meter, streak[:], height)
            }
        }
    }
    same: bool = true
    changed: bool
    for k in 0 ..< 3 * width * height { if whole_storage[k] != band_storage[k] { same = false } }
    for k in 0 ..< width * height { if whole_storage[k] != 0.4 { changed = true } }
    testing.expect(t, changed, "the grain changes the picture")
    testing.expect(t, same, "two bands give the grain of one")
}

@(test)
test_the_wide_grain_numbers_are_the_scalar_ones_bit_for_bit :: proc(t: ^testing.T) {
    tag: int = 2
    for seed in ([]int{0, 1, 7, 12345, 99999}) {
        for length in ([]int{1, 3, 4, 5, 8, 31, 64, 129, 1000}) {
            wide, scalar: [1024]f32
            grainNoise(seed, seed * 3 + 1, 2, wide[:length])
            seeder: SplitMix = {(u64(seed) * 0x2545F4914F6CDD1D) ~ (u64(seed * 3 + 1) * 0x9E3779B97F4A7C15) ~ (u64(tag) * 0xD6E8FEB86659FD93)}
            rng: SplitMix = {splitNext(&seeder)}
            for x in 0 ..< length {
                a, b: f64 = splitUnit(&rng), splitUnit(&rng)
                scalar[x] = f32(a + b - 1) * 2.449
            }
            for x in 0 ..< length { testing.expectf(t, wide[x] == scalar[x], "seed %v length %v sample %v: %v against %v", seed, length, x, wide[x], scalar[x]) }
        }
    }
}
