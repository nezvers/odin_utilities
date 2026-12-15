#+build !js
package godot_ntsc

// `process_image` against the plug-in itself: the plug-in renders the frames of a clip through the mock host (each source frame is the image of its own time, as a host that caches frames
// gives them) and `ProcessorProcess` gets the same frames in order with the same control values. A file of its own: it is an end to end test of two packages, not of one file.

import "core:c"
import "core:fmt"
import "core:testing"
import ofx "../../openfx"
import ntsc "../../openfx/example_ntsc"

PLUGIN_WIDTH, PLUGIN_HEIGHT :: 96, 64

// A frame of a clip where stripes move and a gradient stays, as 8 bit values
@(private="file")
pluginFrame :: proc(k: int) -> []u8 {
    rgba: []u8 = make([]u8, PLUGIN_WIDTH * PLUGIN_HEIGHT * 4, context.temp_allocator)
    for y in 0 ..< PLUGIN_HEIGHT {
        for x in 0 ..< PLUGIN_WIDTH {
            stripe: bool = ((x + 11 * k) / 16) % 2 == 0
            at: int = (y * PLUGIN_WIDTH + x) * 4
            rgba[at] = u8(40 + (160 if stripe else int(0)) * (PLUGIN_HEIGHT - y) / PLUGIN_HEIGHT)
            rgba[at + 1] = u8(60 + (120 if stripe else int(0)))
            rgba[at + 2] = u8(30 + x * 2)
            rgba[at + 3] = 255
        }
    }
    return rgba
}

// The picture as the host holds it: floats, the bottom row first
@(private="file")
pluginHostImage :: proc(rgba: []u8) -> []f32 {
    image: []f32 = make([]f32, len(rgba), context.temp_allocator)
    for y in 0 ..< PLUGIN_HEIGHT {
        for x in 0 ..< PLUGIN_WIDTH * 4 {
            image[(PLUGIN_HEIGHT - 1 - y) * PLUGIN_WIDTH * 4 + x] = f32(rgba[y * PLUGIN_WIDTH * 4 + x]) / 255
        }
    }
    return image
}

// The mean difference (of 255) of the colours of frame `k` between the plug-in and `ProcessorProcess`, for the settings of `processor` at the frame rate of the clip
@(private="file")
pluginDifferences :: proc(t: ^testing.T, processor: ^Processor, frames: int, rate: f64) -> (differences: []f64) {
    // the planes of a picture do not fit the 64 KB arena of the mock
    ofx.OfxMockThreadsStats()       // the first call of a thread resets its settings
    ofx.OfxMockMemoryUseHeap(true)
    defer ofx.OfxMockMemoryUseHeap(false)
    mock: ^ofx.OfxMockHost = new(ofx.OfxMockHost)
    defer free(mock)
    ofx.OfxMockHostInit(mock)
    plugin: ^ofx.OfxPlugin = ntsc.OfxGetPlugin(0)
    plugin.setHost(&mock.host)
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(mock)
    testing.expect_value(t, ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_LOAD), ofx.OFX_STAT_OK)
    defer ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_UNLOAD)
    testing.expect_value(t, ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)), ofx.OFX_STAT_OK)
    in_args: ofx.OfxMockSet
    testing.expect_value(t, ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&in_args)), ofx.OFX_STAT_OK)
    ofx.OfxMockSetDouble(&mock.sets[1], ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RATE, rate)
    // the controls of the processor, one by one
    for info, control in ntsc.CONTROLS {
        value: f64 = processor.values[control]
        ok: bool = ofx.OfxMockParamSetDoubles(mock, info.name, c.double(value)) if info.kind == .DOUBLE else ofx.OfxMockParamSetInts(mock, info.name, c.int(value))
        testing.expectf(t, ok, "the plug-in has no parameter %s", info.name)
    }
    testing.expect_value(t, ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), ofx.OFX_STAT_OK)
    defer ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_DESTROY_INSTANCE, rawptr(effect))
    sources: [dynamic][]u8 = make([dynamic][]u8, context.temp_allocator)
    hosted: [dynamic][]f32 = make([dynamic][]f32, context.temp_allocator)
    for k in 0 ..< frames {
        append(&sources, pluginFrame(k))
        append(&hosted, pluginHostImage(sources[k]))
        testing.expect(t, ofx.OfxMockSetClipImageAt(mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, f64(k), raw_data(hosted[k]), PLUGIN_WIDTH, PLUGIN_HEIGHT, PLUGIN_WIDTH * 16, ofx.OFX_BIT_DEPTH_FLOAT))
    }
    output: []f32 = make([]f32, PLUGIN_WIDTH * PLUGIN_HEIGHT * 4, context.temp_allocator)
    testing.expect(t, ofx.OfxMockSetClipImage(mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, raw_data(output), PLUGIN_WIDTH, PLUGIN_HEIGHT, PLUGIN_WIDTH * 16, ofx.OFX_BIT_DEPTH_FLOAT))
    args: ofx.OfxMockSet
    for v, i in ([4]c.int{0, 0, PLUGIN_WIDTH, PLUGIN_HEIGHT}) { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    differences = make([]f64, frames, context.temp_allocator)
    for k in 0 ..< frames {
        ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, f64(k))
        testing.expect_value(t, ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args)), ofx.OFX_STAT_OK)
        mine: []u8 = make([]u8, len(sources[k]), context.temp_allocator)
        copy(mine, sources[k])
        testing.expect(t, ProcessorProcess(processor, mine, PLUGIN_WIDTH, PLUGIN_HEIGHT, k, f32(rate)))
        sum: f64
        for y in 0 ..< PLUGIN_HEIGHT {
            for x in 0 ..< PLUGIN_WIDTH {
                for channel in 0 ..< 3 {
                    theirs: f64 = f64(output[(PLUGIN_HEIGHT - 1 - y) * PLUGIN_WIDTH * 4 + x * 4 + channel]) * 255
                    sum += abs(theirs - f64(mine[(y * PLUGIN_WIDTH + x) * 4 + channel]))
                }
            }
        }
        differences[k] = sum / f64(PLUGIN_WIDTH * PLUGIN_HEIGHT * 3)
    }
    return
}

@(test)
test_process_image_gives_the_pictures_of_the_plugin_for_the_camera_fields_and_a_slow_camera :: proc(t: ^testing.T) {
    Case :: struct {
        name: string,
        controls: []struct{name: string, value: f64},
    }
    cases: []Case = {
        {"progressive", {}},
        {"woven", {{"camera_fields", 2}}},
        {"blended", {{"camera_fields", 3}}},
        {"slow camera", {{"camera_frame_rate", 10}}},
        {"woven, slow camera", {{"camera_fields", 2}, {"camera_frame_rate", 10}}},
        {"woven, webcam sensor", {{"camera_fields", 2}, {"camera_sensor", 1}}},
    }
    for entry in cases {
        processor: Processor
        ProcessorInit(&processor, 1)
        defer ProcessorDestroy(&processor)
        for stage in STAGES { ProcessorStageSet(&processor, stage.name, false) }
        ProcessorStageSet(&processor, "camera", true)
        // noise left on in the camera would differ by the thread count of the bands only if it did; the fields are what is compared
        assert(ProcessorSet(&processor, "use_field", 3))
        for control in entry.controls { assert(ProcessorSet(&processor, control.name, control.value)) }
        differences: []f64 = pluginDifferences(t, &processor, 6, 30)
        for difference, k in differences {
            testing.expectf(t, difference < 0.6, "%s, frame %d: %.2f of 255 from the plug-in", entry.name, k, difference)
        }
        fmt.println(entry.name, differences)
    }
}
