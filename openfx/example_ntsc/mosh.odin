package ntsc

// Keyframes, datamosh and added motion: the part of the Digital video stage of NTSCRT that lives in time. A codec with keyframes sends a whole picture only every so often; between them each
// block is sent as "the picture before, moved by this vector, plus a correction". The encoder corrects against what it sent, so the decoder's picture follows the source; what the encoder does not
// know is what happened to the decoder: a lost block patched from the last picture, a keyframe that never arrived (datamosh), motion it was told about that never happened (added motion). Those
// differences, the error E of the decoder's picture against the source, are carried along by the motion vectors from frame to frame until a keyframe gets through.
//
// Here the error is found again for every frame, from the last keyframe the decoder received (NTSCRT does the same: "a given frame always looks the same"): `MoshReplay` fetches the source
// frames from there to this one through a callback, finds the vectors of every block (a diamond search on the luma), and carries E forward:
//   an ordinary frame        E(x) = E_before(x + v)                          the error moves with the picture
//   a lost block             E(x) = E_before(x) + before(x) - now(x)         the decoder repeats its last picture there
//   a thrown away keyframe,  E(x) = (E_before + before)(x + v) - now(x)     the old picture is moved by the new motion and nothing corrects it
//   added motion
// The picture shown is the one coded as usual plus E. Memory: twelve planes of the picture, only while this is on; time: the vectors of every frame from the keyframe, so a long interval at a high
// resolution is slow (at most MOSH_MAX_FRAMES frames are replayed: older errors are taken as repaired).

import "core:math"
import "core:testing"

MOSH_BLOCK :: 16                        // the blocks of the motion search (macroblocks)
MOSH_RANGE :: 16                        // how far a vector reaches, in pixels
MOSH_MAX_FRAMES :: 96
MOSH_START_STEP :: 32               // a capped start moves in steps of this many frames: a replay that goes frame by frame resumes (MoshCache) between the steps instead of starting over every frame
MOSH_STILL_BIAS :: 48                   // keeps a still block still: a vector must beat zero by this much of a 16 x 16 block

MoshMotion :: enum u8 {
    NONE,
    PAN,
    TILT,
    ZOOM,
    SWIRL,
}

// The planes the replay works in (all of the size of the picture) and what it shares with the passes after it
MoshPlanes :: struct {
    error: [3][]f32,                    // E of the frame, the result
    next: [3][]f32,
    before: [3][]f32,                   // the source frame before
    now: [3][]f32,                      // the source frame
    active: bool,                       // the replay ran and `error` holds its result
    reference: bool,                    // the replay of Video 1 ran and `before` holds the picture its encoder had at the frame before (the blocks that did not change are not sent)
}

// Gives the planes of the source frame `frame` (in the order of the picture rows the effect works in); false when the host cannot
MoshLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool

// The frames between keyframes (0: no keyframes, every frame is coded alone)
MoshInterval :: proc(seconds: f32, frame_rate: f64) -> int {
    if seconds <= 0 { return 0 }
    return max(2, int(math.round(f64(seconds) * frame_rate)))
}

// Whether the decoder holds at `frame` (a hold from code, see Compression.hold): its picture is the one before moved by the motion of the source, nothing corrects it. The frame the hold
// starts at shows its own picture (that is the smear buffer), the frame it ends at is a whole picture again.
MoshHeld :: proc(comp: Compression, frame: int) -> bool {
    return comp.hold && frame > comp.hold_from && (comp.hold_until <= 0 || frame < comp.hold_until)
}

// Whether the keyframe numbered `index` is thrown away; the first is never
MoshDropsKey :: proc(index: int, amount: f32) -> bool {
    if amount <= 0 || index <= 0 { return false }
    rng: Rng = RngMix({0xDA7A}, u64(index) * 0xD1B54A32D192ED03)
    return RngFloat(&rng) < amount
}

