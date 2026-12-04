// An example OpenFX image effect plug-in written with the openfx package: it describes an "Invert" filter (source and output clip,
// RGBA, byte and float; parameters amount, tint and mode). Build it as a DLL: `odin build openfx/example_invert -build-mode:dll -out:Invert.ofx`.
// The render action inverts the RGB of the render window in proportion to the "amount" parameter (1: a full invert) and copies alpha.
package invert

import "core:c"
import ofx ".."

@(private="file") host: ^ofx.OfxHost
@(private="file") properties: ^ofx.OfxPropertySuiteV1
@(private="file") effects: ^ofx.OfxImageEffectSuiteV1
@(private="file") parameters: ^ofx.OfxParameterSuiteV1
@(private="file") interacts: ^ofx.OfxInteractSuiteV1       // with the draw suite optional: a host without overlays still gets the filter
@(private="file") drawing: ^ofx.OfxDrawSuiteV1
@(private="file") messages: ^ofx.OfxMessageSuiteV1        // optional too: no message or progress without them
@(private="file") progress: ^ofx.OfxProgressSuiteV1
@(private="file") timeline: ^ofx.OfxTimeLineSuiteV1      // optional: the strip at the top of the overlay needs it

// What an instance reads from its parameters and what its overlay and sequences keep: the host finds it again through the
// OfxPropInstanceData of the effect. The instances live in a fixed pool (a plug-in does not grow, creating one more than INSTANCES fails).
INSTANCES :: 4
Instance :: struct {
    in_use:           bool,
    amount:           f64,
    tint:             [3]f64,
    mode:             i32,
    dragging:         bool,       // the pen went down on the overlay and has not come up
    dragging_time:    bool,       // the pen went down in the timeline strip
    sequence_renders: int,        // renders since the begin of a sequence, told to the user when it ends
}
@(private="file") pool: [INSTANCES]Instance

// The instance of an effect from its instance data; with `make` a missing one is taken from the pool.
@(private="file")
instanceOf :: proc "contextless" (effect: ofx.OfxImageEffectHandle, make: bool) -> ^Instance {
    effect_set: ofx.OfxPropertySetHandle
    if ofx.OfxFailed(effects.getPropertySet(effect, &effect_set)) { return nil }
    if pointer, status := ofx.OfxPropGetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA); !ofx.OfxFailed(status) && pointer != nil { return cast(^Instance)pointer }
    if !make { return nil }
    for &slot in pool {
        if slot.in_use { continue }
        slot = {in_use = true}
        ofx.OfxPropSetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA, &slot)
        return &slot
    }
    return nil
}

@(private="file")
instanceFree :: proc "contextless" (effect: ofx.OfxImageEffectHandle) {
    inst: ^Instance = instanceOf(effect, false)
    if inst == nil { return }
    inst^ = {}
    effect_set: ofx.OfxPropertySetHandle
    if ofx.OfxFailed(effects.getPropertySet(effect, &effect_set)) { return }
    ofx.OfxPropSetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA, nil)
}

@(private="file")
setHost :: proc "c" (given: ^ofx.OfxHost) {
    host = given
}

