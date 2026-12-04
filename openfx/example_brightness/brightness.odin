// A second example OpenFX image effect plug-in: "Brightness" multiplies RGB by the parameter "gain" and adds "lift", alpha stays.
// "smooth" is a time window: above 0 gain and lift are the average of their animation over that window around the render time
// (the host's paramGetIntegral divided by the window), which softens a fast animation.
// Build it as a DLL: `odin build openfx/example_brightness -build-mode:dll -out:Brightness.ofx`.
package brightness

import "core:c"
import ofx ".."

@(private="file") host: ^ofx.OfxHost
@(private="file") properties: ^ofx.OfxPropertySuiteV1
@(private="file") effects: ^ofx.OfxImageEffectSuiteV1
@(private="file") parameters: ^ofx.OfxParameterSuiteV1
@(private="file") threads: ^ofx.OfxMultiThreadSuiteV1     // optional: without them the render runs on the calling thread
@(private="file") memory: ^ofx.OfxMemorySuiteV1
@(private="file") curves: ^ofx.OfxParametricParameterSuiteV1   // optional: without it there is no tone curve
@(private="file") dialogs: ^ofx.OfxDialogSuiteV1        // optional: a label "help" asks the host for a dialog
@(private="file") messages: ^ofx.OfxMessageSuiteV1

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
        threads = ofx.OfxFetchSuite(host, ofx.OfxMultiThreadSuiteV1, ofx.OFX_MULTI_THREAD_SUITE, 1)
        memory = ofx.OfxFetchSuite(host, ofx.OfxMemorySuiteV1, ofx.OFX_MEMORY_SUITE, 1)
        curves = ofx.OfxFetchSuite(host, ofx.OfxParametricParameterSuiteV1, ofx.OFX_PARAMETRIC_PARAMETER_SUITE, 1)
        dialogs = ofx.OfxFetchSuite(host, ofx.OfxDialogSuiteV1, ofx.OFX_DIALOG_SUITE, 1)
        messages = ofx.OfxFetchSuite(host, ofx.OfxMessageSuiteV1, ofx.OFX_MESSAGE_SUITE, 1)
        if properties == nil || effects == nil || parameters == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        properties, effects, parameters, threads, memory, dialogs, messages, curves = nil, nil, nil, nil, nil, nil, nil, nil
        pool = {}
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        set: ofx.OfxPropertySetHandle
        if status := effects.getPropertySet(ofx.OfxImageEffectHandle(handle), &set); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, set, ofx.OFX_PROP_LABEL, "Brightness")
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING, "Odin utilities")
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_BYTE, 0)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_SHORT, 1)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 2)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_HALF, 3)
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT:
        return describeInContext(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_DIALOG:
        // The host answers the request: its user data (the effect we gave) is the handle. This plug-in has no window, it explains itself in a message.
        if messages != nil {
            messages.message(handle, ofx.OFX_MESSAGE_MESSAGE, "help", "Brightness: gain multiplies the picture, lift adds to it, smooth averages the animation over a time window")
        }
        if dialogs != nil { dialogs.NotifyRedrawPending() }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_CREATE_INSTANCE:
        if instanceOf(ofx.OfxImageEffectHandle(handle), true) == nil { return ofx.OFX_STAT_ERR_MEMORY }
        return echoLabel(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_DESTROY_INSTANCE:
        instanceFree(ofx.OfxImageEffectHandle(handle))     // a sequence of the old instance does not go on in the next one
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_INSTANCE_CHANGED:
        return echoLabel(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_IMAGE_EFFECT_ACTION_BEGIN_SEQUENCE_RENDER:
        inst: ^Instance = instanceOf(ofx.OfxImageEffectHandle(handle), false)
        if inst == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }
        inst.sequence = {active = true}
        return buildSequence(ofx.OfxImageEffectHandle(handle), in_args, inst)
    case ofx.OFX_IMAGE_EFFECT_ACTION_END_SEQUENCE_RENDER:
        if inst := instanceOf(ofx.OfxImageEffectHandle(handle), false); inst != nil { inst.sequence = {} }
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_RENDER:
        return render(ofx.OfxImageEffectHandle(handle), in_args)
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

// The table is built when the sequence begins, at the first frame of its range.
@(private="file")
buildSequence :: proc "contextless" (effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle, inst: ^Instance) -> ofx.OfxStatus {
    first, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 0)
    if ofx.OfxFailed(status) { return status }
    job: Job
    buildCurve(effect, first, &job, inst)
    return ofx.OFX_STAT_OK
}

@(private="file")
defineDouble :: proc "contextless" (param_set: ofx.OfxParamSetHandle, name: cstring, default, minimum, maximum: f64) -> ofx.OfxStatus {
    definition: ofx.OfxPropertySetHandle
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_DOUBLE, name, &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, default)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MIN, minimum)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MAX, maximum)
    return ofx.OFX_STAT_OK
}