// Whether `frame` opens a group of pictures: a keyframe arrives whole (NTSCRT: "streams protect them"), so no block of it is lost, and a thrown away one is not decoded at all. `interval` 0: none
MoshIsKeyFrame :: proc(interval, frame: int) -> bool {
    return interval > 0 && frame % interval == 0
}

// The frame the decoder's picture is known from: the last keyframe it received at or before `frame`
MoshStart :: proc(comp: Compression, interval, frame: int) -> int {
    // a hold starts from the picture of its first frame
    if comp.hold && frame >= comp.hold_from && (comp.hold_until <= 0 || frame < comp.hold_until) { return comp.hold_from }
    start: int = frame
    if interval > 0 {
        for index := frame / interval; index >= 0; index -= 1 {
            start = index * interval
            if !MoshDropsKey(index, comp.datamosh) { break }
        }
    }
    // the whole picture that ends a hold is a keyframe the decoder got
    if comp.hold && comp.hold_until > 0 && frame >= comp.hold_until { start = max(start, comp.hold_until) }
    // older than the cap: the first multiple of the step inside it (a pure function of the frame, so a cached replay and a fresh one agree)
    cap: int = frame - MOSH_MAX_FRAMES
    if start < cap { start = (cap + MOSH_START_STEP - 1) / MOSH_START_STEP * MOSH_START_STEP }
    return start
}

// The vector the added motion gives the block at (x, y) of the frame `index`: where the prediction reads from, so the picture moves the other way. A speed below a pixel a frame moves on some
// frames and not on others, so that on average it is right; at 100% the edge of the picture moves a fortieth of its width every frame.
MoshAdded :: proc(motion: MoshMotion, speed: f32, index, x, y, width, height: int) -> (dx, dy: int) {
    if motion == .NONE || speed == 0 || index <= 0 { return }
    top: f64 = f64(speed) * f64(width) / 40
    cx, cy: f64 = f64(width) / 2, f64(height) / 2
    reach: f64 = max(cx, cy)
    nx, ny: f64 = (f64(x + MOSH_BLOCK / 2) - cx) / reach, (f64(y + MOSH_BLOCK / 2) - cy) / reach
    vx, vy: f64
    switch motion {
    case .NONE:
    case .PAN: vx = top
    case .TILT: vy = top
    case .ZOOM: vx, vy = top * nx, top * ny
    case .SWIRL: vx, vy = -top * ny, top * nx
    }
    step :: proc(v: f64, index: int) -> int { return int(math.round(f64(index) * v) - math.round(f64(index - 1) * v)) }
    return -step(vx, index), -step(vy, index)
}

// The sum of the differences of the luma of a block of `now` and the block of `before` moved by (dx, dy), every second sample of every second row
@(private="file")
moshSad :: proc(now, before: []f32, width, height, bx, by, dx, dy: int, limit: f32) -> f32 {
    sum: f32
    for y := by; y < min(by + MOSH_BLOCK, height); y += 2 {
        sy: int = clamp(y + dy, 0, height - 1)
        for x := bx; x < min(bx + MOSH_BLOCK, width); x += 2 {
            sx: int = clamp(x + dx, 0, width - 1)
            sum += abs(now[y * width + x] - before[sy * width + sx])
        }
        if sum >= limit { return sum }
    }
    return sum
}

