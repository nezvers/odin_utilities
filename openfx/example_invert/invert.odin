// An example OpenFX image effect plug-in written with the openfx package: it describes an "Invert" filter (source and output clip,
// RGBA, byte, short and float). Build it as a DLL: `odin build openfx/example_invert -build-mode:dll -out:Invert.ofx`.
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
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_RGB, "tint", &definition); ofx.OfxFailed(status) { return status }
    for value, i in ([3]f64{1, 0.5, 0.25}) { ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, value, i32(i)) }
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_CHOICE, "mode", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 1)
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

// One image of a clip as the host describes it. The origin of the bounds is the first pixel of the buffer.
@(private="file")
Image :: struct {
    props:     ofx.OfxPropertySetHandle,
    data:      [^]u8,
    x1, y1:    i32,
    row_bytes: i32,
    float:     bool,
}

@(private="file")
imageGet :: proc "contextless" (effect: ofx.OfxImageEffectHandle, name: cstring, time: f64) -> (image: Image, status: ofx.OfxStatus) {
    clip: ofx.OfxImageClipHandle
    if status = effects.clipGetHandle(effect, name, &clip, nil); ofx.OfxFailed(status) { return }
    if status = effects.clipGetImage(clip, time, nil, &image.props); ofx.OfxFailed(status) { return }
    data: rawptr
    data, status = ofx.OfxPropGetPointer(properties, image.props, ofx.OFX_IMAGE_PROP_DATA)
    image.data = cast([^]u8)data
    image.x1, _ = ofx.OfxPropGetInt(properties, image.props, ofx.OFX_IMAGE_PROP_BOUNDS, 0)
    image.y1, _ = ofx.OfxPropGetInt(properties, image.props, ofx.OFX_IMAGE_PROP_BOUNDS, 1)
    image.row_bytes, _ = ofx.OfxPropGetInt(properties, image.props, ofx.OFX_IMAGE_PROP_ROW_BYTES)
    depth: cstring
    depth, _ = ofx.OfxPropGetString(properties, image.props, ofx.OFX_IMAGE_EFFECT_PROP_PIXEL_DEPTH)
    image.float = depth == ofx.OFX_BIT_DEPTH_FLOAT
    if image.data == nil { status = ofx.OFX_STAT_FAILED }
    return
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

    source, source_status := imageGet(effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, time)
    if ofx.OfxFailed(source_status) { return source_status }
    output, output_status := imageGet(effect, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, time)
    if ofx.OfxFailed(output_status) {
        effects.clipReleaseImage(source.props)
        return output_status
    }
    // Release in the reverse order of getting: a host is free to need it.
    defer { effects.clipReleaseImage(output.props); effects.clipReleaseImage(source.props) }

    if source.float != output.float { return ofx.OFX_STAT_ERR_FORMAT }
    pixel_size: i32 = 16 if source.float else 4
    for y in window[1] ..< window[3] {
        from: [^]u8 = source.data[int(y - source.y1) * int(source.row_bytes):]
        to: [^]u8 = output.data[int(y - output.y1) * int(output.row_bytes):]
        for x in window[0] ..< window[2] {
            if source.float {
                a: [^]f32 = cast([^]f32)(from[int(x - source.x1) * int(pixel_size):])
                b: [^]f32 = cast([^]f32)(to[int(x - output.x1) * int(pixel_size):])
                for k in 0 ..< 3 { b[k] = a[k] + (1 - 2 * a[k]) * f32(amount) }
                b[3] = a[3]
            } else {
                a: [^]u8 = from[int(x - source.x1) * int(pixel_size):]
                b: [^]u8 = to[int(x - output.x1) * int(pixel_size):]
                for k in 0 ..< 3 {
                    v: f64 = f64(a[k]) + (255 - 2 * f64(a[k])) * amount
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
