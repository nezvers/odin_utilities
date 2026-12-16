// What the exact effect needs of the frames before (keyframes, datamosh, lost blocks, the buffer of the bitrate limit, woven fields): `ProcessorProcess` keeps the pictures it was given, so the
// frames of a clip given in order come out as in the plug-in (openfx/example_ntsc ntsc.odin, whose render this follows). For a frame that was not given stands the newest one before it, and for
// the ones before the clip its first picture: a clip may start anywhere between two keyframes.
package godot_ntsc

import "core:hash"
import "core:slice"
import "core:testing"
import ntsc "../../openfx/example_ntsc"

// A picture given to `ProcessorProcess`, RGBA8
Remembered :: struct {
    frame: int,
    pixels: []u8,
}

History :: struct {
    frames: [dynamic]Remembered,            // ordered by frame
    width, height: int,
    // a frame after the one before takes a step of each replay instead of the whole walk
    mosh: ntsc.MoshCache,
    rate: ntsc.RateCache,
    video: ntsc.Video1Cache,
}

// What the frames before are used for, in one render
Temporal :: struct {
    comp: ntsc.Compression,                 // with `buffer_frames` and `key_frame` of this frame
    interval: int,                          // frames between keyframes (0: none)
    previous, mosh, rate, video, woven: bool,
    source_rate, camera_rate: f32,          // frames a second of the clip and of a slow camera (0: it takes every frame)
}

TemporalOf :: proc(settings: ^ntsc.Settings, frame: int, source_rate: f32) -> (temporal: Temporal) {
    comp: ntsc.Compression = settings.compression
    temporal.source_rate = source_rate if source_rate > 0 else 30
    temporal.interval = ntsc.MoshInterval(comp.keyframes, f64(temporal.source_rate))
    comp.key_frame = ntsc.MoshIsKeyFrame(temporal.interval, frame) || (comp.hold && comp.hold_until == frame)
    comp.buffer_frames = ntsc.rateBufferFrames(comp.buffer, temporal.source_rate, temporal.interval)
    temporal.comp = comp
    temporal.previous = comp.enabled && comp.loss > 0 && comp.concealment == .LAST_PICTURE
    temporal.mosh = ntsc.moshWanted(comp, temporal.interval)
    temporal.rate = ntsc.rateWanted(comp, temporal.interval)
    temporal.video = ntsc.videoWanted(comp, temporal.interval)
    temporal.woven = settings.camera.enabled && (settings.camera.fields == .WOVEN || settings.camera.fields == .BLENDED)
    temporal.camera_rate = settings.camera.frame_rate if settings.camera.enabled else 0
    return
}

HistoryClear :: proc(history: ^History) {
    for remembered in history.frames { delete(remembered.pixels) }
    clear(&history.frames)
    history.mosh, history.rate, history.video = {}, {}, {}
}

HistoryDestroy :: proc(history: ^History) {
    HistoryClear(history)
    delete(history.frames)
    history^ = {}
}

// Keeps the picture of `frame` and forgets what no replay of it or of a later frame reads. A frame that is not after the ones kept starts over from there.
HistoryRemember :: proc(history: ^History, temporal: Temporal, rgba: []u8, width, height, frame: int) {
    if width != history.width || height != history.height {
        HistoryClear(history)
        history.width, history.height = width, height
    }
    if temporal.interval == 0 && !temporal.comp.hold && !temporal.woven && !temporal.previous && temporal.camera_rate <= 0 {
        HistoryClear(history)
        return
    }
    // the oldest that is still read: the last keyframe the decoder got, the frame before this one and the one a slow camera holds
    oldest: int = frame - 1
    if temporal.camera_rate > 0 { oldest = min(oldest, int(ntsc.FrameHoldTime(f64(frame), f64(temporal.camera_rate), f64(temporal.source_rate))) - 1) }
    if temporal.interval > 0 || temporal.comp.hold { oldest = min(oldest, ntsc.MoshStart(temporal.comp, temporal.interval, frame)) }
    // (the newest picture at or before it stays: it stands for the frames up to the next one)
    for len(history.frames) > 1 && history.frames[1].frame <= oldest && oldest < frame {
        delete(history.frames[0].pixels)
        ordered_remove(&history.frames, 0)
    }
    for len(history.frames) > 0 && history.frames[len(history.frames) - 1].frame >= frame {
        delete(pop(&history.frames).pixels)
    }
    append(&history.frames, Remembered{frame, slice.clone(rgba)})
}