// The vector of every block of a row of blocks: from zero and the left neighbour, then a shrinking diamond. Rows of blocks do not read each other, so the result does not depend on the bands.
@(private="file")
moshSearchRow :: proc(vectors: []f32, now, before: []f32, width, height, row: int) {
    across: int = (width + MOSH_BLOCK - 1) / MOSH_BLOCK
    by: int = row * MOSH_BLOCK
    still: f32 = -MOSH_STILL_BIAS * f32(MOSH_BLOCK * MOSH_BLOCK) / 256 / 4          // a quarter of the samples are summed
    left: [2]int
    for col in 0 ..< across {
        bx: int = col * MOSH_BLOCK
        cost :: proc(now, before: []f32, width, height, bx, by: int, v: [2]int, bias, limit: f32) -> f32 {
            if abs(v.x) > MOSH_RANGE || abs(v.y) > MOSH_RANGE { return math.INF_F32 }
            return moshSad(now, before, width, height, bx, by, v.x, v.y, limit - bias) + bias
        }
        best: [2]int
        best_cost: f32 = cost(now, before, width, height, bx, by, best, still, math.INF_F32)
        if left != {} {
            c: f32 = cost(now, before, width, height, bx, by, left, 0, best_cost)
            if c < best_cost { best_cost, best = c, left }
        }
        for step := 8; step >= 1; step /= 2 {
            moved: bool = true
            for guard := 0; moved && guard < 8; guard += 1 {
                moved = false
                for d in ([4][2]int{{step, 0}, {-step, 0}, {0, step}, {0, -step}}) {
                    v: [2]int = best + d
                    c: f32 = cost(now, before, width, height, bx, by, v, 0, best_cost)
                    if c < best_cost { best_cost, best, moved = c, v, true }
                }
            }
        }
        vectors[2 * (row * across + col)], vectors[2 * (row * across + col) + 1] = f32(best.x), f32(best.y)
        left = best
    }
}

// The error of the decoder's picture added to the planes of a band of rows. It is added to the decoded blocks, before the errors that damage them, the loss that replaces them and the
// display filters (the colour decode, deblocking), where NTSCRT's decoder has it. The colour of a picture with subsampled chroma is one sample for a cell of pixels: the error of the cell's
// first pixel is what that sample carries, so the whole cell gets it (the colour decode reads the first pixel of a cell).
moshAdd :: proc(rows: ^Rows, chroma: ChromaSubsampling) {
    for k in 0 ..< len(rows.y) { rows.y[k] += rows.error[0][k] }
    cw, ch: int = compCell(chroma)
    width: int = rows.width
    planes: [2][]f32 = {rows.i, rows.q}
    for plane, p in planes {
        if cw == 1 && ch == 1 {
            for k in 0 ..< len(plane) { plane[k] += rows.error[p + 1][k] }
            continue
        }
        whole: []f32 = rows.error_whole[p + 1]
        for row in 0 ..< rows.count {
            origin: []f32 = whole[(rows.first + row) / ch * ch * width:][:width]
            line: []f32 = plane[row * width:][:width]
            for x in 0 ..< width { line[x] += origin[x / cw * cw] }
        }
    }
}

@(private="file")
MoshJob :: struct {
    comp: Compression,
    planes: ^MoshPlanes,
    vectors: []f32,
    width, height, frame: int,
    seed: u64,
    frame_mul: int,
    search: bool,                       // false: apply the vectors
    mosh: bool,                         // the frame is a thrown away keyframe or has added motion
    lost: bool,                         // blocks may be lost in the frame
    error, next: [3][]f32,
}

