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

// What the instance reads from its parameters: the host finds it through the OfxPropInstanceData of the effect.
// One instance only: an example keeps it simple, a real plug-in allocates one per instance.
Instance :: struct {
    amount: f64,
    tint:   [3]f64,
    mode:   i32,
}
@(private="file") instance: Instance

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
        if properties == nil || effects == nil || parameters == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        properties = nil
        effects = nil
        parameters = nil
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        return describe(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_CREATE_INSTANCE, ofx.OFX_ACTION_INSTANCE_CHANGED:
        return readParameters(ofx.OfxImageEffectHandle(handle))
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
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 1)
    ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_SINGLE_INSTANCE, 0)
    return ofx.OFX_STAT_OK
}

@(private="file")
describeInContext :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    names: [2]cstring = {ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}
    for name in names {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA)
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
readParameters :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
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
    effect_set: ofx.OfxPropertySetHandle
    if status = effects.getPropertySet(effect, &effect_set); ofx.OfxFailed(status) { return status }
    return ofx.OfxPropSetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA, &instance)
}

@(private="file")
render :: proc "contextless" (effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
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

    if source.float != output.float { return ofx.OFX_STAT_ERR_FORMAT }
    // The mode chooses which channels are inverted: Off none, RGB all, Red only the first. The tint then multiplies the result.
    strength: [3]f64 = {1, 1, 1}
    switch instance.mode {
    case 0: strength = {0, 0, 0}
    case 2: strength = {1, 0, 0}
    }
    for y in window[1] ..< window[3] {
        for x in window[0] ..< window[2] {
            if source.float {
                a: [^]f32 = cast([^]f32)ofx.OfxImagePixel(source, x, y)
                b: [^]f32 = cast([^]f32)ofx.OfxImagePixel(output, x, y)
                for k in 0 ..< 3 { b[k] = (a[k] + (1 - 2 * a[k]) * f32(amount) * f32(strength[k])) * f32(instance.tint[k]) }
                b[3] = a[3]
            } else {
                a: [^]u8 = ofx.OfxImagePixel(source, x, y)
                b: [^]u8 = ofx.OfxImagePixel(output, x, y)
                for k in 0 ..< 3 {
                    v: f64 = (f64(a[k]) + (255 - 2 * f64(a[k])) * amount * strength[k]) * instance.tint[k]
                    b[k] = u8(clamp(v + 0.5, 0, 255))
                }
                b[3] = a[3]
            }
        }
    }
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