@(private="file")
mainEntry :: proc "c" (action: cstring, handle: rawptr, in_args: ofx.OfxPropertySetHandle, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    switch action {
    case ofx.OFX_ACTION_LOAD:
        properties = ofx.OfxFetchSuite(host, ofx.OfxPropertySuiteV1, ofx.OFX_PROPERTY_SUITE, 1)
        effects = ofx.OfxFetchSuite(host, ofx.OfxImageEffectSuiteV1, ofx.OFX_IMAGE_EFFECT_SUITE, 1)
        parameters = ofx.OfxFetchSuite(host, ofx.OfxParameterSuiteV1, ofx.OFX_PARAMETER_SUITE, 1)
        interacts = ofx.OfxFetchSuite(host, ofx.OfxInteractSuiteV1, ofx.OFX_INTERACT_SUITE, 1)
        drawing = ofx.OfxFetchSuite(host, ofx.OfxDrawSuiteV1, ofx.OFX_DRAW_SUITE, 1)
        messages = ofx.OfxFetchSuite(host, ofx.OfxMessageSuiteV1, ofx.OFX_MESSAGE_SUITE, 1)
        timeline = ofx.OfxFetchSuite(host, ofx.OfxTimeLineSuiteV1, ofx.OFX_TIME_LINE_SUITE, 1)
        progress = ofx.OfxFetchSuite(host, ofx.OfxProgressSuiteV1, ofx.OFX_PROGRESS_SUITE, 1)
        if properties == nil || effects == nil || parameters == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        properties = nil
        effects = nil
        parameters = nil
        interacts = nil
        drawing = nil
        pool = {}
        messages = nil
        progress = nil
        timeline = nil
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        return describe(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_CREATE_INSTANCE:
        // A new instance reads its parameters again from the host: they may have changed while there was none.
        return readParameters(ofx.OfxImageEffectHandle(handle), true)
    case ofx.OFX_ACTION_DESTROY_INSTANCE:
        instanceFree(ofx.OfxImageEffectHandle(handle))
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_INSTANCE_CHANGED:
        return readParameters(ofx.OfxImageEffectHandle(handle), false)
    case ofx.OFX_IMAGE_EFFECT_ACTION_BEGIN_SEQUENCE_RENDER:
        inst: ^Instance = instanceOf(ofx.OfxImageEffectHandle(handle), false)
        if inst == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }
        inst.sequence_renders = 0
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_END_SEQUENCE_RENDER:
        // Sent also when a render of the sequence failed or was cancelled: this is where a plug-in gives back what the sequence held.
        if inst := instanceOf(ofx.OfxImageEffectHandle(handle), false); inst != nil && messages != nil {
            messages.message(handle, ofx.OFX_MESSAGE_MESSAGE, "invert-sequence", "sequence ended after %d renders", c.int(inst.sequence_renders))
        }
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_RENDER:
        return render(ofx.OfxImageEffectHandle(handle), in_args)
    case ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT:
        return describeInContext(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_IMAGE_EFFECT_ACTION_GET_TIME_DOMAIN:
        // A filter has the length of its source; this example is a generator of nothing, so it just claims 20 frames to show the question.
        ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 0, 0)
        ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 20, 1)
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_GET_REGION_OF_DEFINITION:
        return regionOfDefinition(ofx.OfxImageEffectHandle(handle), in_args, out_args)
    case ofx.OFX_IMAGE_EFFECT_ACTION_GET_REGIONS_OF_INTEREST:
        return regionsOfInterest(in_args, out_args)
    case ofx.OFX_IMAGE_EFFECT_ACTION_GET_FRAMES_NEEDED:
        return framesNeeded(in_args, out_args)
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

@(private="file")
describe :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    set: ofx.OfxPropertySetHandle
    if status := effects.getPropertySet(effect, &set); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetString(properties, set, ofx.OFX_PROP_LABEL, "Invert")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING, "Odin utilities")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_BYTE, 0)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_SHORT, 1)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 2)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_HALF, 3)
    ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_SINGLE_INSTANCE, 0)
    if interacts != nil && drawing != nil {
        ofx.OfxPropSetPointer(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_OVERLAY_INTERACT_V1, cast(rawptr)overlayEntry)
    }
    return ofx.OFX_STAT_OK
}