@(private="file")
moshBody :: proc(part, parts: int, arg: rawptr) {
    job: ^MoshJob = cast(^MoshJob)arg
    width, height: int = job.width, job.height
    across: int = (width + MOSH_BLOCK - 1) / MOSH_BLOCK
    if job.search {
        down: int = (height + MOSH_BLOCK - 1) / MOSH_BLOCK
        for row in down * part / parts ..< down * (part + 1) / parts { moshSearchRow(job.vectors, job.planes.now[0], job.planes.before[0], width, height, row) }
        return
    }
    size: int = errorBlock(job.comp)
    lost_across: int = (width + size - 1) / size
    // segments of 8 pixels: the vector (blocks of 16) and the loss (blocks of 8 or 16) are the same all along one
    lost_down: int = (height + size - 1) / size
    lost_row: [COMP_MB_COLS_MAX]bool
    lost_any: bool
    lost_at: int = -1
    for y in height * part / parts ..< height * (part + 1) / parts {
        block_row: int = y / MOSH_BLOCK
        if job.lost && y / size != lost_at {
            lost_at = y / size
            lost_any = compLostRow(job.comp, job.frame, lost_across, lost_down, lost_at, lost_row[:])
        }
        for x := 0; x < width; x += 8 {
            end: int = min(x + 8, width)
            k: int = 2 * (block_row * across + x / MOSH_BLOCK)
            vx, vy: int = int(job.vectors[k]), int(job.vectors[k + 1])
            replace: bool = job.mosh
            if job.lost && lost_any && lost_row[x / size] {
                vx, vy, replace = 0, 0, true                        // the decoder repeats its last picture here
            }
            sy: int = clamp(y + vy, 0, height - 1)
            inside: bool = x + vx >= 0 && end - 1 + vx < width
            for plane in 0 ..< 3 {
                error: []f32 = job.error[plane][sy * width:(sy + 1) * width]
                before: []f32 = job.planes.before[plane][sy * width:(sy + 1) * width]
                now: []f32 = job.planes.now[plane][y * width:(y + 1) * width]
                next: []f32 = job.next[plane][y * width:(y + 1) * width]
                if inside && !replace {
                    for i in x ..< end { next[i] = error[i + vx] }
                } else if inside {
                    for i in x ..< end { next[i] = error[i + vx] + before[i + vx] - now[i] }
                } else {
                    for i in x ..< end {
                        sx: int = clamp(i + vx, 0, width - 1)
                        next[i] = error[sx] + (before[sx] - now[i] if replace else 0)
                    }
                }
            }
        }
    }
}

// What a replay leaves for the next frame: the errors and pictures of the frame before, in the buffers of the planes by index (0 error, 1 next, 2 before, 3 now), so a render of the next frame
// can take two steps instead of every step since the keyframe. Valid only for the same settings (`key`), size, keyframe and for the very next frame.
MoshCache :: struct {
    valid: bool,
    frame, start, width, height: int,
    key: u64,
    result, error_before, source_before, source_now: int,       // the buffers: E of the frame, E of the frame before, the source before, the source
}

