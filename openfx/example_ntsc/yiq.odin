// The picture the effect works on: three planes (luma Y, chroma I and Q) of floats and a scratch plane, carved from one buffer the caller owns, and the way a field of the
// frame is put in them. Nothing here allocates: `WorkspaceFloats` says how many floats the buffer needs for a picture size, the caller keeps it for every frame.
package ntsc

import "core:testing"

Field :: enum {
    UPPER,              // the even rows (0, 2, 4 ...)
    LOWER,              // the odd rows
    BOTH,               // every row, one after the other
    INTERLEAVED_UPPER,  // two fields one after the other, the upper one first
    INTERLEAVED_LOWER,
}

// The field a "use field" setting makes for a frame
FieldOf :: proc(use: UseField, frame: int) -> Field {
    switch use {
    case .ALTERNATING: return .LOWER if frame & 1 == 0 else .UPPER
    case .UPPER: return .UPPER
    case .LOWER: return .LOWER
    case .BOTH: return .BOTH
    case .INTERLEAVED_UPPER: return .INTERLEAVED_UPPER
    case .INTERLEAVED_LOWER: return .INTERLEAVED_LOWER
    }
    return .BOTH
}

// How many rows of the planes a field of a picture of this height uses
FieldRows :: proc(field: Field, height: int) -> int {
    switch field {
    case .UPPER: return (height + 1) / 2
    case .LOWER: return max(height / 2, 1)
    case .BOTH, .INTERLEAVED_UPPER, .INTERLEAVED_LOWER: return height
    }
    return height
}

// The row of the planes the picture row `y` is stored in; false when the field does not use that row
FieldRowOf :: proc(field: Field, height, y: int) -> (row: int, used: bool) {
    switch field {
    case .UPPER: return y / 2, y % 2 == 0
    case .LOWER:
        if height == 1 { return 0, true }
        return y / 2, y % 2 == 1
    case .BOTH: return y, true
    case .INTERLEAVED_UPPER: return (y / 2 if y % 2 == 0 else (height + 1) / 2 + y / 2), true
    case .INTERLEAVED_LOWER: return (y / 2 if y % 2 == 1 else height / 2 + y / 2), true
    }
    return 0, false
}

