package ntsc

import "core:testing"

// The buffer of the bitrate limit: a codec with a fixed bitrate sends every frame as the difference from the one it sent before, and what a frame takes beyond its share is borrowed from a buffer that
// the frames after it pay back. A frame that does not fit even at the coarsest quantiser while the buffer is in debt is not sent at all: the decoder keeps showing the picture it has (the stutter of a
// starved stream). This is found by walking the frames since the keyframe, which is why it needs a keyframe interval: the bits of a frame are counted from the difference of the source frames,
// a little cheaper than what the effect later codes (the picture after the signal chain), and the walk gives the debt (`fill`) and the frame the decoder shows.

// The buffer in frames. With every frame coded on its own (no keyframe interval) each gets exactly its share and there is nothing to borrow from (as NTSCRT, and as DV).
rateBufferFrames :: proc(seconds, rate: f32, interval: int) -> f32 {
    return seconds * rate if interval > 0 else 0
}

@(test)
testRateBufferNeedsKeyframes :: proc(t: ^testing.T) {
    testing.expect_value(t, rateBufferFrames(1, 30, 0), 0)
    testing.expect_value(t, rateBufferFrames(0.5, 30, 60), 15)
}

RateJob :: struct {
    comp: Compression,
    width, count: int,
    from, to: [3][]f32,                     // the difference is of `from` against `to` when `intra` is false, else `from` is coded itself
    intra: bool,
    hists: ^[COMP_RATE_PARTS]CompHistogram,
}

@(private="file")
rateBody :: proc(part, parts: int, arg: rawptr) {
    job: ^RateJob = cast(^RateJob)arg
    a, b: int = compBandRows(job.comp, 0, job.count, part, parts)
    if b <= a { return }
    low, high: int = a * job.width, b * job.width
    rows: Rows = {width = job.width, count = b - a, first = a, y = job.from[0][low:high], i = job.from[1][low:high], q = job.from[2][low:high]}
    passCompAnalyse(&rows, job.comp, &job.hists[part], job.intra)
}

// Counts the coefficients of the planes into one histogram
@(private="file")
rateHistogram :: proc(comp: Compression, planes: [3][]f32, width, count: int, intra: bool, runner: Runner) -> (total: CompHistogram) {
    hists: [COMP_RATE_PARTS]CompHistogram
    job: RateJob = {comp = comp, width = width, count = count, from = planes, intra = intra, hists = &hists}
    parts: int = min(min(runner.parts, count), COMP_RATE_PARTS)
    if runner.run == nil || parts <= 1 { rateBody(0, 1, &job) } else { runner.run(runner.user, parts, rateBody, &job) }
    for part in hists { for bin in 0 ..< COMP_BINS { total.bins[bin] += part.bins[bin] } }
    return
}

// What the walk of the frame before leaves for the next frame (the state after it, not its planes: the frame the decoder shows is loaded again). With it a frame takes one step instead of the whole
// walk; the one thing it does not see is a source frame earlier than the last one edited while the effect sits on a later frame.
RateCache :: struct {
    valid: bool,
    frame, start, width, count: int,
    key: u64,
    fill: f64,                              // the debt after `frame`
    shown: int,                             // the frame the decoder showed at `frame`
}