// The error of the decoder's picture at `frame`, in `planes.error`, and the picture the decoder held before it (the source before plus the error then) in `previous` (when it has planes).
// The result is in `planes.error` afterwards (the buffers of the replay are swapped as it goes: read the field, not the planes given). `vectors` is room for two floats a block of the picture.
// `interval` is the frames between keyframes (above 0). Returns false when a source frame could not be had: no error is added then. The data loss of the frames before this one is carried too (the
// lost blocks of the frame itself are the business of the compression pass, which shows `previous`).
// With a `cache` (and the `key` of everything the picture depends on but the source) a render of the frame after the last one takes two steps instead of all of them. The source of the frame
// before is loaded again and compared first, so a change of the last frame is seen; a change of an earlier one is not (leave the cache off to be exact then).
MoshReplay :: proc(comp: Compression, interval, frame, width, height: int, planes: ^MoshPlanes, vectors: []f32, previous: [3][]f32,
                   seed: u64, frame_mul: int, load: MoshLoad, user: rawptr, runner: Runner = {}, cache: ^MoshCache = nil, key: u64 = 0, load_base: MoshLoad = nil) -> bool {
    clear :: proc(planes: [3][]f32) { for plane in planes { for k in 0 ..< len(plane) { plane[k] = 0 } } }
    buffers: [4][3][]f32 = {planes.error, planes.next, planes.before, planes.now}
    start: int = MoshStart(comp, interval, frame)
    if start >= frame {
        clear(planes.error)
        if cache != nil { cache.valid = false }
        if comp.hold && frame == comp.hold_from && load_base != nil && load(user, frame, buffers[3]) && load_base(user, frame, buffers[1]) {
            // a hold that starts from a picture of the screen: the decoder's picture is that one, whatever the source says
            for plane in 0 ..< 3 { for k in 0 ..< len(planes.error[plane]) { planes.error[plane][k] = buffers[1][plane][k] - buffers[3][plane][k] } }
        }
        return true                                                      // a keyframe came through: the picture is right
    }
    error, next, before, now: int = 0, 1, 2, 3
    first: int = start + 1
    resumed: bool
    if cache != nil && cache.valid && cache.frame == frame - 1 && cache.start == start && cache.key == key && cache.width == width && cache.height == height {
        // the frame before is the last of the buffers: check that its source is still the one it was made from
        spare: int = cache.result
        if load(user, frame - 1, buffers[spare]) && moshSame(buffers[spare], buffers[cache.source_now]) {
            error, next, before, now = cache.error_before, spare, cache.source_before, cache.source_now
            first, resumed = frame - 1, true
        }
    }
    if cache != nil { cache.valid = false }
    if !resumed {
        clear(buffers[error])
        if !load(user, start, buffers[before]) { return false }          // (the error is zero, or the screen's picture against the source for a hold)
        if comp.hold && start == comp.hold_from && load_base != nil && load_base(user, start, buffers[now]) {
            for plane in 0 ..< 3 { for k in 0 ..< len(buffers[error][plane]) { buffers[error][plane][k] = buffers[now][plane][k] - buffers[before][plane][k] } }
        }
    }
    lost_wanted: bool = comp.loss > 0 && comp.concealment == .LAST_PICTURE
    dirty: bool = resumed
    across: int = (width + MOSH_BLOCK - 1) / MOSH_BLOCK
    down: int = (height + MOSH_BLOCK - 1) / MOSH_BLOCK
    assert(len(vectors) >= 2 * across * down, "room for the vectors")
    job: MoshJob = {comp = comp, planes = planes, vectors = vectors, width = width, height = height, seed = seed, frame_mul = frame_mul}
    stepped: bool
    for n in first ..= frame {
        if !(resumed && n == first) && !load(user, n, buffers[now]) {
            clear(buffers[error])
            planes.error = buffers[error]
            return false
        }
        planes.error, planes.next, planes.before, planes.now = buffers[error], buffers[next], buffers[before], buffers[now]
        key_frame: bool = MoshHeld(comp, n) || (interval > 0 && n % interval == 0 && MoshDropsKey(n / interval, comp.datamosh))     // the keyframes after the start were thrown away, and a hold throws away every picture
        added: bool = comp.motion != .NONE && comp.motion_speed != 0
        lost: bool = lost_wanted && n < frame
        if n == frame {
            for plane in 0 ..< 3 { if previous[plane] != nil { for k in 0 ..< len(previous[plane]) { previous[plane][k] = buffers[before][plane][k] + buffers[error][plane][k] } } }
        }
        stepped = dirty || key_frame || added || lost
        if stepped {
            job.frame, job.mosh, job.lost, job.error, job.next = n, key_frame || added, lost, buffers[error], buffers[next]
            job.search = true
            run(runner, down, &job)
            if added {
                for row in 0 ..< down {
                    for col in 0 ..< across {
                        dx, dy: int = MoshAdded(comp.motion, comp.motion_speed, n, col * MOSH_BLOCK, row * MOSH_BLOCK, width, height)
                        k: int = 2 * (row * across + col)
                        job.vectors[k], job.vectors[k + 1] = job.vectors[k] + f32(dx), job.vectors[k + 1] + f32(dy)
                    }
                }
            }
            job.search = false
            run(runner, height, &job)
            error, next = next, error
            dirty = true
        }
        before, now = now, before
    }
    planes.error, planes.next, planes.before, planes.now = buffers[error], buffers[next], buffers[before], buffers[now]
    if cache != nil && stepped {
        // after the last step: error is E of this frame, next E of the frame before, before this frame's source, now the source before it
        cache.valid, cache.frame, cache.start, cache.width, cache.height, cache.key = true, frame, start, width, height, key
        cache.result, cache.error_before, cache.source_now, cache.source_before = error, next, before, now
    }
    return true
}

// Whether two sets of planes hold the same numbers
@(private="file")
moshSame :: proc(a, b: [3][]f32) -> bool {
    for plane in 0 ..< 3 { for k in 0 ..< len(a[plane]) { if a[plane][k] != b[plane][k] { return false } } }
    return true
}