// The overlay: a bar over the picture with a handle at the position of "amount" (the picture width is 1). The pen scrubs it: down and
// moving with the button held set the parameter, which the host sees as a parameter change by the plug-in. One interact only, like the instance.
@(private="file")
overlayEntry :: proc "c" (action: cstring, handle: rawptr, in_args: ofx.OfxPropertySetHandle, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    switch action {
    case ofx.OFX_ACTION_DESCRIBE, ofx.OFX_ACTION_CREATE_INSTANCE, ofx.OFX_ACTION_DESTROY_INSTANCE:
        return ofx.OFX_STAT_OK
    case ofx.OFX_INTERACT_ACTION_DRAW:
        return overlayDraw(ofx.OfxInteractHandle(handle), in_args)
    case ofx.OFX_INTERACT_ACTION_PEN_DOWN:
        inst: ^Instance = overlayInstance(ofx.OfxInteractHandle(handle))
        if inst == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }
        inst.dragging, inst.dragging_time = true, false
        return overlayPen(ofx.OfxInteractHandle(handle), in_args, inst, true)
    case ofx.OFX_INTERACT_ACTION_PEN_MOTION:
        inst: ^Instance = overlayInstance(ofx.OfxInteractHandle(handle))
        if inst == nil || !inst.dragging { return ofx.OFX_STAT_REPLY_DEFAULT }
        return overlayPen(ofx.OfxInteractHandle(handle), in_args, inst, false)
    case ofx.OFX_INTERACT_ACTION_PEN_UP:
        inst: ^Instance = overlayInstance(ofx.OfxInteractHandle(handle))
        if inst != nil { inst.dragging, inst.dragging_time = false, false }
        return ofx.OFX_STAT_OK
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

// The instance the interact belongs to: its property set says which effect it is the overlay of.
@(private="file")
overlayInstance :: proc "contextless" (interact: ofx.OfxInteractHandle) -> ^Instance {
    set: ofx.OfxPropertySetHandle
    if ofx.OfxFailed(interacts.interactGetPropertySet(interact, &set)) { return nil }
    pointer, status := ofx.OfxPropGetPointer(properties, set, ofx.OFX_PROP_EFFECT_INSTANCE)
    if ofx.OfxFailed(status) { return nil }
    return instanceOf(ofx.OfxImageEffectHandle(pointer), false)
}

// The effect of an interact, and the size of its source (the canvas of the overlay is the picture, one unit a pixel).
@(private="file")
overlayEffect :: proc "contextless" (interact: ofx.OfxInteractHandle, time: f64) -> (effect: ofx.OfxImageEffectHandle, size: [2]f64, status: ofx.OfxStatus) {
    set: ofx.OfxPropertySetHandle
    if status = interacts.interactGetPropertySet(interact, &set); ofx.OfxFailed(status) { return }
    pointer: rawptr
    if pointer, status = ofx.OfxPropGetPointer(properties, set, ofx.OFX_PROP_EFFECT_INSTANCE); ofx.OfxFailed(status) { return }
    effect = ofx.OfxImageEffectHandle(pointer)
    clip: ofx.OfxImageClipHandle
    if status = effects.clipGetHandle(effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &clip, nil); ofx.OfxFailed(status) { return }
    bounds: ofx.OfxRectD
    if status = effects.clipGetRegionOfDefinition(clip, time, &bounds); ofx.OfxFailed(status) { return }
    size = {bounds.x2 - bounds.x1, bounds.y2 - bounds.y1}
    return
}

@(private="file")
amountParam :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> (param: ofx.OfxParamHandle, status: ofx.OfxStatus) {
    param_set: ofx.OfxParamSetHandle
    if status = effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return }
    status = parameters.paramGetHandle(param_set, "amount", &param, nil)
    return
}

@(private="file")
overlayDraw :: proc "contextless" (interact: ofx.OfxInteractHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    pointer: rawptr
    if pointer, status = ofx.OfxPropGetPointer(properties, in_args, ofx.OFX_INTERACT_PROP_DRAW_CONTEXT); ofx.OfxFailed(status) { return status }
    draw_context: ofx.OfxDrawContextHandle = ofx.OfxDrawContextHandle(pointer)
    effect, size, effect_status := overlayEffect(interact, time)
    if ofx.OfxFailed(effect_status) { return effect_status }
    param: ofx.OfxParamHandle
    if param, status = amountParam(effect); ofx.OfxFailed(status) { return status }
    amount: f64
    if amount, status = ofx.OfxParamGetDoubleAtTime(parameters, param, time); ofx.OfxFailed(status) { return status }

    x: f64 = amount * size.x
    grey: ofx.OfxRGBAColourF = {0.6, 0.6, 0.6, 1}
    yellow: ofx.OfxRGBAColourF = {1, 0.9, 0.1, 1}
    base: [2]ofx.OfxPointD = {{0, size.y * 0.5}, {size.x, size.y * 0.5}}
    bar: [2]ofx.OfxPointD = {{x, 0}, {x, size.y}}
    knob: [2]ofx.OfxPointD = {{x - 1, size.y * 0.5 - 1}, {x + 1, size.y * 0.5 + 1}}
    drawing.setLineWidth(draw_context, 2)
    drawing.setColour(draw_context, &grey)
    drawing.draw(draw_context, .LineStrip, raw_data(base[:]), 2)
    drawing.setColour(draw_context, &yellow)
    drawing.draw(draw_context, .LineStrip, raw_data(bar[:]), 2)
    drawing.draw(draw_context, .Rectangle, raw_data(knob[:]), 2)

    // The timeline strip along the top fifth of the picture with a marker at the time of the host: the pen moves the time there.
    if timeline != nil {
        first, last, now: f64
        if timeline.getTimeBounds(rawptr(effect), &first, &last) == ofx.OFX_STAT_OK && last > first && timeline.getTime(rawptr(effect), &now) == ofx.OFX_STAT_OK {
            strip: [2]ofx.OfxPointD = {{0, size.y * STRIP}, {size.x, size.y}}
            at: f64 = (clamp(now, first, last) - first) / (last - first) * size.x
            marker: [2]ofx.OfxPointD = {{at, size.y * STRIP}, {at, size.y}}
            dark: ofx.OfxRGBAColourF = {0.1, 0.1, 0.1, 1}
            white: ofx.OfxRGBAColourF = {1, 1, 1, 1}
            drawing.setColour(draw_context, &dark)
            drawing.draw(draw_context, .Rectangle, raw_data(strip[:]), 2)
            drawing.setColour(draw_context, &white)
            drawing.draw(draw_context, .LineStrip, raw_data(marker[:]), 2)
        }
    }
    return ofx.OFX_STAT_OK
}

