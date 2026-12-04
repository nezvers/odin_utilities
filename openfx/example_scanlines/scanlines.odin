// The smallest threaded OpenFX effect: "Scanlines" darkens every few rows of the picture like the gaps of a CRT and can soften the picture vertically. It exists to show how little
// a plug-in needs to run on the threads of the host: the render splits the rows in bands and gives them to `OfxBandRun` (the library helper of suites.odin), nothing else is
// threaded. No instance data, no allocation: the parameters are read at render time and the pixels go through OfxImageGet / OfxImageSet, which know every depth and component.
// Build it as a DLL: `odin build openfx/example_scanlines -build-mode:dll -out:Scanlines.ofx`.
package scanlines

import "base:runtime"
import "core:c"
import ofx ".."

@(private="file") host: ^ofx.OfxHost
@(private="file") properties: ^ofx.OfxPropertySuiteV1
@(private="file") effects: ^ofx.OfxImageEffectSuiteV1
@(private="file") parameters: ^ofx.OfxParameterSuiteV1
@(private="file") threads: ^ofx.OfxMultiThreadSuiteV1     // optional: without it the bands run one after the other

DARKNESS :: "darkness"       // how much a dark row loses (0 nothing, 1 black)
PERIOD :: "period"           // rows from one dark row to the next
SOFTNESS :: "softness"       // the share of the rows above and below mixed into every row

// What the bands of a render share: they read the source and write disjoint rows of the output, so no lock is needed.
@(private="file")
Job :: struct {
    source, output: ofx.OfxImage,
    window: [4]c.int,         // x1, y1, x2, y2
    darkness, softness: f32,
    period: int,
}

@(private="file")
setHost :: proc "c" (given: ^ofx.OfxHost) {
    host = given
}

// Part `part` of `parts` works on its band of rows: part p of n has the rows height * p / n up to height * (p + 1) / n, counted from the top of the picture
@(private="file")
band :: proc(part, parts: int, arg: rawptr) {
    job: ^Job = cast(^Job)arg
    height: int = int(job.window[3] - job.window[1])
    first, last: int = height * part / parts, height * (part + 1) / parts
    for row in first ..< last {
        y: c.int = job.window[3] - 1 - c.int(row)                    // an OFX image starts at the bottom
        // The neighbours are the rows above and below, held inside the picture
        above: c.int = min(y + 1, job.window[3] - 1)
        below: c.int = max(y - 1, job.window[1])
        gain: f32 = 1 - job.darkness if row % job.period == job.period - 1 else 1
        for x in job.window[0] ..< job.window[2] {
            for k in 0 ..< 3 {
                value: f32 = ofx.OfxImageGet(job.source, x, y, k)
                if job.softness > 0 {
                    neighbours: f32 = 0.5 * (ofx.OfxImageGet(job.source, x, above, k) + ofx.OfxImageGet(job.source, x, below, k))
                    value += job.softness * (neighbours - value)
                }
                ofx.OfxImageSet(job.output, x, y, k, value * gain)
            }
            ofx.OfxImageSet(job.output, x, y, 3, ofx.OfxImageGet(job.source, x, y, 3))
        }
    }
}

@(private="file")
render :: proc(effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    job: Job
    for i in 0 ..< 4 {
        job.window[i], status = ofx.OfxPropGetInt(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, c.int(i))
        if ofx.OfxFailed(status) { return status }
    }
    param_set: ofx.OfxParamSetHandle
    if status = effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    darkness, softness: f64
    period: c.int
    param: ofx.OfxParamHandle
    if status = parameters.paramGetHandle(param_set, DARKNESS, &param, nil); ofx.OfxFailed(status) { return status }
    if darkness, status = ofx.OfxParamGetDoubleAtTime(parameters, param, time); ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, SOFTNESS, &param, nil); ofx.OfxFailed(status) { return status }
    if softness, status = ofx.OfxParamGetDoubleAtTime(parameters, param, time); ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, PERIOD, &param, nil); ofx.OfxFailed(status) { return status }
    if period, status = ofx.OfxParamGetInt(parameters, param); ofx.OfxFailed(status) { return status }
    job.darkness, job.softness, job.period = f32(clamp(darkness, 0, 1)), f32(clamp(softness, 0, 1)), max(int(period), 1)

    source, source_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, time)
    if ofx.OfxFailed(source_status) { return source_status }
    output, output_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, time)
    if ofx.OfxFailed(output_status) {
        ofx.OfxImageRelease(effects, source)
        return output_status
    }
    defer { ofx.OfxImageRelease(effects, output); ofx.OfxImageRelease(effects, source) }
    // two clips of different depths cannot be mixed here, and a depth the helpers do not read has no meaning
    if source.depth != output.depth || source.depth == .Other || source.components == .Other || output.components == .Other { return ofx.OFX_STAT_ERR_FORMAT }
    job.source, job.output = source, output

    ofx.OfxBandRun(threads, ofx.OfxCpus(threads), band, &job)
    return ofx.OFX_STAT_OK
}