// The picture row a row of the planes comes from
@(private="file")
fieldImageRow :: proc(field: Field, height, row: int) -> int {
    switch field {
    case .UPPER: return 2 * row
    case .LOWER: return min(2 * row + 1, height - 1)
    case .BOTH: return row
    case .INTERLEAVED_UPPER:
        upper: int = (height + 1) / 2
        return 2 * row if row < upper else 2 * (row - upper) + 1
    case .INTERLEAVED_LOWER:
        lower: int = height / 2
        return 2 * row + 1 if row < lower else 2 * (row - lower)
    }
    return row
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Color

// RGB (0 .. 1) to YIQ, the matrix of NTSC
RgbToYiq :: proc(r, g, b: f32) -> (y, i, q: f32) {
    return 0.299 * r + 0.587 * g + 0.114 * b,
        0.5959 * r - 0.2746 * g - 0.3213 * b,
        0.2115 * r - 0.5227 * g + 0.3112 * b
}

YiqToRgb :: proc(y, i, q: f32) -> (r, g, b: f32) {
    return y + 0.956 * i + 0.619 * q,
        y - 0.272 * i - 0.647 * q,
        y - 1.106 * i + 1.703 * q
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// The planes

Workspace :: struct {
    width, height: int,
    y, i, q, scratch: []f32,        // width * height each
    previous: [3][]f32,             // the planes of the picture before (Y, I, Q), nil unless the workspace was made with room for them: what a lost block of the compression shows
    alias: [3][]f32,                // the picture as it was before the low resolution stage, in R, G, B (nil unless made with room): the point samples of Aliasing read it
    sensed: bool,                   // the camera sensor already read the picture (before the fields were woven): the effect skips it
    mosh: MoshPlanes,               // the planes of the replay of keyframes and datamosh (nil unless made with room); `mosh.error` is what the effect adds to the picture
}

// A run of rows of the planes (a field): the passes of the effect work on one
Rows :: struct {
    width, count: int,
    first: int,                     // the row of the field this run starts at: the carrier phase and the noise of a row follow its row of the field, whatever band it is worked in
    y, i, q, scratch: []f32,
    previous: [3][]f32,
    reference: [3][]f32,            // the encoder's picture at the frame before (Video 1: blocks that did not change are skipped); nil when there is none
    alias: [3][]f32,                // the whole picture in R, G, B before the low resolution stage (Aliasing); nil when there is none
    error_whole: [3][]f32,          // the same for the whole picture (a band reads the sample a chroma cell takes its value from, which can lie above the band)
    error: [3][]f32,                // the error of the decoder's picture against the source (keyframes, datamosh), added to the decoded blocks of the compression, before its errors and display filters; nil when there is none
}

WorkspaceFloats :: proc(width, height: int, previous: bool = false, mosh: bool = false, alias: bool = false) -> int {
    planes: int = 4
    if previous || mosh { planes = 7 }
    if mosh { planes = 19 }
    if alias { planes += 3 }
    return planes * width * height
}

// The planes in `storage` (WorkspaceFloats of the size); the storage stays the caller's
WorkspaceMake :: proc(storage: []f32, width, height: int, alias: bool = false) -> Workspace {
    plane: int = width * height
    assert(len(storage) >= 4 * plane, "the storage is too small for the picture")
    storage: []f32 = storage                                   // with `alias` the last three planes are the room of Aliasing
    workspace_alias: [3][]f32
    if alias {
        assert(len(storage) >= 7 * plane, "the storage has no room for the aliasing planes")
        for p in 0 ..< 3 { workspace_alias[p] = storage[len(storage) - (3 - p) * plane:len(storage) - (2 - p) * plane] }
        storage = storage[:len(storage) - 3 * plane]
    }
    workspace: Workspace = {
        width = width, height = height,
        y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane],
    }
    workspace.alias = workspace_alias
    if len(storage) >= 19 * plane {
        for p in 0 ..< 3 {
            workspace.mosh.error[p], workspace.mosh.next[p] = storage[(7 + p) * plane:(8 + p) * plane], storage[(10 + p) * plane:(11 + p) * plane]
            workspace.mosh.before[p], workspace.mosh.now[p] = storage[(13 + p) * plane:(14 + p) * plane], storage[(16 + p) * plane:(17 + p) * plane]
        }
    }
    if len(storage) >= 7 * plane { workspace.previous = {storage[4 * plane:5 * plane], storage[5 * plane:6 * plane], storage[6 * plane:7 * plane]} }
    return workspace
}

// A band of rows of a run of rows (the part of it one thread works on)
RowsBand :: proc(rows: Rows, from, count: int) -> Rows {
    width: int = rows.width
    low, high: int = from * width, (from + count) * width
    band: Rows = {
        width = width, count = count, first = rows.first + from,
        y = rows.y[low:high], i = rows.i[low:high], q = rows.q[low:high], scratch = rows.scratch[low:high],
    }
    for plane in 0 ..< 3 {
        if rows.previous[plane] != nil { band.previous[plane] = rows.previous[plane][low:high] }
        if rows.error[plane] != nil { band.error[plane], band.error_whole[plane] = rows.error[plane][low:high], rows.error_whole[plane] }
        if rows.alias[plane] != nil { band.alias[plane] = rows.alias[plane] }          // the whole picture: the point samples read the rows around theirs
        if rows.reference[plane] != nil { band.reference[plane] = rows.reference[plane][low:high] }
    }
    return band
}

WorkspaceRows :: proc(workspace: ^Workspace, first, count: int) -> Rows {
    width: int = workspace.width
    low, high: int = first * width, (first + count) * width
    rows: Rows = {
        width = width, count = count,
        y = workspace.y[low:high], i = workspace.i[low:high], q = workspace.q[low:high], scratch = workspace.scratch[low:high],
    }
    for plane in 0 ..< 3 {
        if workspace.previous[plane] != nil { rows.previous[plane] = workspace.previous[plane][low:high] }
        if workspace.alias[plane] != nil { rows.alias[plane] = workspace.alias[plane][low:] }          // from the first row of the run to the end of the picture
        if workspace.mosh.before[plane] != nil && workspace.mosh.reference { rows.reference[plane] = workspace.mosh.before[plane][low:high] }
        if workspace.mosh.error[plane] != nil && workspace.mosh.active { rows.error[plane], rows.error_whole[plane] = workspace.mosh.error[plane][low:high], workspace.mosh.error[plane] }
    }
    return rows
}

// Puts a row of the picture (RGBA floats, width * 4) in the planes if the field uses it; returns true when it did
FieldLoadRow :: proc(workspace: ^Workspace, field: Field, y: int, rgba: []f32) -> bool {
    row, used := FieldRowOf(field, workspace.height, y)
    if !used { return false }
    width: int = workspace.width
    base: int = row * width
    for x in 0 ..< width {
        luma, in_phase, quadrature := RgbToYiq(rgba[4 * x], rgba[4 * x + 1], rgba[4 * x + 2])
        workspace.y[base + x], workspace.i[base + x], workspace.q[base + x] = luma, in_phase, quadrature
    }
    return true
}

// After the passes: the planes put in the order of the picture, a row the field did not use made from the rows around it (the average: the fields are "bobbed"). Afterwards
// every row of the picture is a row of the planes and `FieldStoreRow` reads them in order.
FieldExpand :: proc(workspace: ^Workspace, field: Field) {
    width, height: int = workspace.width, workspace.height
    count: int = FieldRows(field, height)
    planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
    switch field {
    case .BOTH:
    case .INTERLEAVED_UPPER, .INTERLEAVED_LOWER:
        // through the scratch plane: row `r` goes to its picture row
        for plane in planes {
            copy(workspace.scratch, plane)
            for r in 0 ..< height {
                y: int = fieldImageRow(field, height, r)
                copy(plane[y * width:(y + 1) * width], workspace.scratch[r * width:(r + 1) * width])
            }
        }
    case .UPPER, .LOWER:
        for plane in planes {
            // back to front: a row never moves to a smaller index, so none is overwritten before it moved
            for r := count - 1; r >= 0; r -= 1 {
                y: int = fieldImageRow(field, height, r)
                if y != r { copy(plane[y * width:(y + 1) * width], plane[r * width:(r + 1) * width]) }
            }
            for y in 0 ..< height {
                _, used := FieldRowOf(field, height, y)
                if used { continue }
                // a row the field did not use sits between two used ones, or at an end: the nearest one is copied
                has_above: bool = y - 1 >= 0
                has_below: bool = y + 1 < height
                above, below: int = y - 1, y + 1
                for x in 0 ..< width {
                    value: f32
                    switch {
                    case has_above && has_below: value = (plane[above * width + x] + plane[below * width + x]) * 0.5
                    case has_above: value = plane[above * width + x]
                    case has_below: value = plane[below * width + x]
                    case: value = plane[y * width + x]
                    }
                    plane[y * width + x] = value
                }
            }
        }
    }
}

// A row of the picture from the planes (after `FieldExpand`), RGB written into the first three floats of each pixel of `rgba`, the alpha left alone
FieldStoreRow :: proc(workspace: ^Workspace, y: int, rgba: []f32) {
    width: int = workspace.width
    base: int = y * width
    for x in 0 ..< width {
        r, g, b := YiqToRgb(workspace.y[base + x], workspace.i[base + x], workspace.q[base + x])
        rgba[4 * x], rgba[4 * x + 1], rgba[4 * x + 2] = r, g, b
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
near :: proc(a, b: f32, tolerance: f32 = 1e-4) -> bool {
    return abs(a - b) <= tolerance
}

@(test)
test_the_color_matrices_go_there_and_back :: proc(t: ^testing.T) {
    for color in ([?][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0.2, 0.5, 0.9}, {1, 1, 1}}) {
        y, i, q := RgbToYiq(color[0], color[1], color[2])
        r, g, b := YiqToRgb(y, i, q)
        testing.expect(t, near(r, color[0], 2e-3) && near(g, color[1], 2e-3) && near(b, color[2], 2e-3), "the round trip gives the color back")
    }
    y, i, q := RgbToYiq(0.4, 0.4, 0.4)
    testing.expect(t, near(y, 0.4) && near(i, 0, 1e-3) && near(q, 0, 1e-3), "a grey has no chroma")
}

// A picture of `height` rows of one grey level per row (the row number / 10), through the fields and back
@(private="file")
roundTrip :: proc(t: ^testing.T, field: Field, height: int) -> [16]f32 {
    width :: 2
    storage: [4 * width * 16]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, height)
    row: [width * 4]f32
    for y in 0 ..< height {
        for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = f32(y) / 10, f32(y) / 10, f32(y) / 10, 1 }
        FieldLoadRow(&workspace, field, y, row[:])
    }
    FieldExpand(&workspace, field)
    result: [16]f32
    for y in 0 ..< height {
        FieldStoreRow(&workspace, y, row[:])
        result[y] = row[0]
    }
    return result
}