// The picture of `frame`: the newest given at or before it, else the first
HistoryFind :: proc(history: ^History, frame: int) -> (pixels: []u8, found: bool) {
    if len(history.frames) == 0 { return nil, false }
    #reverse for remembered in history.frames {
        if remembered.frame <= frame { return remembered.pixels, true }
    }
    return history.frames[0].pixels, true
}

// Whether the clip has a frame before this one
HistoryHasBefore :: proc(history: ^History, frame: int) -> bool {
    return len(history.frames) > 0 && history.frames[0].frame < frame
}

// A key of everything the replays depend on but the pictures
HistoryKey :: proc(values: ^ntsc.ControlValues, frame_mul: int, comp: ntsc.Compression = {}) -> u64 {
    hold: u64 = (u64(comp.hold_from) << 1 | u64(comp.hold)) * 0x9E3779B97F4A7C15 + u64(comp.hold_until)
    return hash.fnv64a(slice.to_bytes(slice.enumerated_array(values)), (u64(0xcbf29ce484222325) ~ u64(frame_mul)) ~ hold)
}

// The planes of an RGBA8 picture: the rows of `field`, as the render loads its source
PictureLoad :: proc(rgba: []u8, width, height: int, field: ntsc.Field, into: [3][]f32, row: []f32) {
    workspace: ntsc.Workspace = {width = width, height = height, y = into[0], i = into[1], q = into[2]}
    for y in 0 ..< height {
        source: []u8 = rgba[y * width * 4:][:width * 4]
        for &value, k in row[:width * 4] { value = f32(source[k]) / 255 }
        ntsc.FieldLoadRow(&workspace, field, y, row)
    }
}

@(private="file")
historyFrames :: proc(processor: ^Processor, pictures: [][]u8, width, height: int) -> (outputs: [][]u8) {
    outputs = make([][]u8, len(pictures), context.temp_allocator)
    for picture, frame in pictures {
        outputs[frame] = slice.clone(picture, context.temp_allocator)
        ProcessorProcess(processor, outputs[frame], width, height, frame)
    }
    return
}

@(private="file")
historyDifference :: proc(a, b: []u8) -> (mean: f64) {
    for value, k in a { mean += abs(f64(value) - f64(b[k])) }
    return mean / f64(len(a))
}

// Vertical stripes, or the same turned over
@(private="file")
historyStripes :: proc(width, height: int, turned: bool) -> []u8 {
    rgba: []u8 = make([]u8, width * height * 4, context.temp_allocator)
    for y in 0 ..< height {
        for x in 0 ..< width {
            light: bool = ((x if !turned else y) / 24) % 2 == 0
            v: u8 = 200 if light else 40
            rgba[(y * width + x) * 4], rgba[(y * width + x) * 4 + 1], rgba[(y * width + x) * 4 + 2], rgba[(y * width + x) * 4 + 3] = v, v, v, 255
        }
    }
    return rgba
}