// Walks the frames from the last keyframe to `frame`. Returns the bits the buffer is in debt before `frame` and the frame the decoder shows at `frame`: the last one that was sent (`frame` itself unless
// it was skipped).
// `planes` are used as scratch (any 12 planes of the size of a field); `load` gives the planes of a source frame. false when a frame could not be loaded.
RateReplay :: proc(comp: Compression, interval, frame, width, count: int, planes: ^MoshPlanes, load: MoshLoad, user: rawptr, runner: Runner = {}, cache: ^RateCache = nil, key: u64 = 0) -> (fill: f64, shown: int, ok: bool) {
    assert(interval > 0, "the buffer needs keyframes")
    start: int = MoshStart(comp, interval, frame)
    shown = start
    share: f64 = compBitsPerPixel(comp.bitrate) * f64(width * count)
    capacity: f64 = f64(comp.buffer_frames) * share
    if share <= 0 { return 0, frame, true }
    coarsest: f32 = compCoarsest(comp)
    before: f64
    now, sent, diff: [3][]f32 = planes.now, planes.before, planes.next      // the frame, the last frame that was sent, their difference
    first: int = start
    if cache != nil && cache.valid && cache.frame == frame - 1 && cache.start == start && cache.key == key && cache.width == width && cache.count == count && frame > start {
        if !load(user, cache.shown, sent) { cache.valid = false; return 0, frame, false }
        fill, shown, first = cache.fill, cache.shown, frame
    }
    for f in first ..= frame {
        if f == frame { before = fill }
        if !load(user, f, now) { if cache != nil { cache.valid = false }; return 0, frame, false }
        if f == start {
            hist: CompHistogram = rateHistogram(comp, now, width, count, true, runner)
            _, bits, _ := compFit(&hist, 1, coarsest, share + capacity)
            fill = min(capacity, max(0, bits - share))
        } else {
            for plane in 0 ..< 3 { for k in 0 ..< len(now[plane]) { diff[plane][k] = now[plane][k] - sent[plane][k] } }
            hist: CompHistogram = rateHistogram(comp, diff, width, count, false, runner)
            room: f64 = share + max(0, capacity - fill)
            _, bits, fits := compFit(&hist, 1, coarsest, room)
            if !fits && fill > 0 {
                fill = max(0, fill - share)                         // nothing is sent: the buffer drains
                continue
            }
            fill = min(capacity, max(0, fill + bits - share))
        }
        shown = f
        now, sent = sent, now
    }
    if cache != nil { cache^ = {valid = true, frame = frame, start = start, width = width, count = count, key = key, fill = fill, shown = shown} }
    return before, shown, true
}

@(test)
testRateReplay :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, height: int = 32, 32
    storage: []f32 = make([]f32, 12 * width * height)
    test, planes := moshSetup(width, height, 6, 3, storage)
    // frames of grain that is new in every frame: nothing is cheap to send as a difference
    state: u32 = 12345
    for n in 0 ..< 6 { for p in 0 ..< 3 { for k in 0 ..< width * height {
        state = state * 1664525 + 1013904223
        test.frames[n][p][k] = f32(state >> 8) / f32(1 << 24)
    } } }
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.keyframes, comp.bitrate, comp.buffer_frames = true, 6, 0.9, 1     // a share far below what the grain needs
    fill, shown, ok := RateReplay(comp, 6, 0, width, height, &planes, moshTestLoad, &test)
    testing.expect(t, ok && fill == 0 && shown == 0, "a keyframe starts with a free buffer")
    fill, shown, ok = RateReplay(comp, 6, 1, width, height, &planes, moshTestLoad, &test)
    testing.expect(t, ok && fill > 0, "the keyframe borrowed from the buffer")
    testing.expect(t, shown == 0, "the next frame does not fit: the keyframe stays")
    _, shown, _ = RateReplay(comp, 6, 5, width, height, &planes, moshTestLoad, &test)
    testing.expect(t, shown < 5, "a starved stream freezes")
    // the coarsest quantiser the limit may reach (a scale of 8) still leaves grain more than two bits a pixel, so the generous share is tried on a picture that is cheap to send: a slow ramp
    for n in 0 ..< 6 { for p in 0 ..< 3 { for k in 0 ..< width * height { test.frames[n][p][k] = 0.002 * f32(k % width) + 0.001 * f32(n) } } }
    comp.bitrate = 0.001                                                                 // about two bits a pixel: all of it fits
    fill, shown, ok = RateReplay(comp, 6, 4, width, height, &planes, moshTestLoad, &test)
    testing.expectf(t, ok && shown == 4 && fill == 0, "a generous share sends every frame: ok %v shown %v fill %v", ok, shown, fill)
}

@(test)
testRateCache :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, height: int = 32, 32
    storage: []f32 = make([]f32, 12 * width * height)
    test, planes := moshSetup(width, height, 8, 3, storage)
    state: u32 = 99
    for n in 0 ..< 8 { for p in 0 ..< 3 { for k in 0 ..< width * height {
        state = state * 1664525 + 1013904223
        test.frames[n][p][k] = f32(state >> 8) / f32(1 << 24)
    } } }
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.keyframes, comp.bitrate, comp.buffer_frames = true, 8, 0.8, 2
    cache: RateCache
    for frame in 0 ..< 8 {
        fill, shown, ok := RateReplay(comp, 8, frame, width, height, &planes, moshTestLoad, &test, {}, &cache, 1)
        fill2, shown2, ok2 := RateReplay(comp, 8, frame, width, height, &planes, moshTestLoad, &test)
        testing.expect(t, ok && ok2 && fill == fill2 && shown == shown2, "the step on the cache gives the walk")
    }
}