@(test)
test_the_fields_put_the_rows_in_the_planes_and_back_in_order :: proc(t: ^testing.T) {
    testing.expect_value(t, FieldRows(.UPPER, 5), 3)
    testing.expect_value(t, FieldRows(.LOWER, 5), 2)
    testing.expect_value(t, FieldRows(.LOWER, 1), 1)
    // both and interleaved give the picture back as it was
    for field in ([?]Field{.BOTH, .INTERLEAVED_UPPER, .INTERLEAVED_LOWER}) {
        for height in 1 ..= 7 {
            result: [16]f32 = roundTrip(t, field, height)
            for y in 0 ..< height { testing.expectf(t, near(result[y], f32(y) / 10, 1e-3), "%v height %d row %d: %v", field, height, y, result[y]) }
        }
    }
    // the upper field keeps the even rows and makes the odd ones from their neighbors: 0, (0+2)/2, 2, (2+4)/2, 4 ...
    upper: [16]f32 = roundTrip(t, .UPPER, 5)
    for expected, y in ([5]f32{0, 0.1, 0.2, 0.3, 0.4}) { testing.expectf(t, near(upper[y], expected, 1e-3), "upper row %d: %v", y, upper[y]) }
    // the lower field keeps the odd rows: row 0 has nothing above, it takes row 1; the last even row takes the odd row above it
    lower: [16]f32 = roundTrip(t, .LOWER, 5)
    for expected, y in ([5]f32{0.1, 0.1, 0.2, 0.3, 0.3}) { testing.expectf(t, near(lower[y], expected, 1e-3), "lower row %d: %v", y, lower[y]) }
}