@(test)
test_a_dropped_keyframe_keeps_the_picture_of_the_frames_that_were_given :: proc(t: ^testing.T) {
    width, height :: 96, 64
    processor: Processor
    ProcessorInit(&processor, 2)
    defer ProcessorDestroy(&processor)
    testing.expect(t, ProcessorStageSet(&processor, "compression", true))
    testing.expect(t, ProcessorSet(&processor, "compression_quality", 0.95) && ProcessorSet(&processor, "compression_keyframes", 0.1) && ProcessorSet(&processor, "compression_datamosh", 1))
    first, second := historyStripes(width, height, false), historyStripes(width, height, true)
    // a keyframe every 3 frames at 30 a second: frame 3 is thrown away
    outputs: [][]u8 = historyFrames(&processor, {first, first, first, second}, width, height)
    old, new: f64 = historyDifference(outputs[3], outputs[2]), historyDifference(outputs[3], second)
    testing.expectf(t, old < new * 0.5, "the old picture stays: %v from it, %v from the new one", old, new)
    testing.expect_value(t, len(processor.history.frames), 4)
    // the same frame again: the same picture, from the pictures that were kept
    again: []u8 = slice.clone(second, context.temp_allocator)
    ProcessorProcess(&processor, again, width, height, 3)
    testing.expect(t, slice.equal(again, outputs[3]), "a frame given twice comes out the same")
    // a jump far ahead: the old pictures are too old to be read, the new one starts over
    alone: []u8 = slice.clone(second, context.temp_allocator)
    fresh: Processor
    ProcessorInit(&fresh, 2)
    defer ProcessorDestroy(&fresh)
    fresh.values, fresh.dirty = processor.values, true
    ProcessorProcess(&fresh, alone, width, height, 500)
    copy(again, second)
    ProcessorProcess(&processor, again, width, height, 500)
    testing.expectf(t, historyDifference(again, alone) < 1, "a jump far ahead starts over: %v", historyDifference(again, alone))
}

@(test)
test_a_clip_that_starts_between_keyframes_holds_its_first_picture_before_it :: proc(t: ^testing.T) {
    width, height :: 96, 64
    processor: Processor
    ProcessorInit(&processor, 2)
    defer ProcessorDestroy(&processor)
    ProcessorStageSet(&processor, "compression", true)
    ProcessorSet(&processor, "compression_quality", 0.95)
    ProcessorSet(&processor, "compression_keyframes", 1)
    ProcessorSet(&processor, "compression_datamosh", 1)
    first, second := historyStripes(width, height, false), historyStripes(width, height, true)
    before: []u8 = slice.clone(first, context.temp_allocator)
    ProcessorProcess(&processor, before, width, height, 29)
    after: []u8 = slice.clone(second, context.temp_allocator)
    ProcessorProcess(&processor, after, width, height, 30)
    old, new: f64 = historyDifference(after, before), historyDifference(after, second)
    testing.expectf(t, old < new * 0.5, "the dropped keyframe keeps the first picture: %v from it, %v from the new one", old, new)
}

@(test)
test_nothing_is_kept_when_every_frame_is_coded_alone :: proc(t: ^testing.T) {
    width, height :: 32, 32
    processor: Processor
    ProcessorInit(&processor, 1)
    defer ProcessorDestroy(&processor)
    picture: []u8 = historyStripes(width, height, false)
    ProcessorStageSet(&processor, "compression", true)
    ProcessorProcess(&processor, picture, width, height, 0)
    testing.expect_value(t, len(processor.history.frames), 0)
    ProcessorSet(&processor, "compression_keyframes", 1)
    ProcessorProcess(&processor, picture, width, height, 0)
    ProcessorProcess(&processor, picture, width, height, 1)
    testing.expect_value(t, len(processor.history.frames), 2)
    ProcessorSet(&processor, "compression_keyframes", 0)
    ProcessorProcess(&processor, picture, width, height, 2)
    testing.expect_value(t, len(processor.history.frames), 0)
}

// Vertical stripes moved `shift` pixels, the picture of a clip where something moves
@(private="file")
historyMoved :: proc(width, height, shift: int) -> []u8 {
    rgba: []u8 = make([]u8, width * height * 4, context.temp_allocator)
    for y in 0 ..< height {
        for x in 0 ..< width {
            v: u8 = 200 if ((x + shift) / 24) % 2 == 0 else 40
            rgba[(y * width + x) * 4], rgba[(y * width + x) * 4 + 1], rgba[(y * width + x) * 4 + 2], rgba[(y * width + x) * 4 + 3] = v, v, v, 255
        }
    }
    return rgba
}

