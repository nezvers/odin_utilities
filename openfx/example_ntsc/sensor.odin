package ntsc

import "core:math"
import "core:testing"

// The sensor of the camera (the Sensor knob of NTSCRT): three chips read red, green and blue everywhere (the picture as it is); one chip with a mosaic of red, green and blue filters (a webcam) reads one
// colour at each pixel and guesses the other two from the neighbours; one chip with cyan, yellow, magenta and green filters read two rows at a time (a 90s camcorder) carries the colour as two signals
// on alternate lines, so every line borrows half its colour from the line two rows up. The false colour, the zipper at edges and the colour that lags a line are what the arithmetic gives, nothing is added.
// It runs before the pixels stage (NTSCRT senses, then the camera works on what was sensed); the sensor noise goes through the same reconstruction (camera_grain.odin). The arithmetic is the one of NTSCRT, in floats; the rows are the rows of the field.

CameraSensor :: enum { THREE_CHIPS, MOSAIC, CAMCORDER }

SENSOR_MIN_ROWS :: 16                   // the row buffers live in the scratch plane: a smaller picture is left alone

// The planes of a row as linear (camcorder) or plain (mosaic) RGB into three buffers
@(private="file")
sensorLoad :: proc(rows: ^Rows, y: int, out: [][]f32, linear: bool, table: ^[SENSOR_TABLE + 1]f32 = nil) {
    width: int = rows.width
    for x in 0 ..< width {
        k: int = y * width + x
        r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
        if linear { r, g, b = sensorLookup(table, r), sensorLookup(table, g), sensorLookup(table, b) }
        out[0][x], out[1][x], out[2][x] = r, g, b
    }
}

@(private="file")
sensorToLinear :: proc(v: f32) -> f32 { return math.pow(clamp(v, 0, 1), 2.2) }

// The same through a table with linear interpolation: the curve is smooth on 0 .. 1 (the error of 4096 steps is below 1e-6), and a power is the most expensive thing the camcorder does per pixel
SENSOR_TABLE :: 4096

@(private="file")
sensorTable :: proc(table: ^[SENSOR_TABLE + 1]f32) { for k in 0 ..= SENSOR_TABLE { table[k] = sensorToLinear(f32(k) / SENSOR_TABLE) } }

@(private="file")
sensorGammaTable :: proc(table: ^[SENSOR_TABLE + 1]f32) { for k in 0 ..= SENSOR_TABLE { table[k] = sensorToGamma(f32(k * k) / (SENSOR_TABLE * SENSOR_TABLE)) } }

// The way back, tabulated over the square root of the value: v^(1/2.2) is steep at 0, but as a function of sqrt(v) it has a finite slope everywhere (the error is below 1e-4, under a level of 8 bits)
@(private="file")
sensorGammaLookup :: proc(table: ^[SENSOR_TABLE + 1]f32, v: f32) -> f32 {
    return sensorLookup(table, math.sqrt(clamp(v, 0, 1)))
}

@(private="file")
sensorLookup :: proc(table: ^[SENSOR_TABLE + 1]f32, v: f32) -> f32 {
    at: f32 = clamp(v, 0, 1) * SENSOR_TABLE
    k: int = min(int(at), SENSOR_TABLE - 1)
    return table[k] + (table[k + 1] - table[k]) * (at - f32(k))
}

@(private="file")
sensorToGamma :: proc(v: f32) -> f32 { return math.pow(clamp(v, 0, 1), 1 / 2.2) }

@(private="file")
sensorStore :: proc(rows: ^Rows, y, x: int, r, g, b: f32) {
    k: int = y * rows.width + x
    rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(r, g, b)
}

// The mirrored neighbour past an edge (it keeps its own colour)
@(private="file")
sensorMirror :: proc(v, count: int) -> int {
    if v < 0 { return -v }
    if v >= count { return 2 * count - 2 - v }
    return v
}

// The work of a band of lines: 16 rows of the scratch plane of its own (row buffers) so that the bands do not meet
SENSOR_BAND_ROWS :: 16

SensorJob :: struct {
    rows: ^Rows,
    sensor: CameraSensor,
    parts: int,
    pass: int,                                  // the camcorder has two passes
    table, gamma: ^[SENSOR_TABLE + 1]f32,
}

// The lines of band `part` of `parts` (whole lines of the field)
@(private="file")
sensorBand :: proc(count, part, parts: int) -> (a, b: int) { return count * part / parts, count * (part + 1) / parts }

@(private="file")
sensorBuffer :: proc(rows: ^Rows, part, slot: int) -> []f32 {
    width: int = rows.width
    return rows.scratch[(part * SENSOR_BAND_ROWS + slot) * width:(part * SENSOR_BAND_ROWS + slot + 1) * width]
}