STRIP :: 0.8      // the timeline strip is above this part of the picture height

// A pen position sets amount to its place along the picture width (0 at the left edge, 1 at the right).
@(private="file")
overlayPen :: proc "contextless" (interact: ofx.OfxInteractHandle, in_args: ofx.OfxPropertySetHandle, inst: ^Instance, pen_went_down: bool) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    x: f64
    if x, status = ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_INTERACT_PROP_PEN_POSITION, 0); ofx.OfxFailed(status) { return status }
    y: f64
    if y, status = ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_INTERACT_PROP_PEN_POSITION, 1); ofx.OfxFailed(status) { return status }
    effect, size, effect_status := overlayEffect(interact, time)
    if ofx.OfxFailed(effect_status) { return effect_status }
    // A pen that goes down in the strip scrubs the timeline until it comes up, anywhere else it scrubs amount.
    if pen_went_down { inst.dragging_time = timeline != nil && y > size.y * STRIP }
    if inst.dragging_time {
        first, last: f64
        if status = timeline.getTimeBounds(rawptr(effect), &first, &last); ofx.OfxFailed(status) { return status }
        if status = timeline.gotoTime(rawptr(effect), first + clamp(x / size.x, 0, 1) * (last - first)); ofx.OfxFailed(status) { return status }
        return interacts.interactRedraw(interact)
    }
    param: ofx.OfxParamHandle
    if param, status = amountParam(effect); ofx.OfxFailed(status) { return status }
    if status = ofx.OfxParamSetDouble(parameters, param, clamp(x / size.x, 0, 1)); ofx.OfxFailed(status) { return status }
    if status = readParameters(effect, false); ofx.OfxFailed(status) { return status }
    return interacts.interactRedraw(interact)
}

@(private="file")
describeInContext :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    names: [2]cstring = {ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}
    for name in names {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA, 0)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGB, 1)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_ALPHA, 2)
    }

    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    definition: ofx.OfxPropertySetHandle
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_DOUBLE, "amount", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 0.5)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MIN, 0)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MAX, 1)
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_RGB, "tint", &definition); ofx.OfxFailed(status) { return status }
    for value, i in ([3]f64{1, 1, 1}) { ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, value, i32(i)) }
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_CHOICE, "mode", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 1)
    for label, i in ([3]cstring{"Off", "RGB", "Red only"}) { ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_CHOICE_OPTION, label, i32(i)) }
    return ofx.OFX_STAT_OK
}

// A pixel by pixel filter: the output is as large as the source...
@(private="file")
regionOfDefinition :: proc "contextless" (effect: ofx.OfxImageEffectHandle, in_args, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    clip: ofx.OfxImageClipHandle
    if status = effects.clipGetHandle(effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &clip, nil); ofx.OfxFailed(status) { return status }
    bounds: ofx.OfxRectD
    if status = effects.clipGetRegionOfDefinition(clip, time, &bounds); ofx.OfxFailed(status) { return status }
    for v, i in ([4]f64{bounds.x1, bounds.y1, bounds.x2, bounds.y2}) {
        ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_EFFECT_PROP_REGION_OF_DEFINITION, v, i32(i))
    }
    return ofx.OFX_STAT_OK
}

// ...needs exactly the region that is asked for of the source...
@(private="file")
regionsOfInterest :: proc "contextless" (in_args, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    for i in 0 ..< 4 {
        v, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_REGION_OF_INTEREST, i32(i))
        if ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_CLIP_PROP_ROI_PREFIX + ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, v, i32(i))
    }
    return ofx.OFX_STAT_OK
}

// ...at the same time.
@(private="file")
framesNeeded :: proc "contextless" (in_args, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    for i in 0 ..< 2 {
        ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX + ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, time, i32(i))
    }
    return ofx.OFX_STAT_OK
}

