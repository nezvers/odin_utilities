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
    comp.key_frame = ntsc.MoshIsKeyFrame(temporal.interval, frame)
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
    if temporal.interval == 0 && !temporal.woven && !temporal.previous && temporal.camera_rate <= 0 {
        HistoryClear(history)
        return
    }
    // the oldest that is still read: the last keyframe the decoder got, the frame before this one and the one a slow camera holds
    oldest: int = frame - 1
    if temporal.camera_rate > 0 { oldest = min(oldest, int(ntsc.FrameHoldTime(f64(frame), f64(temporal.camera_rate), f64(temporal.source_rate))) - 1) }
    if temporal.interval > 0 { oldest = min(oldest, ntsc.MoshStart(temporal.comp, temporal.interval, frame)) }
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
HistoryKey :: proc(values: ^ntsc.ControlValues, frame_mul: int) -> u64 {
    return hash.fnv64a(slice.to_bytes(slice.enumerated_array(values)), u64(0xcbf29ce484222325) ~ u64(frame_mul))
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