// The webcam's mosaic: red and green on even lines, green and blue on odd ones. A red or blue pixel takes green from the four beside it and the other colour from the four diagonals; a green pixel
// takes red and blue from the two beside it along the row or the column. A band reads the original rows above and below it from copies made before any band ran (`sensorPrepare`).
@(private="file")
sensorMosaicBand :: proc(job: ^SensorJob, part: int) {
    rows: ^Rows = job.rows
    width, count: int = rows.width, rows.count
    a, b: int = sensorBand(count, part, job.parts)
    // the original rows y-1, y and y+1 (the row above is kept before it is overwritten): three buffers of three rows at slots 0 .. 8; the copies of the neighbours of the band at 9 .. 14
    buffers: [3][3][]f32
    for k in 0 ..< 3 { for c in 0 ..< 3 { buffers[k][c] = sensorBuffer(rows, part, k * 3 + c) } }
    edge_above, edge_below: [3][]f32
    for c in 0 ..< 3 { edge_above[c], edge_below[c] = sensorBuffer(rows, part, 9 + c), sensorBuffer(rows, part, 12 + c) }
    above, here, below: int = 0, 1, 2
    for c in 0 ..< 3 { copy(buffers[above][c], edge_above[c]) }
    for y in a ..< b {
        sensorLoad(rows, y, buffers[here][:], false)
        if y + 1 < b {
            sensorLoad(rows, y + 1, buffers[below][:], false)
        } else if b < count {
            for c in 0 ..< 3 { copy(buffers[below][c], edge_below[c]) }
        } else {
            for c in 0 ..< 3 { copy(buffers[below][c], buffers[above][c]) }       // past the last line: the line above, as it was (mirrored)
        }
        up, down := buffers[above], buffers[below]
        mid := buffers[here]
        for x in 0 ..< width {
            left, right: int = sensorMirror(x - 1, width), sensorMirror(x + 1, width)
            even_x, even_y: bool = x % 2 == 0, y % 2 == 0
            r, g, bl: f32
            if even_x == even_y {
                own: int = 0 if even_x else 2
                other: int = 2 if even_x else 0
                g = (mid[1][left] + mid[1][right] + up[1][x] + down[1][x]) * 0.25
                diagonal: f32 = (up[other][left] + up[other][right] + down[other][left] + down[other][right]) * 0.25
                mine: f32 = mid[own][x]
                if even_x { r, bl = mine, diagonal } else { r, bl = diagonal, mine }
            } else {
                g = mid[1][x]
                across_channel: int = 0 if even_y else 2
                along_channel: int = 2 if even_y else 0
                across: f32 = (mid[across_channel][left] + mid[across_channel][right]) * 0.5
                along: f32 = (up[along_channel][x] + down[along_channel][x]) * 0.5
                if even_y { r, bl = across, along } else { r, bl = along, across }
            }
            sensorStore(rows, y, x, r, g, bl)
        }
        // the next line above is this original line
        above, here = here, above
    }
}

// What a band needs of its neighbours, copied before any band writes (the planes of the neighbour lines are overwritten by the band beside it): for the mosaic the original lines above and below the
// band (mirrored at the picture's edges); for the camcorder the linear row below the band (pass 0), or the colour lines two and one above it (pass 1, after the first pass)
@(private="file")
sensorPrepare :: proc(job: ^SensorJob) {
    rows: ^Rows = job.rows
    width, count: int = rows.width, rows.count
    for part in 0 ..< job.parts {
        a, b: int = sensorBand(count, part, job.parts)
        switch job.sensor {
        case .THREE_CHIPS:
        case .MOSAIC:
            above, below: [3][]f32
            for c in 0 ..< 3 { above[c], below[c] = sensorBuffer(rows, part, 9 + c), sensorBuffer(rows, part, 12 + c) }
            sensorLoad(rows, a - 1 if a > 0 else 1, above[:], false)
            sensorLoad(rows, b if b < count else count - 2, below[:], false)
        case .CAMCORDER:
            if job.pass == 0 {
                edge: [3][]f32
                for c in 0 ..< 3 { edge[c] = sensorBuffer(rows, part, 11 + c) }
                sensorLoad(rows, min(b, count - 1), edge[:], true, job.table)
            } else if a >= 2 {
                // the colour signal of the lines a - 2 and a - 1 sits in the first plane of the line after pass 0 (the ring slots they have in the band)
                for line in a - 2 ..< a { copy(sensorBuffer(rows, part, (line % 3 + 3) % 3), rows.i[line * width:(line + 1) * width]) }
            }
        }
    }
}

@(private="file")
sensorBody :: proc(part, parts: int, arg: rawptr) {
    job: ^SensorJob = cast(^SensorJob)arg
    switch job.sensor {
    case .THREE_CHIPS:
    case .MOSAIC: sensorMosaicBand(job, part)
    case .CAMCORDER: sensorCamcorderBand(job, part)
    }
}