@(private="file")
run :: proc(runner: Runner, items: int, job: ^MoshJob) {
    parts: int = min(runner.parts, items)
    if runner.run == nil || parts <= 1 {
        moshBody(0, 1, job)
        return
    }
    runner.run(runner.user, parts, moshBody, job)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

MoshTest :: struct {
    width, height: int,
    frames: [][3][]f32,                 // the source frames
    loads: int,                         // how many were asked for
}

moshTestLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    test: ^MoshTest = cast(^MoshTest)user
    test.loads += 1
    if frame < 0 || frame >= len(test.frames) { return false }
    for plane in 0 ..< 3 { copy(into[plane], test.frames[frame][plane]) }
    return true
}

// A picture of vertical stripes of 8 pixels moving `speed` pixels to the right every frame
@(private="file")
moshStripes :: proc(width, height, frame, speed: int, plane: []f32) {
    for y in 0 ..< height { for x in 0 ..< width { plane[y * width + x] = 0.8 if ((x - frame * speed + 1024) / 8) % 2 == 0 else 0.2 } }
}

moshSetup :: proc(width, height, count, speed: int, storage: []f32) -> (test: MoshTest, planes: MoshPlanes) {
    plane: int = width * height
    test = {width = width, height = height, frames = make([][3][]f32, count, context.temp_allocator)}
    for n in 0 ..< count {
        for p in 0 ..< 3 { test.frames[n][p] = make([]f32, plane, context.temp_allocator) }
        moshStripes(width, height, n, speed, test.frames[n][0])
    }
    for p in 0 ..< 3 {
        planes.error[p] = storage[p * plane:(p + 1) * plane]
        planes.next[p] = storage[(3 + p) * plane:(4 + p) * plane]
        planes.before[p] = storage[(6 + p) * plane:(7 + p) * plane]
        planes.now[p] = storage[(9 + p) * plane:(10 + p) * plane]
    }
    return
}

@(test)
test_the_keyframes_a_datamosh_drops_are_found_and_the_first_is_kept :: proc(t: ^testing.T) {
    comp: Compression
    testing.expect(t, !MoshDropsKey(0, 1), "the first keyframe is never dropped")
    testing.expect(t, !MoshDropsKey(3, 0), "nothing is dropped with the knob down")
    dropped: int
    for index in 1 ..= 100 { if MoshDropsKey(index, 0.5) { dropped += 1 } }
    testing.expect(t, dropped > 30 && dropped < 70, "about half of them at 50%")
    comp.datamosh = 1
    testing.expect_value(t, MoshStart(comp, 10, 37), 0)                  // every keyframe after the first is thrown away: the picture is known from frame 0
    comp.datamosh = 0
    testing.expect_value(t, MoshStart(comp, 10, 37), 30)
    testing.expect_value(t, MoshInterval(0, 24), 0)
    testing.expect_value(t, MoshInterval(2, 24), 48)
    testing.expect_value(t, MoshInterval(0.01, 24), 2)
}

@(test)
test_a_search_finds_the_motion_of_a_picture :: proc(t: ^testing.T) {
    width, height :: 64, 48
    storage: [12 * width * height]f32
    test, planes := moshSetup(width, height, 3, 4, storage[:])
    vectors: [2 * 4 * 3]f32
    planes.now, planes.before = test.frames[2], test.frames[1]
    // the stripes of frame 2 are the stripes of frame 1 moved 4 pixels to the right: now(x) = before(x - 4)
    for row in 0 ..< 3 { moshSearchRow(vectors[:], planes.now[0], planes.before[0], width, height, row) }
    testing.expect_value(t, vectors[2 * 5], f32(-4))
    testing.expect_value(t, vectors[2 * 5 + 1], f32(0))
}