// Read the parameters into the instance and tell the host where it is. Runs on create and when a parameter changed.
@(private="file")
readParameters :: proc "contextless" (effect: ofx.OfxImageEffectHandle, make: bool) -> ofx.OfxStatus {
    instance: ^Instance = instanceOf(effect, make)
    if instance == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE if !make else ofx.OFX_STAT_ERR_MEMORY }
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    handle: ofx.OfxParamHandle
    status: ofx.OfxStatus
    if status = parameters.paramGetHandle(param_set, "amount", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.amount, status = ofx.OfxParamGetDouble(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, "tint", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.tint, status = ofx.OfxParamGetRGB(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, "mode", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.mode, status = ofx.OfxParamGetInt(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    return ofx.OFX_STAT_OK
}

@(private="file")
render :: proc "contextless" (effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    instance: ^Instance = instanceOf(effect, false)
    if instance == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }          // before create or after destroy: nothing to render with
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    window: [4]i32
    for i in 0 ..< 4 {
        window[i], status = ofx.OfxPropGetInt(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, i32(i))
        if ofx.OfxFailed(status) { return status }
    }
    param_set: ofx.OfxParamSetHandle
    if status = effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    param: ofx.OfxParamHandle
    if status = parameters.paramGetHandle(param_set, "amount", &param, nil); ofx.OfxFailed(status) { return status }
    amount: f64
    amount, status = ofx.OfxParamGetDoubleAtTime(parameters, param, time)
    if ofx.OfxFailed(status) { return status }

    source, source_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, time)
    if ofx.OfxFailed(source_status) { return source_status }
    output, output_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, time)
    if ofx.OfxFailed(output_status) {
        ofx.OfxImageRelease(effects, source)
        return output_status
    }
    // Release in the reverse order of getting: a host is free to need it.
    defer { ofx.OfxImageRelease(effects, output); ofx.OfxImageRelease(effects, source) }

    if source.depth != output.depth || source.depth == .Other || source.components != output.components || source.components == .Other { return ofx.OFX_STAT_ERR_FORMAT }
    // The mode chooses which channels are inverted: Off none, RGB all, Red only the first. The tint then multiplies the result.
    strength: [3]f64 = {1, 1, 1}
    switch instance.mode {
    case 0: strength = {0, 0, 0}
    case 2: strength = {1, 0, 0}
    }
    // The mode "Off" copies the picture: tell the user, once a render.
    if instance.mode == 0 && messages != nil {
        mode_name: cstring = "Off"
        messages.message(rawptr(effect), ofx.OFX_MESSAGE_WARNING, "invert-off", "mode %s: the picture is only copied (%d rows)", mode_name, window[3] - window[1])
    }
    if progress != nil { progress.progressStart(rawptr(effect), "Invert") }
    defer { if progress != nil { progress.progressEnd(rawptr(effect)) } }
    field: cstring = ofx.OfxFieldToRender(properties, in_args)
    for y in window[1] ..< window[3] {
        // A host that answers "no" to the progress update says the user cancelled: stop at the row, the render failed.
        if progress != nil && progress.progressUpdate(rawptr(effect), f64(y - window[1]) / f64(window[3] - window[1])) == ofx.OFX_STAT_REPLY_NO {
            return ofx.OFX_STAT_FAILED
        }
        if !ofx.OfxFieldHasRow(field, y) { continue }         // the other field is not ours to write
        for x in window[0] ..< window[2] {
            for k in 0 ..< 3 {
                a: f32 = ofx.OfxImageGet(source, x, y, k)
                ofx.OfxImageSet(output, x, y, k, (a + (1 - 2 * a) * f32(amount) * f32(strength[k])) * f32(instance.tint[k]))
            }
            ofx.OfxImageSet(output, x, y, 3, ofx.OfxImageGet(source, x, y, 3))
        }
    }
    instance.sequence_renders += 1
    return ofx.OFX_STAT_OK
}

@(private="file") plugin: ofx.OfxPlugin = {
    pluginApi = ofx.OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = ofx.OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.odin_utilities.openfx.invert",
    pluginVersionMajor = 1,
    pluginVersionMinor = 0,
    setHost = setHost,
    mainEntry = mainEntry,
}

// The two exports every OFX binary has; the names are fixed by the standard.
@(export)
OfxGetNumberOfPlugins :: proc "c" () -> c.int {
    return 1
}

@(export)
OfxGetPlugin :: proc "c" (nth: c.int) -> ^ofx.OfxPlugin {
    if nth != 0 { return nil }
    return &plugin
}