@(private="file")
describe :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    set: ofx.OfxPropertySetHandle
    if status := effects.getPropertySet(effect, &set); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetString(properties, set, ofx.OFX_PROP_LABEL, "Scanlines")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING, "Odin utilities")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_BYTE, 0)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_SHORT, 1)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 2)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_HALF, 3)
    // the softness reads the rows next to the render window: a picture is rendered whole
    ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTS_TILES, 0)
    return ofx.OFX_STAT_OK
}

@(private="file")
describeInContext :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    for name in ([2]cstring{ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}) {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA, 0)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGB, 1)
    }
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    number :: proc "contextless" (param_set: ofx.OfxParamSetHandle, name, label: cstring, default, high: f64) -> ofx.OfxStatus {
        definition: ofx.OfxPropertySetHandle
        if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_DOUBLE, name, &definition); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, definition, ofx.OFX_PROP_LABEL, label)
        ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, default)
        ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MIN, 0)
        ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MAX, high)
        return ofx.OFX_STAT_OK
    }
    if status := number(param_set, DARKNESS, "Darkness", 0.5, 1); ofx.OfxFailed(status) { return status }
    if status := number(param_set, SOFTNESS, "Softness", 0, 1); ofx.OfxFailed(status) { return status }
    definition: ofx.OfxPropertySetHandle
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_INTEGER, PERIOD, &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetString(properties, definition, ofx.OFX_PROP_LABEL, "Period")
    ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_HINT, "Rows from one dark row to the next")
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 2)
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_MIN, 1)
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_MAX, 32)
    return ofx.OFX_STAT_OK
}

@(private="file")
mainEntry :: proc "c" (action: cstring, handle: rawptr, in_args: ofx.OfxPropertySetHandle, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    context = runtime.default_context()
    switch action {
    case ofx.OFX_ACTION_LOAD:
        properties = ofx.OfxFetchSuite(host, ofx.OfxPropertySuiteV1, ofx.OFX_PROPERTY_SUITE, 1)
        effects = ofx.OfxFetchSuite(host, ofx.OfxImageEffectSuiteV1, ofx.OFX_IMAGE_EFFECT_SUITE, 1)
        parameters = ofx.OfxFetchSuite(host, ofx.OfxParameterSuiteV1, ofx.OFX_PARAMETER_SUITE, 1)
        threads = ofx.OfxFetchSuite(host, ofx.OfxMultiThreadSuiteV1, ofx.OFX_MULTI_THREAD_SUITE, 1)
        if properties == nil || effects == nil || parameters == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        properties, effects, parameters, threads = nil, nil, nil, nil
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        return describe(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT:
        return describeInContext(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_IMAGE_EFFECT_ACTION_RENDER:
        return render(ofx.OfxImageEffectHandle(handle), in_args)
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

@(private="file") plugin: ofx.OfxPlugin = {
    pluginApi = ofx.OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = ofx.OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.odin_utilities.openfx.scanlines",
    pluginVersionMajor = 1,
    pluginVersionMinor = 0,
    setHost = setHost,
    mainEntry = mainEntry,
}

@(export)
OfxGetNumberOfPlugins :: proc "c" () -> c.int {
    return 1
}

@(export)
OfxGetPlugin :: proc "c" (nth: c.int) -> ^ofx.OfxPlugin {
    if nth != 0 { return nil }
    return &plugin
}