@(test)
test_without_a_dropped_keyframe_or_motion_the_decoder_has_no_error :: proc(t: ^testing.T) {
    width, height :: 32, 32
    storage: [12 * width * height]f32
    test, planes := moshSetup(width, height, 8, 2, storage[:])
    vectors: [2 * 2 * 2]f32
    previous: [3][]f32
    comp: Compression = SettingsDefault().compression
    comp.enabled = true
    ok: bool = MoshReplay(comp, 4, 7, width, height, &planes, vectors[:], previous, 1, 1, moshTestLoad, &test)
    testing.expect(t, ok)
    for plane in 0 ..< 3 { for v in planes.error[plane] { testing.expect_value(t, v, f32(0)) } }
}

@(test)
test_a_dropped_keyframe_leaves_the_old_picture_moving_under_the_new_motion :: proc(t: ^testing.T) {
    width, height :: 32, 32
    storage: [12 * width * height]f32
    plane: int = width * height
    // the picture before the keyframe is stripes, the picture after it is flat: a scene change
    test, planes := moshSetup(width, height, 6, 0, storage[:])
    for n in 4 ..< 6 { for k in 0 ..< plane { test.frames[n][0][k] = 0.5 } }
    vectors: [2 * 2 * 2]f32
    previous: [3][]f32
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.datamosh = true, 1
    ok: bool = MoshReplay(comp, 4, 5, width, height, &planes, vectors[:], previous, 1, 1, moshTestLoad, &test)
    testing.expect(t, ok)
    // the decoder never got the flat keyframe: it still shows the stripes, the error is the stripes minus the flat picture
    testing.expect(t, abs(planes.error[0][0] - (0.8 - 0.5)) < 1e-5 && abs(planes.error[0][8] - (0.2 - 0.5)) < 1e-5, "the old stripes are still there")
}

@(test)
test_added_motion_pushes_a_still_picture_and_the_replay_is_the_same_in_bands :: proc(t: ^testing.T) {
    width, height :: 64, 48
    storage_a, storage_b: [12 * width * height]f32
    test_a, planes_a := moshSetup(width, height, 10, 0, storage_a[:])
    test_b, planes_b := moshSetup(width, height, 10, 0, storage_b[:])
    vectors: [2 * 4 * 3]f32
    previous: [3][]f32
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.motion, comp.motion_speed = true, .PAN, 1
    testing.expect(t, MoshReplay(comp, 8, 6, width, height, &planes_a, vectors[:], previous, 1, 1, moshTestLoad, &test_a))
    moved: bool
    for v in planes_a.error[0] { if abs(v) > 0.1 { moved = true } }
    testing.expect(t, moved, "a still picture was pushed: the decoder's picture is not the source")
    // the same in three parts one after the other
    sequence :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) { for part in 0 ..< parts { body(part, parts, arg) } }
    runner: Runner = {parts = 3, run = sequence}
    testing.expect(t, MoshReplay(comp, 8, 6, width, height, &planes_b, vectors[:], previous, 1, 1, moshTestLoad, &test_b, runner))
    same: bool = true
    for plane in 0 ..< 3 { for k in 0 ..< width * height { if planes_a.error[plane][k] != planes_b.error[plane][k] { same = false } } }
    testing.expect(t, same, "the parts do not change the picture")
}

@(test)
test_the_added_motion_of_a_pan_adds_up_to_the_speed :: proc(t: ^testing.T) {
    total: int
    for index in 1 ..= 40 { dx, _ := MoshAdded(.PAN, 1, index, 0, 0, 320, 240); total -= dx }
    testing.expect_value(t, total, 320)                                    // 100%: a fortieth of the width a frame, 40 frames
    dx, dy := MoshAdded(.NONE, 1, 3, 0, 0, 320, 240)
    testing.expect(t, dx == 0 && dy == 0, "no added motion")
}