@(private="file")
describeInContext :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    for name in ([2]cstring{ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}) {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA, 0)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGB, 1)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_ALPHA, 2)
    }
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    if status := defineDouble(param_set, "gain", 1, 0, 4); ofx.OfxFailed(status) { return status }
    if status := defineDouble(param_set, "lift", 0, -1, 1); ofx.OfxFailed(status) { return status }
    if status := defineDouble(param_set, "smooth", 0, 0, 4); ofx.OfxFailed(status) { return status }
    // Two string parameters: "label" is typed by the user, "echo" is written by the plug-in (a string goes through the same calls both ways).
    for name, i in ([2]cstring{"label", "echo"}) {
        definition: ofx.OfxPropertySetHandle
        if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_STRING, name, &definition); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, "Odin" if i == 0 else "")
    }
    return defineCurve(param_set)
}

@(private="file")
readDouble :: proc "contextless" (param_set: ofx.OfxParamSetHandle, name: cstring, time: f64) -> (value: f64, status: ofx.OfxStatus) {
    param: ofx.OfxParamHandle
    if status = parameters.paramGetHandle(param_set, name, &param, nil); ofx.OfxFailed(status) { return }
    return ofx.OfxParamGetDoubleAtTime(parameters, param, time)
}

// A tone curve: one curve over the range 0 to 1, defined as the identity (two control points) so a host without a curve editor shows no change.
@(private="file")
defineCurve :: proc "contextless" (param_set: ofx.OfxParamSetHandle) -> ofx.OfxStatus {
    if curves == nil { return ofx.OFX_STAT_OK }
    definition: ofx.OfxPropertySetHandle
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_PARAMETRIC, "curve", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_PARAMETRIC_DIMENSION, 1)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_PARAMETRIC_RANGE, 0, 0)
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_PARAMETRIC_RANGE, 1, 1)
    param: ofx.OfxParamHandle
    if status := parameters.paramGetHandle(param_set, "curve", &param, nil); ofx.OfxFailed(status) { return status }
    for end in ([2]f64{0, 1}) {
        if status := curves.parametricParamAddControlPoint(param, 0, 0, end, end, false); ofx.OfxFailed(status) { return status }
    }
    return ofx.OFX_STAT_OK
}

// The curve as a table of 257 values over 0 to 1 (a call to the host per pixel would be slow). Not active when it is the identity,
// so the plain linear result stays exact.
@(private="file")
buildCurve :: proc "contextless" (effect: ofx.OfxImageEffectHandle, time: f64, job: ^Job, inst: ^Instance) {
    job.curve_active = false
    if curves == nil { return }
    // Inside of a sequence render the host promises that no parameter changes, and the curve does not animate: the table is built for
    // the first frame only (begin sequence render) and every frame of the sequence copies it.
    if inst.sequence.ready {
        job.lut, job.curve_active = inst.sequence.lut, inst.sequence.curve_active
        return
    }
    param_set: ofx.OfxParamSetHandle
    param: ofx.OfxParamHandle
    if ofx.OfxFailed(effects.getParamSet(effect, &param_set)) || ofx.OfxFailed(parameters.paramGetHandle(param_set, "curve", &param, nil)) { return }
    for i in 0 ..< CURVE_SAMPLES + 1 {
        at: f64 = f64(i) / CURVE_SAMPLES
        value: f64
        if ofx.OfxFailed(curves.parametricParamGetValue(param, 0, time, at, &value)) { return }
        job.lut[i] = f32(value)
        if abs(value - at) > 1e-6 { job.curve_active = true }
    }
    if inst.sequence.active { inst.sequence.lut, inst.sequence.curve_active, inst.sequence.ready = job.lut, job.curve_active, true }
}