// Only the camera, with everything that changes the levels of the picture off: what is left is which frame each line comes from
@(private="file")
historyCameraOnly :: proc(processor: ^Processor, fields: f64, frame_rate: f64) {
    for stage in STAGES { ProcessorStageSet(processor, stage.name, false) }
    ProcessorStageSet(processor, "camera", true)
    for control in ([?]struct{name: string, value: f64}{
        {"camera_noise", 0}, {"camera_reduction", 0}, {"camera_sharpen", 0}, {"camera_smear", 0}, {"camera_response", 0}, {"camera_low_light", 0},
        {"camera_fields", fields}, {"camera_frame_rate", frame_rate}, {"use_field", 3},
    }) { assert(ProcessorSet(processor, control.name, control.value)) }
}

// The lines of a picture that start at an even or an odd row
@(private="file")
historyLines :: proc(a, b: []u8, width: int, odd: bool) -> (mean: f64) {
    rows: int = len(a) / (width * 4)
    count: int
    for y := 1 if odd else 0; y < rows; y += 2 {
        mean += historyDifference(a[y * width * 4:][:width * 4], b[y * width * 4:][:width * 4])
        count += 1
    }
    return mean / f64(count)
}

@(test)
test_woven_fields_take_the_odd_lines_from_the_frame_before :: proc(t: ^testing.T) {
    width, height :: 96, 64
    before, now: []u8 = historyMoved(width, height, 0), historyMoved(width, height, 12)
    results: [3][]u8
    for fields, k in ([3]f64{0, 2, 3}) {
        processor: Processor
        ProcessorInit(&processor, 1)
        defer ProcessorDestroy(&processor)
        historyCameraOnly(&processor, fields, 0)
        outputs: [][]u8 = historyFrames(&processor, {before, now}, width, height)
        results[k] = outputs[1]
    }
    testing.expectf(t, historyDifference(before, now) > 20, "the two frames differ")
    // progressive: the frame itself
    testing.expectf(t, historyDifference(results[0], now) < 1.5, "progressive is the frame: %v", historyDifference(results[0], now))
    // woven, as the plug-in reads it (even lines of the frame, odd lines of the one before)
    even, odd: f64 = historyLines(results[1], now, width, false), historyLines(results[1], before, width, true)
    testing.expectf(t, even < 1.5 && odd < 1.5, "woven: even lines from this frame %v, odd lines from the one before %v off", even, odd)
    // blended: every line is a mix, so none of them is the frame or the one before
    testing.expectf(t, historyLines(results[2], now, width, false) > 3 && historyLines(results[2], before, width, true) > 3, "blended mixes the lines")
}

@(test)
test_a_slow_camera_shows_the_frame_it_took_last :: proc(t: ^testing.T) {
    width, height :: 96, 64
    pictures: [][]u8 = make([][]u8, 5, context.temp_allocator)
    for &picture, k in pictures { picture = historyMoved(width, height, 12 * k) }
    processor: Processor
    ProcessorInit(&processor, 1)
    defer ProcessorDestroy(&processor)
    // 10 frames a second of a clip of 30: it takes every third one
    historyCameraOnly(&processor, 0, 10)
    outputs: [][]u8 = historyFrames(&processor, pictures, width, height)
    for frame in 0 ..< len(pictures) {
        taken: int = int(ntsc.FrameHoldTime(f64(frame), 10, 30))
        testing.expectf(t, historyDifference(outputs[frame], pictures[taken]) < 1.5, "frame %d shows frame %d: %v off", frame, taken, historyDifference(outputs[frame], pictures[taken]))
    }
    testing.expect(t, historyDifference(outputs[2], pictures[2]) > 3, "and not its own")
}