// What the photosite at column x of line y reads of linear red, green and blue
@(private="file")
sensorSite :: proc(x, y: int, r, g, b: f32) -> f32 {
    even_x: bool = x & 1 == 0
    switch y & 3 {
    case 0, 2: return g + b if even_x else r + g        // cyan, yellow
    case 1: return g if even_x else r + b               // green, magenta
    }
    return r + b if even_x else g                       // magenta, green
}

// The camcorder's complementary filters (cyan, yellow, magenta, green) read two rows at a time, summed. Along a summed line the pixels alternate between two sums: their average is the brightness,
// their difference one colour-difference signal (2R - G on one line, 2B - G on the next); each line has only one of the two and takes the other from the line two rows away in its field.
// Pass 0 makes the brightness and the colour signal of every line of the band (in the planes of the line, which the line below only reads one row further down), pass 1 the colour.
@(private="file")
sensorCamcorderBand :: proc(job: ^SensorJob, part: int) {
    rows: ^Rows = job.rows
    width, count: int = rows.width, rows.count
    a, b: int = sensorBand(count, part, job.parts)
    ring: [3][]f32                                          // the colour signal of the last lines (before they are overwritten by the result): slots 0 .. 2
    for slot in 0 ..< 3 { ring[slot] = sensorBuffer(rows, part, slot) }
    if job.pass == 0 {
        lin: [2][3][]f32                                    // the rows y and y + 1: slots 3 .. 8
        for pair in 0 ..< 2 { for c in 0 ..< 3 { lin[pair][c] = sensorBuffer(rows, part, 3 + pair * 3 + c) } }
        sums: []f32 = rows.scratch[(part * SENSOR_BAND_ROWS + 9) * width:][:width + 5]       // width + 5 columns: the row 9 and the start of row 10
        edge: [3][]f32                                      // the linear row below the band, copied before the bands ran: slots 11 .. 13
        for c in 0 ..< 3 { edge[c] = sensorBuffer(rows, part, 11 + c) }
        sensorLoad(rows, a, lin[0][:], true, job.table)
        for y in a ..< b {
            // the row below becomes the row of the next line: it is read once (the planes of the row above are written over, the copy stays)
            if y + 1 < b {
                sensorLoad(rows, y + 1, lin[1][:], true, job.table)
            } else if b < count {
                for c in 0 ..< 3 { copy(lin[1][c], edge[c]) }
            } else {
                for c in 0 ..< 3 { copy(lin[1][c], lin[0][c]) }       // the last line pairs with itself
            }
            for k in 0 ..< width + 5 {
                x: int = k - 2
                cx: int = clamp(x, 0, width - 1)
                sums[k] = sensorSite(x, y, lin[0][0][cx], lin[0][1][cx], lin[0][2][cx]) + sensorSite(x, y + 1, lin[1][0][cx], lin[1][1][cx], lin[1][2][cx])
            }
            red_line: bool = y & 3 < 2
            for x in 0 ..< width {
                k: int = x + 2
                luma: f32 = (sums[k - 1] + 2 * sums[k] + sums[k + 1]) * 0.25
                acc: f32
                taps: [4]f32 = {1, 3, 3, 1}
                for t in 0 ..< 4 {
                    j: int = k - 2 + t
                    step: f32 = sums[j + 1] - sums[j]
                    acc += taps[t] * (step if ((j - 2) & 1 == 0) == red_line else -step)
                }
                rows.y[y * width + x], rows.i[y * width + x] = luma, acc * 0.125
            }
            lin[0], lin[1] = lin[1], lin[0]
        }
        return
    }
    // the colour a line lacks comes from the line two rows away in its field (the line two rows below for the first two); the lines before the band are in the ring, copied before the band started
    for y in a ..< b {
        red_line: bool = y & 3 < 2
        from: int = y - 2 if y >= 2 else y + 2
        for x in 0 ..< width {
            own: f32 = rows.i[y * width + x]
            other: f32 = ring[from % 3][x] if y >= 2 else rows.i[from * width + x]
            luma: f32 = rows.y[y * width + x]
            ring[y % 3][x] = own
            cr, cb: f32 = own, other
            if !red_line { cr, cb = other, own }
            green: f32 = (2 * luma - cr - cb) / 5
            sensorStore(rows, y, x, sensorGammaLookup(job.gamma, (cr + green) / 2), sensorGammaLookup(job.gamma, green), sensorGammaLookup(job.gamma, (cb + green) / 2))
        }
    }
}

