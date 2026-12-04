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
}

// Gives the planes of the source frame `frame` (in the order of the picture rows the effect works in); false when the host cannot
MoshLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool

// The frames between keyframes (0: no keyframes, every frame is coded alone)
MoshInterval :: proc(seconds: f32, frame_rate: f64) -> int {
    if seconds <= 0 { return 0 }
    return max(2, int(math.round(f64(seconds) * frame_rate)))
}

// Whether the keyframe numbered `index` is thrown away; the first is never
MoshDropsKey :: proc(index: int, amount: f32) -> bool {
    if amount <= 0 || index <= 0 { return false }
    rng: Rng = RngMix({0xDA7A}, u64(index) * 0xD1B54A32D192ED03)
    return RngFloat(&rng) < amount
}

// The frame the decoder's picture is known from: the last keyframe it received at or before `frame`
MoshStart :: proc(comp: Compression, interval, frame: int) -> int {
    start: int = frame
    for index := frame / interval; index >= 0; index -= 1 {
        start = index * interval
        if !MoshDropsKey(index, comp.datamosh) { break }
    }
    return max(start, frame - MOSH_MAX_FRAMES)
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

// The error of the decoder's picture added to the planes of a band of rows
moshAdd :: proc(rows: ^Rows) {
    for k in 0 ..< len(rows.y) {
        rows.y[k] += rows.error[0][k]
        rows.i[k] += rows.error[1][k]
        rows.q[k] += rows.error[2][k]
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
    ctx: Context = {seed = job.seed, frame = job.frame * job.frame_mul}
    size: int = errorBlock(job.comp)
    lost_across: int = (width + size - 1) / size
    for y in height * part / parts ..< height * (part + 1) / parts {
        block_row: int = y / MOSH_BLOCK
        for x in 0 ..< width {
            k: int = 2 * (block_row * across + x / MOSH_BLOCK)
            vx, vy: int = int(job.vectors[k]), int(job.vectors[k + 1])
            replace: bool = job.mosh
            if job.lost && compLost(&ctx, job.comp, x / size, y / size, lost_across) {
                vx, vy, replace = 0, 0, true                        // the decoder repeats its last picture here
            }
            sx, sy: int = clamp(x + vx, 0, width - 1), clamp(y + vy, 0, height - 1)
            for plane in 0 ..< 3 {
                value: f32 = job.error[plane][sy * width + sx]
                if replace { value += job.planes.before[plane][sy * width + sx] - job.planes.now[plane][y * width + x] }
                job.next[plane][y * width + x] = value
            }
        }
    }
}

// The error of the decoder's picture at `frame`, in `planes.error`, and the picture the decoder held before it (the source before plus the error then) in `previous` (when it has planes).
// The result is in `planes.error` afterwards (the two buffers of the replay are swapped as it goes: read the field, not the planes given). `vectors` is room for two floats a block of the picture. `interval` is the frames between keyframes (above 0). Returns false when a source frame could not be had: no error is added then.
// `lost_before`: the data loss of the frames before this one is carried too (the lost blocks of the frame itself are the business of the compression pass, which shows `previous`).
MoshReplay :: proc(comp: Compression, interval, frame, width, height: int, planes: ^MoshPlanes, vectors: []f32, previous: [3][]f32,
                   seed: u64, frame_mul: int, load: MoshLoad, user: rawptr, runner: Runner = {}) -> bool {
    assert(interval > 0, "keyframes need an interval")
    clear :: proc(planes: [3][]f32) { for plane in planes { for k in 0 ..< len(plane) { plane[k] = 0 } } }
    clear(planes.error)
    start: int = MoshStart(comp, interval, frame)
    if start >= frame { return true }                                    // a keyframe came through: the picture is right
    if !load(user, start, planes.before) { return false }      // (the error is zero)
    error, next, before, now := planes.error, planes.next, planes.before, planes.now
    lost_wanted: bool = comp.loss > 0 && comp.concealment == .LAST_PICTURE
    dirty: bool
    across: int = (width + MOSH_BLOCK - 1) / MOSH_BLOCK
    down: int = (height + MOSH_BLOCK - 1) / MOSH_BLOCK
    assert(len(vectors) >= 2 * across * down, "room for the vectors")
    job: MoshJob = {comp = comp, planes = planes, vectors = vectors, width = width, height = height, seed = seed, frame_mul = frame_mul}
    for n in start + 1 ..= frame {
        if !load(user, n, now) { clear(error); planes.error = error; return false }
        planes.error, planes.next, planes.before, planes.now = error, next, before, now
        key: bool = n % interval == 0                                      // every keyframe after the start was thrown away
        added: bool = comp.motion != .NONE && comp.motion_speed != 0
        lost: bool = lost_wanted && n < frame
        if n == frame {
            for plane in 0 ..< 3 { if previous[plane] != nil { for k in 0 ..< len(previous[plane]) { previous[plane][k] = before[plane][k] + error[plane][k] } } }
        }
        if dirty || key || added || lost {
            job.frame, job.mosh, job.lost, job.error, job.next = n, key || added, lost, error, next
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
    planes.error, planes.next = error, next             // the result may be in either of the two buffers: read `planes.error`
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

@(private="file")
MoshTest :: struct {
    width, height: int,
    frames: [][3][]f32,                 // the source frames
}

@(private="file")
moshTestLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    test: ^MoshTest = cast(^MoshTest)user
    if frame < 0 || frame >= len(test.frames) { return false }
    for plane in 0 ..< 3 { copy(into[plane], test.frames[frame][plane]) }
    return true
}

// A picture of vertical stripes of 8 pixels moving `speed` pixels to the right every frame
@(private="file")
moshStripes :: proc(width, height, frame, speed: int, plane: []f32) {
    for y in 0 ..< height { for x in 0 ..< width { plane[y * width + x] = 0.8 if ((x - frame * speed + 1024) / 8) % 2 == 0 else 0.2 } }
}

@(private="file")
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