@(test)
test_a_cached_replay_of_the_next_frame_gives_the_picture_of_a_full_one :: proc(t: ^testing.T) {
    width, height :: 48, 32
    plane: int = width * height
    storage_full, storage_cached: [12 * width * height]f32
    prev_full, prev_cached: [3 * width * height]f32
    test, planes_full := moshSetup(width, height, 14, 2, storage_full[:])
    _, planes_cached := moshSetup(width, height, 14, 2, storage_cached[:])
    vectors: [2 * 3 * 2]f32
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.datamosh, comp.motion, comp.motion_speed = true, 1, .ZOOM, 0.6
    comp.loss, comp.pattern, comp.concealment = 0.5, .DV_TAPE, .LAST_PICTURE
    cache: MoshCache
    for frame in 4 ..= 12 {
        full, cached := planes_full, planes_cached
        // a fresh set of buffers every time (what a render gets), the cache is the only thing that stays between renders
        previous_full: [3][]f32 = {prev_full[0:plane], prev_full[plane:2 * plane], prev_full[2 * plane:3 * plane]}
        previous_cached: [3][]f32 = {prev_cached[0:plane], prev_cached[plane:2 * plane], prev_cached[2 * plane:3 * plane]}
        test.loads = 0
        testing.expect(t, MoshReplay(comp, 6, frame, width, height, &full, vectors[:], previous_full, 3, 1, moshTestLoad, &test))
        loads_full: int = test.loads
        test.loads = 0
        testing.expect(t, MoshReplay(comp, 6, frame, width, height, &cached, vectors[:], previous_cached, 3, 1, moshTestLoad, &test, {}, &cache, 77))
        if frame == 12 { testing.expectf(t, test.loads == 2 && loads_full > 6, "two steps instead of every step: %d loads against %d", test.loads, loads_full) }
        for p in 0 ..< 3 {
            for k in 0 ..< plane {
                if full.error[p][k] != cached.error[p][k] || previous_full[p][k] != previous_cached[p][k] {
                    testing.expectf(t, false, "frame %d: the cached replay differs from the full one (plane %d, sample %d)", frame, p, k)
                    return
                }
            }
        }
    }
    testing.expect(t, cache.valid, "the cache is kept for the next frame")
    // a changed source of the last frame is seen and the picture is made again
    for k in 0 ..< plane { test.frames[12][0][k] = 0.55 }
    full, cached := planes_full, planes_cached
    previous: [3][]f32
    testing.expect(t, MoshReplay(comp, 6, 13, width, height, &full, vectors[:], previous, 3, 1, moshTestLoad, &test))
    testing.expect(t, MoshReplay(comp, 6, 13, width, height, &cached, vectors[:], previous, 3, 1, moshTestLoad, &test, {}, &cache, 77))
    for p in 0 ..< 3 { for k in 0 ..< plane { if full.error[p][k] != cached.error[p][k] { testing.expect(t, false, "a changed last frame gives the full replay's picture"); return } } }
}

@(test)
test_only_the_frames_that_open_a_group_of_pictures_are_keyframes :: proc(t: ^testing.T) {
    testing.expect(t, MoshIsKeyFrame(5, 0), "the first frame of a clip is a keyframe")
    testing.expect(t, MoshIsKeyFrame(5, 10))
    testing.expect(t, !MoshIsKeyFrame(5, 3))
    testing.expect(t, !MoshIsKeyFrame(0, 0), "without keyframes every frame is coded alone and may lose blocks")
}

@(test)
test_a_hold_starts_from_its_first_picture_and_ends_with_a_whole_one :: proc(t: ^testing.T) {
    comp: Compression = SettingsDefault().compression
    comp.hold, comp.hold_from, comp.hold_until = true, 40, 50
    testing.expect_value(t, MoshStart(comp, 0, 45), 40)
    testing.expect_value(t, MoshStart(comp, 0, 40), 40)
    testing.expect_value(t, MoshStart(comp, 0, 55), 55)
    testing.expect_value(t, MoshStart(comp, 10, 55), 50)
    testing.expect_value(t, MoshStart(comp, 0, 30), 30)
    testing.expect(t, MoshHeld(comp, 41) && !MoshHeld(comp, 40) && !MoshHeld(comp, 50), "held after its first frame, whole again at its end")
}