// The state of one sequence render: begun by OFX_IMAGE_EFFECT_ACTION_BEGIN_SEQUENCE_RENDER, ended by the END action (the host sends it
// also after a failed render).
@(private="file")
Sequence :: struct {
    active, ready: bool,
    lut:           [CURVE_SAMPLES + 1]f32,
    curve_active:  bool,
}

// What an instance keeps, found again through the OfxPropInstanceData of the effect; a fixed pool, creating one more than INSTANCES fails.
INSTANCES :: 4
@(private="file")
Instance :: struct {
    in_use:   bool,
    sequence: Sequence,
}
@(private="file") pool: [INSTANCES]Instance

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

CURVE_SAMPLES :: 256

// The curve for a value: inside of 0 to 1 through the table, above and below it the value goes on linearly (a gain of 4 keeps its highlights).
@(private="file")
toneCurve :: proc "contextless" (job: ^Job, v: f32) -> f32 {
    if !job.curve_active { return v }
    inside: f32 = clamp(v, 0, 1)
    position: f32 = inside * CURVE_SAMPLES
    i: int = min(int(position), CURVE_SAMPLES - 1)
    fraction: f32 = position - f32(i)
    return job.lut[i] + (job.lut[i + 1] - job.lut[i]) * fraction + (v - inside)
}

// Copy the label parameter to the echo parameter: the host owns the text, the plug-in only passes it on.
@(private="file")
echoLabel :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    label, echo: ofx.OfxParamHandle
    if status := parameters.paramGetHandle(param_set, "label", &label, nil); ofx.OfxFailed(status) { return status }
    if status := parameters.paramGetHandle(param_set, "echo", &echo, nil); ofx.OfxFailed(status) { return status }
    text, status := ofx.OfxParamGetString(parameters, label)
    if ofx.OfxFailed(status) { return status }
    // The label "help" is a command: ask the host to open a dialog, with the effect as the user data of the request.
    if text == "help" && dialogs != nil {
        if status = dialogs.RequestDialog(rawptr(effect)); ofx.OfxFailed(status) { return status }
    }
    return ofx.OfxParamSetString(parameters, echo, text)
}

// The average of a parameter over a window of the given width centred on the time.
@(private="file")
averageDouble :: proc "contextless" (param_set: ofx.OfxParamSetHandle, name: cstring, time, width: f64) -> (value: f64, status: ofx.OfxStatus) {
    param: ofx.OfxParamHandle
    if status = parameters.paramGetHandle(param_set, name, &param, nil); ofx.OfxFailed(status) { return }
    area: f64
    if status = parameters.paramGetIntegral(param, time - width * 0.5, time + width * 0.5, &area); ofx.OfxFailed(status) { return }
    return area / width, status
}

