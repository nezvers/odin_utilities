package ntsc

import "core:testing"

// Skipped blocks of Video 1: with a keyframe interval a block that did not change since the frame before is not sent, so it keeps what the encoder had, for hundreds of frames if nothing moves there. The
// plug-in finds the encoder's picture at the frame before by coding the source frames from the last keyframe in turn, each with the one before as its reference (`Video1Replay`, as the keyframe replay of
// the datamosh and the walk of the buffer do); the frame itself is then coded by the compression with that reference (`passCompVideo1`). The replay codes the source frames as they are (the camera's
// noise and colour are not in it), so with the camera on a block differs more from the reference and fewer blocks are skipped.

VIDEO1_MAX_FRAMES :: MOSH_MAX_FRAMES

// What the replay of the frame before leaves for the next one: the reference of `frame` is in the `before` planes
Video1Cache :: struct {
    valid: bool,
    frame, start, width, count: int,
    key: u64,
}

@(private="file")
Video1Job :: struct {
    comp: Compression,
    rows: Rows,
}

@(private="file")
video1Body :: proc(part, parts: int, arg: rawptr) {
    job: ^Video1Job = cast(^Video1Job)arg
    a, b: int = compBandRows(job.comp, 0, job.rows.count, part, parts)
    if b <= a { return }
    rows: Rows = RowsBand(job.rows, a, b - a)
    passCompVideo1(&rows, job.comp, 0)
}

// Codes `now` in place against `reference` (nil: coded alone, a keyframe)
@(private="file")
video1Code :: proc(comp: Compression, now: [3][]f32, reference: [3][]f32, scratch: []f32, width, count: int, runner: Runner) {
    comp: Compression = comp
    squeeze: f32 = 1
    if comp.strictness > 0 {
        complexity: f32 = compDetail(now[0], width, count) if reference[0] == nil else video1Change(now[0], reference[0])
        squeeze = compSqueeze(complexity, 14 if reference[0] == nil else 3, comp.strictness)
    }
    comp.coarseness = squeeze
    job: Video1Job = {comp = comp, rows = {width = width, count = count, y = now[0], i = now[1], q = now[2], scratch = scratch, reference = reference}}
    parts: int = min(runner.parts, count)
    if runner.run == nil || parts <= 1 { video1Body(0, 1, &job) } else { runner.run(runner.user, parts, video1Body, &job) }
}

// Leaves the encoder's picture at the frame before `frame` in `planes.before` (and returns true), or false for a keyframe (no reference) or when a frame could not be loaded. `planes` are scratch
// (12 planes of the size of a field) except for `before`, which the cache keeps.
Video1Replay :: proc(comp: Compression, interval, frame, width, count: int, planes: ^MoshPlanes, load: MoshLoad, user: rawptr, runner: Runner = {}, cache: ^Video1Cache = nil, key: u64 = 0) -> bool {
    assert(interval > 0, "skipped blocks need keyframes")
    start: int = MoshStart(comp, interval, frame)
    if start >= frame {
        if cache != nil { cache.valid = false }
        return false                                                // a keyframe is coded alone
    }
    first: int = start
    if cache != nil && cache.valid && cache.frame == frame - 1 && cache.start == start && cache.key == key && cache.width == width && cache.count == count && frame - 1 > start {
        first = frame - 1                                           // the reference of the frame before is kept: one step
    }
    for f in first ..< frame {
        if !load(user, f, planes.now) { if cache != nil { cache.valid = false }; return false }
        video1Code(comp, planes.now, planes.before if f > start else {}, planes.next[0], width, count, runner)
        for plane in 0 ..< 3 { copy(planes.before[plane], planes.now[plane]) }
    }
    if cache != nil { cache^ = {valid = true, frame = frame, start = start, width = width, count = count, key = key} }
    return true
}

@(test)
testVideo1Replay :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, height: int = 32, 32
    storage_a, storage_b: []f32 = make([]f32, 12 * width * height), make([]f32, 12 * width * height)
    test, planes_cache := moshSetup(width, height, 8, 0, storage_a)          // a picture that does not move: stripes
    _, planes_full := moshSetup(width, height, 1, 0, storage_b)
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.codec, comp.quality, comp.block, comp.chroma, comp.keyframes = true, .BLOCK_COLORS, 0.4, 4, .FULL, 8
    // the stripes brighten a little every frame, the noise makes the blocks differ from the reference by different amounts
    for n in 0 ..< 8 { for k in 0 ..< width * height { test.frames[n][0][k] += 0.004 * f32(n) + 0.01 * f32((k * 7919) % 13) / 13 } }
    testing.expect(t, !Video1Replay(comp, 8, 0, width, height, &planes_full, moshTestLoad, &test), "a keyframe has no reference")
    cache: Video1Cache
    for frame in 1 ..< 8 {
        ok: bool = Video1Replay(comp, 8, frame, width, height, &planes_cache, moshTestLoad, &test, {}, &cache, 1)
        full: bool = Video1Replay(comp, 8, frame, width, height, &planes_full, moshTestLoad, &test)
        testing.expect(t, ok && full, "a frame after a keyframe has a reference")
        same: bool = true
        for p in 0 ..< 3 { for k in 0 ..< width * height { same = same && planes_cache.before[p][k] == planes_full.before[p][k] } }
        testing.expectf(t, same, "frame %d: the reference by the cache is the one of the whole replay", frame)
    }
}