// The sensor of the settings on the whole field, in bands of lines over the runner
passCameraSensor :: proc(rows: ^Rows, sensor: CameraSensor, runner: Runner = {}) {
    width, count: int = rows.width, rows.count
    if sensor == .THREE_CHIPS || width < 8 || count < SENSOR_MIN_ROWS { return }
    table, gamma: [SENSOR_TABLE + 1]f32
    if sensor == .CAMCORDER { sensorTable(&table); sensorGammaTable(&gamma) }
    job: SensorJob = {rows = rows, sensor = sensor, parts = clamp(min(runner.parts, count / SENSOR_BAND_ROWS), 1, 64), table = &table, gamma = &gamma}
    run :: proc(runner: Runner, job: ^SensorJob) {
        if runner.run == nil || job.parts <= 1 { for part in 0 ..< job.parts { sensorBody(part, job.parts, job) } } else { runner.run(runner.user, job.parts, sensorBody, job) }
    }
    sensorPrepare(&job)
    run(runner, &job)
    if sensor == .CAMCORDER {
        job.pass = 1
        sensorPrepare(&job)
        run(runner, &job)
    }
}

@(private="file")
sensorTestRows :: proc(storage: []f32, width, count: int) -> Rows {
    plane: int = width * count
    return {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
}

@(test)
test_a_flat_picture_stays_flat_through_every_sensor :: proc(t: ^testing.T) {
    width, count :: 16, 16
    for sensor in ([]CameraSensor{.MOSAIC, .CAMCORDER}) {
        storage: [4 * width * count]f32
        rows: Rows = sensorTestRows(storage[:], width, count)
        grey, _, _ := RgbToYiq(0.5, 0.5, 0.5)
        for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = grey, 0, 0 }
        passCameraSensor(&rows, sensor)
        worst: f32
        for k in 0 ..< width * count { worst = max(worst, abs(rows.y[k] - rows.y[0]), abs(rows.i[k]), abs(rows.q[k])) }
        testing.expect(t, abs(rows.y[0] - grey) < 0.02 && worst < 0.02, "grey stays grey")
    }
}

@(test)
test_an_edge_picks_up_false_colour_on_one_chip :: proc(t: ^testing.T) {
    width, count :: 16, 16
    for sensor in ([]CameraSensor{.MOSAIC, .CAMCORDER}) {
        storage: [4 * width * count]f32
        rows: Rows = sensorTestRows(storage[:], width, count)
        for y in 0 ..< count { for x in 0 ..< width {
            v: f32 = 0.1 if x < width / 2 else 0.9                  // a grey vertical edge
            rows.y[y * width + x], rows.i[y * width + x], rows.q[y * width + x] = RgbToYiq(v, v, v)
        } }
        passCameraSensor(&rows, sensor)
        colour: f32
        for k in 0 ..< width * count { colour = max(colour, abs(rows.i[k]), abs(rows.q[k])) }
        testing.expect(t, colour > 0.01, "the edge has colour that was not in the picture")
    }
}

@(test)
test_white_stays_white :: proc(t: ^testing.T) {
    width, count :: 16, 16
    for sensor in ([]CameraSensor{.MOSAIC, .CAMCORDER}) {
        storage: [4 * width * count]f32
        rows: Rows = sensorTestRows(storage[:], width, count)
        white, _, _ := RgbToYiq(1, 1, 1)
        for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = white, 0, 0 }
        passCameraSensor(&rows, sensor)
        testing.expect(t, abs(rows.y[5 * width + 5] - white) < 0.02, "white stays white")
    }
}

@(private="file")
sensorSequential :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    for part in 0 ..< parts { body(part, parts, arg) }              // one after the other: a band that read what the band before it wrote would show
}

@(test)
test_bands_of_lines_give_the_picture_of_one_band :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 24, 80
    for sensor in ([]CameraSensor{.MOSAIC, .CAMCORDER}) {
        results: [2][]f32
        for variant in 0 ..< 2 {
            storage: []f32 = make([]f32, 4 * width * count)
            rows: Rows = sensorTestRows(storage, width, count)
            state: u32 = 3
            for k in 0 ..< width * count {
                state = state * 1664525 + 1013904223
                v: f32 = f32(state >> 8) / f32(1 << 24)
                rows.y[k], rows.i[k], rows.q[k] = v, 0.2 * (v - 0.5), 0.1 * (0.5 - v)
            }
            runner: Runner = {parts = 1}
            if variant == 1 { runner = {parts = 5, run = sensorSequential} }
            passCameraSensor(&rows, sensor, runner)
            results[variant] = make([]f32, 3 * width * count)
            copy(results[variant], storage[:3 * width * count])
        }
        testing.expectf(t, slice_equal(results[0], results[1]), "%v: five bands give the picture of one", sensor)
    }
}

@(private="file")
slice_equal :: proc(a, b: []f32) -> bool {
    for k in 0 ..< len(a) { if a[k] != b[k] { return false } }
    return len(a) == len(b)
}