@(private="file")
render :: proc "contextless" (effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    inst: ^Instance = instanceOf(effect, false)
    if inst == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }          // before create or after destroy: nothing to render with
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    window: [4]i32
    for i in 0 ..< 4 {
        window[i], status = ofx.OfxPropGetInt(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, i32(i))
        if ofx.OfxFailed(status) { return status }
    }
    param_set: ofx.OfxParamSetHandle
    if status = effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    gain, lift: f64
    if gain, status = readDouble(param_set, "gain", time); ofx.OfxFailed(status) { return status }
    if lift, status = readDouble(param_set, "lift", time); ofx.OfxFailed(status) { return status }
    smooth: f64
    if smooth, status = readDouble(param_set, "smooth", time); ofx.OfxFailed(status) { return status }
    if smooth > 0 {
        if gain, status = averageDouble(param_set, "gain", time, smooth); ofx.OfxFailed(status) { return status }
        if lift, status = averageDouble(param_set, "lift", time, smooth); ofx.OfxFailed(status) { return status }
    }

    source, source_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, time)
    if ofx.OfxFailed(source_status) { return source_status }
    output, output_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, time)
    if ofx.OfxFailed(output_status) {
        ofx.OfxImageRelease(effects, source)
        return output_status
    }
    defer { ofx.OfxImageRelease(effects, output); ofx.OfxImageRelease(effects, source) }

    if source.depth != output.depth || source.depth == .Other || source.components != output.components || source.components == .Other { return ofx.OFX_STAT_ERR_FORMAT }
    job: Job = {source = source, output = output, window = window, gain = gain, lift = lift, threads = threads, field = ofx.OfxFieldToRender(properties, in_args)}
    buildCurve(effect, time, &job, inst)
    if threads == nil || memory == nil {
        job.rows_done = 0
        renderRows(0, 1, &job)
        return ofx.OFX_STAT_OK if job.rows_done == int(window[3] - window[1]) else ofx.OFX_STAT_FAILED
    }
    // The rows are shared between the threads of the host: the job lives in memory of the host and the threads count their rows under a mutex.
    cpus: u32
    if status = threads.multiThreadNumCPUs(&cpus); ofx.OfxFailed(status) || cpus == 0 { cpus = 1 }
    shared: rawptr
    if status = memory.memoryAlloc(rawptr(effect), size_of(Job), &shared); ofx.OfxFailed(status) { return status }
    defer memory.memoryFree(shared)
    (cast(^Job)shared)^ = job
    if status = threads.mutexCreate(&(cast(^Job)shared).mutex, 0); ofx.OfxFailed(status) { return status }
    defer threads.mutexDestroy((cast(^Job)shared).mutex)
    if status = threads.multiThread(renderRows, cpus, shared); ofx.OfxFailed(status) { return status }
    return ofx.OFX_STAT_OK if (cast(^Job)shared).rows_done == int(window[3] - window[1]) else ofx.OFX_STAT_FAILED
}

@(private="file")
Job :: struct {
    source, output: ofx.OfxImage,
    window:         [4]i32,
    gain, lift:     f64,
    threads:        ^ofx.OfxMultiThreadSuiteV1,
    mutex:          ofx.OfxMutexHandle,
    rows_done:      int,
    lut:            [CURVE_SAMPLES + 1]f32,
    curve_active:   bool,
    field:          cstring,       // the field to render: rows of the other field stay as they are
}

// One thread's share of the render window: a block of rows (the blocks follow each other, so any number of threads works).
@(private="file")
renderRows :: proc "c" (index: u32, count: u32, arg: rawptr) {
    job: ^Job = cast(^Job)arg
    rows: int = int(job.window[3] - job.window[1])
    first: i32 = job.window[1] + i32(rows * int(index) / int(count))
    last: i32 = job.window[1] + i32(rows * int(index + 1) / int(count))
    for y in first ..< last {
        if !ofx.OfxFieldHasRow(job.field, y) { continue }
        for x in job.window[0] ..< job.window[2] {
            for k in 0 ..< 3 {
                a: f32 = ofx.OfxImageGet(job.source, x, y, k)
                ofx.OfxImageSet(job.output, x, y, k, toneCurve(job, a * f32(job.gain) + f32(job.lift)))
            }
            ofx.OfxImageSet(job.output, x, y, 3, ofx.OfxImageGet(job.source, x, y, 3))
        }
    }
    if job.threads != nil {
        job.threads.mutexLock(job.mutex)
        job.rows_done += int(last - first)
        job.threads.mutexUnLock(job.mutex)
    } else {
        job.rows_done += int(last - first)
    }
}

@(private="file") plugin: ofx.OfxPlugin = {
    pluginApi = ofx.OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = ofx.OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.odin_utilities.openfx.brightness",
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
