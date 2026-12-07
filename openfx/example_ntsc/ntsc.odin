// The "NTSC" OpenFX image effect: a picture through composite video, a VHS tape and an old television (see README.md). The parameters are made from the table CONTROLS
// (settings.odin), the processing is effect.odin and what it calls.
// Build it as a DLL: `odin build openfx/example_ntsc -build-mode:dll -out:Ntsc.ofx`.
//
// Memory: the planes of the picture (one `Workspace`) are a block of the memory suite of the host, kept by the instance and replaced only when the size of the picture changes; a
// render allocates nothing else. The conversion from and to the pixels of the host runs on the threads of the host, and so do the passes that write only their own row (filters,
// modulation, every demodulation filter, noise, snow, chroma delay, vertical blend, tape speed) in bands of rows; the others (head switching, tracking noise, chroma loss)
// depend on the whole field and run on the calling thread. The picture does not depend on the number of threads.
package ntsc

import "base:runtime"
import "core:c"
import "core:testing"
import ofx ".."

@(private="file") host: ^ofx.OfxHost
@(private="file") properties: ^ofx.OfxPropertySuiteV1
@(private="file") effects: ^ofx.OfxImageEffectSuiteV1
@(private="file") parameters: ^ofx.OfxParameterSuiteV1
@(private="file") threads: ^ofx.OfxMultiThreadSuiteV1     // optional: without them the render runs on the calling thread
@(private="file") memory: ^ofx.OfxMemorySuiteV1

@(private="file")
setHost :: proc "c" (given: ^ofx.OfxHost) {
    host = given
}

// What an instance keeps, found again through the OfxPropInstanceData of the effect; a fixed pool, creating one more than INSTANCES fails.
INSTANCES :: 64     // a host chains one instance per stage, and keeps the ones of every node of a project
@(private="file")
Instance :: struct {
    in_use: bool,
    storage: [^]f32,        // memory of the host: the planes of the picture
    floats: int,
    capture_storage: [^]f32,    // the planes of the capture picture (capture.odin), when the camera and the codec work on one
    capture_floats: int,
    width, height: int,
    video: Video1Cache,     // the reference of the encoder of Video 1 for the frame before
    rate: RateCache,        // the walk of the buffer for the frame before
    mosh: MoshCache,        // what the replay of keyframes left for the next frame (buffers of `storage`)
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
instanceRelease :: proc "contextless" (inst: ^Instance) {
    if inst.storage != nil && memory != nil { memory.memoryFree(rawptr(inst.storage)) }
    inst.storage, inst.floats = nil, 0
    if inst.capture_storage != nil && memory != nil { memory.memoryFree(rawptr(inst.capture_storage)) }
    inst.capture_storage, inst.capture_floats = nil, 0
    inst.mosh = {}
    inst.rate = {}
    inst.video = {}
}

@(private="file")
instanceFree :: proc "contextless" (effect: ofx.OfxImageEffectHandle) {
    inst: ^Instance = instanceOf(effect, false)
    if inst == nil { return }
    instanceRelease(inst)
    inst^ = {}
    effect_set: ofx.OfxPropertySetHandle
    if ofx.OfxFailed(effects.getPropertySet(effect, &effect_set)) { return }
    ofx.OfxPropSetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA, nil)
}

// Planes for a picture of this size: the block of the instance when it is the right one, else a new one
@(private="file")
instanceWorkspace :: proc "contextless" (effect: ofx.OfxImageEffectHandle, inst: ^Instance, width, height: int, previous, mosh, alias: bool) -> (workspace: Workspace, ok: bool) {
    context = runtime.default_context()
    need: int = WorkspaceFloats(width, height, previous, mosh, alias)
    if inst.storage == nil || inst.floats < need || inst.width != width || inst.height != height {      // storage that is larger (the room for the picture before is left) is kept
        instanceRelease(inst)
        if memory == nil { return }
        raw: rawptr
        if ofx.OfxFailed(memory.memoryAlloc(rawptr(effect), c.size_t(need * size_of(f32)), &raw)) || raw == nil { return }
        inst.storage, inst.floats, inst.width, inst.height = cast([^]f32)raw, need, width, height
    }
    return WorkspaceMake(inst.storage[:need], width, height, alias), true
}

// Planes for the capture picture
@(private="file")
instanceCapture :: proc(effect: ofx.OfxImageEffectHandle, inst: ^Instance, width, height: int, previous, mosh: bool) -> (workspace: Workspace, ok: bool) {
    need: int = WorkspaceFloats(width, height, previous, mosh)
    if inst.capture_storage == nil || inst.capture_floats < need {
        if inst.capture_storage != nil && memory != nil { memory.memoryFree(rawptr(inst.capture_storage)) }
        inst.capture_storage, inst.capture_floats = nil, 0
        if memory == nil { return }
        raw: rawptr
        if ofx.OfxFailed(memory.memoryAlloc(rawptr(effect), c.size_t(need * size_of(f32)), &raw)) || raw == nil { return }
        inst.capture_storage, inst.capture_floats = cast([^]f32)raw, need
    }
    return WorkspaceMake(inst.capture_storage[:need], width, height), true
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
        memory = ofx.OfxFetchSuite(host, ofx.OfxMemorySuiteV1, ofx.OFX_MEMORY_SUITE, 1)
        if properties == nil || effects == nil || parameters == nil || memory == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        for &inst in pool { if inst.in_use { instanceRelease(&inst); inst = {} } }
        properties, effects, parameters, threads, memory = nil, nil, nil, nil, nil
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        set: ofx.OfxPropertySetHandle
        if status := effects.getPropertySet(ofx.OfxImageEffectHandle(handle), &set); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, set, ofx.OFX_PROP_LABEL, "NTSC")
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING, "Odin utilities")
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_BYTE, 0)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_SHORT, 1)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 2)
        ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_HALF, 3)
        // A slow camera shows an earlier frame of the source: the host has to allow images at other times
        ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_TEMPORAL_CLIP_ACCESS, 1)
        // The filters run along whole rows and the comb filters read rows around: a picture is rendered whole, never in tiles.
        ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTS_TILES, 0)
        // Both fields of a frame go through the effect in one call (the control "use field" decides how); a host that renders fields one at a time is answered per field
        ofx.OfxPropSetInt(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_FIELD_RENDER_TWICE_ALWAYS, 0)
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT:
        return describeInContext(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_CREATE_INSTANCE:
        if instanceOf(ofx.OfxImageEffectHandle(handle), true) == nil { return ofx.OFX_STAT_ERR_MEMORY }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESTROY_INSTANCE:
        instanceFree(ofx.OfxImageEffectHandle(handle))
        return ofx.OFX_STAT_OK
    case ofx.OFX_IMAGE_EFFECT_ACTION_GET_FRAMES_NEEDED:
        return framesNeeded(ofx.OfxImageEffectHandle(handle), in_args, out_args)
    case ofx.OFX_IMAGE_EFFECT_ACTION_RENDER:
        return render(ofx.OfxImageEffectHandle(handle), in_args)
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

GROUPS :: 16        // sections the table may have: a control of a section past that has no group (it stays in the flat list), nothing fails

// The sections of the controls, found from the `group` field of the table: a group parameter for each, named "group_<name>" (a host shows them as folds)
@(private="file")
Groups :: struct {
    count: int,
    names: [GROUPS]cstring,
    labels: [GROUPS]cstring,         // the label of the first control of the section, which is its switch
    parent_names: [GROUPS][48]u8,    // the names of the group parameters, 0 ended (the host keeps the pointers)
}

@(private="file") groups_table: Groups

@(private="file")
groupsFind :: proc() -> (groups: Groups) {
    for info in CONTROLS {
        name: string = string(info.group)
        if len(name) == 0 { continue }
        known: bool
        for k in 0 ..< groups.count { if string(groups.names[k]) == name { known = true } }
        if known || groups.count >= GROUPS || len(name) + len("group_") >= len(groups.parent_names[0]) { continue }
        k: int = groups.count
        groups.count += 1
        groups.names[k], groups.labels[k] = info.group, info.label
        copy(groups.parent_names[k][:], "group_")
        copy(groups.parent_names[k][len("group_"):], name)
    }
    return
}

// The group parameter of a section name, nil for no section or one that did not fit
@(private="file")
groupParentOf :: proc(groups: ^Groups, name: cstring) -> cstring {
    for k in 0 ..< groups.count { if string(groups.names[k]) == string(name) { return cstring(&groups.parent_names[k][0]) } }
    return nil
}

// One parameter for every control of the table, in the sections of its group
@(private="file")
describeInContext :: proc(effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    for name in ([2]cstring{ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}) {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA, 0)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGB, 1)
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_YUVA, 3)       // for hosts that work in video colour
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_ALPHA, 2)       // a matte is a monochrome picture
    }
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    groups_table = groupsFind()          // global: the host keeps the names of the group parameters
    groups: ^Groups = &groups_table
    for g in 0 ..< groups.count {
        definition: ofx.OfxPropertySetHandle
        if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_GROUP, cstring(&groups.parent_names[g][0]), &definition); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, definition, ofx.OFX_PROP_LABEL, groups.labels[g])
        ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_GROUP_OPEN, 0)
    }
    for info in CONTROLS {
        type: cstring
        switch info.kind {
        case .INT: type = ofx.OFX_PARAM_TYPE_INTEGER
        case .DOUBLE: type = ofx.OFX_PARAM_TYPE_DOUBLE
        case .BOOL: type = ofx.OFX_PARAM_TYPE_BOOLEAN
        case .CHOICE: type = ofx.OFX_PARAM_TYPE_CHOICE
        }
        definition: ofx.OfxPropertySetHandle
        if status := parameters.paramDefine(param_set, type, info.name, &definition); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, definition, ofx.OFX_PROP_LABEL, info.label)
        if parent := groupParentOf(groups, info.group); parent != nil { ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_PARENT, parent) }
        if info.hint != nil && (cast([^]u8)info.hint)[0] != 0 { ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_HINT, info.hint) }
        switch info.kind {
        case .DOUBLE:
            ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, info.default)
            ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MIN, info.min)
            ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_MAX, info.max)
        case .INT:
            ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, c.int(info.default))
            ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_MIN, c.int(info.min))
            ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_MAX, c.int(info.max))
        case .BOOL:
            ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, c.int(info.default))
        case .CHOICE:
            for option, i in info.options {
                if option == nil { break }
                ofx.OfxPropSetString(properties, definition, ofx.OFX_PARAM_PROP_CHOICE_OPTION, option, c.int(i))
            }
            ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, c.int(info.default))
        }
    }
    return ofx.OFX_STAT_OK
}

// The values of all parameters at a time
@(private="file")
readControls :: proc(effect: ofx.OfxImageEffectHandle, time: f64) -> (values: ControlValues, status: ofx.OfxStatus) {
    param_set: ofx.OfxParamSetHandle
    if status = effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return }
    for info, control in CONTROLS {
        param: ofx.OfxParamHandle
        if status = parameters.paramGetHandle(param_set, info.name, &param, nil); ofx.OfxFailed(status) { return }
        switch info.kind {
        case .DOUBLE:
            value: f64
            if value, status = ofx.OfxParamGetDoubleAtTime(parameters, param, time); ofx.OfxFailed(status) { return }
            values[control] = ControlClamp(control, value)
        case .INT, .BOOL, .CHOICE:
            value: c.int
            if value, status = ofx.OfxParamGetInt(parameters, param); ofx.OfxFailed(status) { return }
            values[control] = ControlClamp(control, f64(value))
        }
    }
    return
}

// What the threads of a conversion share (rows of it are disjoint, no lock is needed); lives in memory of the host while they run
@(private="file")
Job :: struct {
    workspace: Workspace,
    source, output: ofx.OfxImage,
    window: [4]i32,         // x1, y1, x2, y2 of the picture
    field: Field,
    store: bool,            // false: pixels to planes, true: planes to pixels
    target: [3][]f32,       // where the pixels of a source frame go: nil, the planes of the picture
    before: ofx.OfxImage,   // the source frame before, the earlier field of the camera's fields
    fields: CameraFields,   // PROGRESSIVE when there is nothing to do (or no frame before)
    host_field: cstring,    // the field the host asked for: only its rows are written (both or none: every row)
}

// YUVA as OpenFX hosts store it: BT.601 weights, U and V centred on 0 for floats and on one half for integer depths
@(private="file")
chromaOffset :: proc(image: ofx.OfxImage) -> f32 {
    #partial switch image.depth {
    case .Float, .Half: return 0
    }
    return 0.5
}

@(private="file")
yuvToRgb :: proc(y, u, v, offset: f32) -> (r, g, b: f32) {
    cb, cr: f32 = u - offset, v - offset
    return y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb
}

@(private="file")
rgbToYuv :: proc(r, g, b, offset: f32) -> (y, u, v: f32) {
    y = 0.299 * r + 0.587 * g + 0.114 * b
    return y, (b - y) / 1.772 + offset, (r - y) / 1.402 + offset
}

// The row of the picture `py` (0 on top) is the row `y2 - 1 - py` of the image: an OFX image starts at the bottom
FIELD_ROW_MAX :: 8192

// The row of a frame as the fields of the camera make it: the even lines are the source, the odd ones the frame before (woven); one field repeats the even line; blended mixes every line with the two
// beside it (1-2-1)
@(private="file")
readFieldRow :: proc(job: ^Job, py: int, r, g, b: []f32) {
    height: int = job.workspace.height
    width: int = len(r)
    line :: proc(job: ^Job, py: int, r, g, b: []f32, woven: bool) {
        y: i32 = job.window[3] - 1 - i32(py)
        ofx.OfxImageReadRow(job.before if woven && py % 2 == 1 else job.source, job.window[0], y, len(r), r, g, b)
    }
    switch job.fields {
    case .PROGRESSIVE: line(job, py, r, g, b, false)
    case .ONE_FIELD: line(job, py - py % 2, r, g, b, false)
    case .WOVEN: line(job, py, r, g, b, true)
    case .BLENDED:
        tr, tg, tb: [FIELD_ROW_MAX]f32
        for k in 0 ..< width { r[k], g[k], b[k] = 0, 0, 0 }
        for tap in -1 ..= 1 {
            weight: f32 = 2 if tap == 0 else 1
            line(job, clamp(py + tap, 0, height - 1), tr[:width], tg[:width], tb[:width], true)
            for k in 0 ..< width { r[k] += weight * tr[k]; g[k] += weight * tg[k]; b[k] += weight * tb[k] }
        }
        for k in 0 ..< width { r[k] *= 0.25; g[k] *= 0.25; b[k] *= 0.25 }
    }
}

// The source into the planes. With `sense_first` (an interlaced camera with a one chip sensor) each frame goes through the sensor on its own and the fields are woven from the sensed planes,
// the way NTSCRT does it; the sensor pass of the effect is skipped then (`workspace.sensed`). The sensed frame before waits in the planes of the picture before.
@(private="file")
loadSource :: proc(job: ^Job, camera: Camera, sense_first: bool) {
    cpus: int = ofx.OfxCpus(threads)
    if !sense_first {
        ofx.OfxBandRun(threads, cpus, convertRows, job)
        return
    }
    workspace: ^Workspace = &job.workspace
    runner: Runner = {parts = cpus, run = runnerRun}
    fields: CameraFields = job.fields
    job.fields = .PROGRESSIVE
    ofx.OfxBandRun(threads, cpus, convertRows, job)
    now: Rows = WorkspaceRows(workspace, 0, workspace.height)
    passCameraSensor(&now, camera.sensor, runner)
    source: ofx.OfxImage = job.source
    job.source, job.target = job.before, workspace.previous
    ofx.OfxBandRun(threads, cpus, convertRows, job)
    job.source, job.target = source, {}
    earlier: Rows = now
    earlier.y, earlier.i, earlier.q = workspace.previous[0], workspace.previous[1], workspace.previous[2]
    passCameraSensor(&earlier, camera.sensor, runner)
    planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
    for plane, p in planes {
        CameraWeave(plane, workspace.previous[p], workspace.scratch, workspace.width, workspace.height, fields)
        copy(plane, workspace.scratch)
    }
    job.fields = fields
    workspace.sensed = true
}

@(private="file")
convertRows :: proc(index: int, count: int, arg: rawptr) {
    job: ^Job = cast(^Job)arg
    height: int = job.workspace.height
    first: int = height * int(index) / int(count)
    last: int = height * int(index + 1) / int(count)
    width: int = job.workspace.width
    x1: i32 = job.window[0]
    for py in first ..< last {
        y: i32 = job.window[3] - 1 - i32(py)
        if !job.store {
            row, used := FieldRowOf(job.field, height, py)
            if !used { continue }
            base: int = row * width
            if job.source.components == .RGB || job.source.components == .RGBA {
                // the common case a row at a time: one loop per depth instead of a call for every channel, converted in place
                planes: [3][]f32 = job.target
                if planes[0] == nil { planes = {job.workspace.y, job.workspace.i, job.workspace.q} }
                r, g, b: []f32 = planes[0][base:base + width], planes[1][base:base + width], planes[2][base:base + width]
                if job.fields == .PROGRESSIVE || width > FIELD_ROW_MAX {
                    ofx.OfxImageReadRow(job.source, x1, y, width, r, g, b)
                } else {
                    readFieldRow(job, py, r, g, b)
                }
                for x in 0 ..< width { r[x], g[x], b[x] = RgbToYiq(r[x], g[x], b[x]) }
                continue
            }
            for x in 0 ..< width {
                px: i32 = x1 + i32(x)
                red, green, blue: f32
                if job.source.components == .Alpha {
                    red = ofx.OfxImageGet(job.source, px, y, 3)         // a matte is the luminance of a grey picture
                    green, blue = red, red
                } else {
                    red, green, blue = ofx.OfxImageGet(job.source, px, y, 0), ofx.OfxImageGet(job.source, px, y, 1), ofx.OfxImageGet(job.source, px, y, 2)
                    if job.source.components == .YUVA { red, green, blue = yuvToRgb(red, green, blue, chromaOffset(job.source)) }
                }
                luma, in_phase, quadrature := RgbToYiq(red, green, blue)
                if job.target[0] != nil {
                    job.target[0][base + x], job.target[1][base + x], job.target[2][base + x] = luma, in_phase, quadrature
                } else {
                    job.workspace.y[base + x], job.workspace.i[base + x], job.workspace.q[base + x] = luma, in_phase, quadrature
                }
            }
        } else {
            if !ofx.OfxFieldHasRow(job.host_field, y) { continue }
            base: int = py * width
            if job.output.components == .RGB || job.output.components == .RGBA {
                // converted in place (the row is stored once) and written a row at a time
                luma, in_phase, quadrature: []f32 = job.workspace.y[base:base + width], job.workspace.i[base:base + width], job.workspace.q[base:base + width]
                for x in 0 ..< width { luma[x], in_phase[x], quadrature[x] = YiqToRgb(luma[x], in_phase[x], quadrature[x]) }
                ofx.OfxImageWriteRow(job.output, x1, y, width, luma, in_phase, quadrature)
                ofx.OfxImageCopyAlphaRow(job.output, job.source, x1, y, width)
                continue
            }
            for x in 0 ..< width {
                px: i32 = x1 + i32(x)
                if job.output.components == .Alpha {
                    ofx.OfxImageSet(job.output, px, y, 3, job.workspace.y[base + x])      // the luma of the result
                    continue
                }
                r, g, b := YiqToRgb(job.workspace.y[base + x], job.workspace.i[base + x], job.workspace.q[base + x])
                if job.output.components == .YUVA { r, g, b = rgbToYuv(r, g, b, chromaOffset(job.output)) }
                ofx.OfxImageSet(job.output, px, y, 0, r)
                ofx.OfxImageSet(job.output, px, y, 1, g)
                ofx.OfxImageSet(job.output, px, y, 2, b)
                ofx.OfxImageSet(job.output, px, y, 3, ofx.OfxImageGet(job.source, px, y, 3))
            }
        }
    }
}

@(private="file")
runnerRun :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    ofx.OfxBandRun(threads, parts, body, arg)
}

// The time of the source frame the render at `time` shows (the time itself unless the camera has a frame rate); the frame rate of the source is the one of the effect, 25 when the host has none
@(private="file")
heldTime :: proc(effect: ofx.OfxImageEffectHandle, time: f64, settings: Settings) -> f64 {
    if !settings.camera.enabled || settings.camera.frame_rate <= 0 { return time }
    return FrameHoldTime(time, f64(settings.camera.frame_rate), sourceRate(effect))
}

// The frame rate of the effect (the source), 25 when the host has none
@(private="file")
sourceRate :: proc(effect: ofx.OfxImageEffectHandle) -> f64 {
    set: ofx.OfxPropertySetHandle
    if !ofx.OfxFailed(effects.getPropertySet(effect, &set)) {
        if rate, status := ofx.OfxPropGetDouble(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RATE); !ofx.OfxFailed(status) && rate > 0 { return rate }
    }
    return 25
}

// Whether the compression has errors that persist from frame to frame (so the replay of the frames since the keyframe is needed)
@(private="file")
moshWanted :: proc(comp: Compression, interval: int) -> bool {
    lost: bool = comp.loss > 0 && comp.concealment == .LAST_PICTURE
    return comp.enabled && interval > 0 && (comp.datamosh > 0 || (comp.motion != .NONE && comp.motion_speed != 0) || lost)
}

// Whether the encoder of Video 1 needs its picture at the frame before (blocks that did not change are not sent); the replay of the keyframes of the decoder uses the same planes, so it wins
@(private="file")
videoWanted :: proc(comp: Compression, interval: int) -> bool {
    return comp.enabled && comp.codec == .BLOCK_COLORS && interval > 0 && !moshWanted(comp, interval)
}

// Whether the buffer of the bitrate limit is worked out from the frames since the keyframe
@(private="file")
rateWanted :: proc(comp: Compression, interval: int) -> bool {
    return comp.enabled && comp.codec == .DCT && interval > 0 && comp.bitrate > 0 && comp.buffer > 0
}

// A number for all the values of the controls (and the field mapping): a replay of the frame before can be built on only with the same ones
@(private="file")
valuesKey :: proc(values: ControlValues, frame_mul: int) -> u64 {
    hash: u64 = 0xcbf29ce484222325 ~ u64(frame_mul)
    for value in values {
        bits: u64 = transmute(u64)value
        for shift in 0 ..< 8 { hash = (hash ~ ((bits >> uint(shift * 8)) & 0xff)) * 0x100000001b3 }
    }
    return hash
}

// What the loading of a source frame in the middle of a render needs
@(private="file")
SourceAt :: struct {
    job: ^Job,
    effect: ofx.OfxImageEffectHandle,
    settings: ^Settings,
    capture: CaptureSpec,       // when wanted, the frames of the replays are scaled to the capture picture (through the planes `previous` of the picture, which are the room of that)
    runner: Runner,
}

// The source frame `frame` into `into` planes (the held frame of a slow camera); false when the host has none or in another format than the picture
@(private="file")
sourceInto :: proc(at: ^SourceAt, frame: f64, into: [3][]f32) -> bool {
    image, status := ofx.OfxImageFetch(effects, properties, at.effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, heldTime(at.effect, frame, at.settings^))
    if ofx.OfxFailed(status) { return false }
    defer ofx.OfxImageRelease(effects, image)
    if image.depth != at.job.source.depth || image.components != at.job.source.components { return false }
    saved: ofx.OfxImage = at.job.source
    saved_fields: CameraFields = at.job.fields
    at.job.source, at.job.target, at.job.fields = image, into, .PROGRESSIVE      // the frames of the replays are the pictures themselves
    ofx.OfxBandRun(threads, ofx.OfxCpus(threads), convertRows, at.job)
    at.job.source, at.job.target, at.job.fields = saved, {}, saved_fields
    return true
}

@(private="file")
moshLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    at: ^SourceAt = cast(^SourceAt)user
    if !at.capture.wanted { return sourceInto(at, f64(frame), into) }
    return sourceCaptured(at, f64(frame), into)
}

// A source frame as the camera sees it: into the room of the picture, then scaled to the capture size into `into`
@(private="file")
sourceCaptured :: proc(at: ^SourceAt, frame: f64, into: [3][]f32) -> bool {
    full: ^Workspace = &at.job.workspace
    if !sourceInto(at, frame, full.previous) { return false }
    c: CaptureSpec = at.capture
    CaptureFromYiq(full.previous, full.width, full.height, into, c.width, c.height, full.scratch, c.aliasing, c.one_chip, c.one_field, at.runner)
    return true
}

// The host asks which frames of the source a render needs: the held one (and the one before it for lost blocks that show the last picture)
@(private="file")
framesNeeded :: proc(effect: ofx.OfxImageEffectHandle, in_args, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    values: ControlValues
    if values, status = readControls(effect, time); ofx.OfxFailed(status) { return status }
    settings: Settings = SettingsFromValues(values)
    held: f64 = heldTime(effect, time, settings)
    interlaced: bool = settings.camera.enabled && (settings.camera.fields == .WOVEN || settings.camera.fields == .BLENDED)
    first: f64 = held - 1 if interlaced || (settings.compression.enabled && settings.compression.loss > 0 && settings.compression.concealment == .LAST_PICTURE) else held     // the picture before, for lost blocks
    interval: int = MoshInterval(settings.compression.keyframes, sourceRate(effect))
    if moshWanted(settings.compression, interval) || rateWanted(settings.compression, interval) || videoWanted(settings.compression, interval) {
        // the errors of the decoder come from every frame since its last keyframe
        first = heldTime(effect, f64(MoshStart(settings.compression, interval, int(time + 0.5))), settings)
    }
    ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX + ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, first, 0)
    ofx.OfxPropSetDouble(properties, out_args, ofx.OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX + ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, held, 1)
    return ofx.OFX_STAT_OK
}

@(private="file")
render :: proc(effect: ofx.OfxImageEffectHandle, in_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    inst: ^Instance = instanceOf(effect, false)
    if inst == nil { return ofx.OFX_STAT_ERR_BAD_HANDLE }
    time, status := ofx.OfxPropGetDouble(properties, in_args, ofx.OFX_PROP_TIME)
    if ofx.OfxFailed(status) { return status }
    window: [4]i32
    for i in 0 ..< 4 {
        window[i], status = ofx.OfxPropGetInt(properties, in_args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, i32(i))
        if ofx.OfxFailed(status) { return status }
    }
    values: ControlValues
    if values, status = readControls(effect, time); ofx.OfxFailed(status) { return status }
    settings: Settings = SettingsFromValues(values)

    // a slow camera shows the source frame it took last
    source_time: f64 = heldTime(effect, time, settings)
    source, source_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, source_time)
    if ofx.OfxFailed(source_status) { return source_status }
    output, output_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, time)
    if ofx.OfxFailed(output_status) {
        ofx.OfxImageRelease(effects, source)
        return output_status
    }
    defer { ofx.OfxImageRelease(effects, output); ofx.OfxImageRelease(effects, source) }
    if source.depth != output.depth || source.depth == .Other || source.components == .Other || output.components == .Other { return ofx.OFX_STAT_ERR_FORMAT }

    width, height: int = int(window[2] - window[0]), int(window[3] - window[1])
    if width <= 0 || height <= 0 { return ofx.OFX_STAT_OK }
    frame: int = int(time + 0.5)
    field: Field = FieldOf(settings.use_field, frame)
    // a one chip sensor reads each frame and the fields are put together from what was read (NTSCRT's order): room for the sensed frame before
    interlaced: bool = settings.camera.enabled && (settings.camera.fields == .WOVEN || settings.camera.fields == .BLENDED)
    sense_first: bool = interlaced && settings.camera.sensor != .THREE_CHIPS && field == .BOTH && width >= 8 && height >= SENSOR_MIN_ROWS
    // lost blocks of the compression show the picture before: the source one frame earlier (of the held one)
    wants_previous: bool = settings.compression.enabled && settings.compression.loss > 0 && settings.compression.concealment == .LAST_PICTURE
    // keyframes: the errors of the decoder that persist (a thrown away keyframe, added motion, lost blocks) are found again from the last keyframe it received
    comp: Compression = settings.compression
    interval: int = MoshInterval(comp.keyframes, sourceRate(effect))
    // a keyframe arrives whole (NTSCRT: "streams protect them"): the frame that opens a group of pictures loses no block, the first one of a clip included
    settings.compression.key_frame = MoshIsKeyFrame(interval, frame)
    wants_mosh: bool = moshWanted(comp, interval)
    // the bitrate limit: the frames since the keyframe borrow from the buffer and pay it back (skipped frames show the last one sent)
    settings.compression.buffer_frames = rateBufferFrames(comp.buffer, f32(sourceRate(effect)), interval)
    wants_rate: bool = rateWanted(comp, interval)
    wants_video: bool = videoWanted(comp, interval)
    // the camera and the codec work on the capture picture when it is smaller (NTSCRT): one pass over the picture before the analog stages, the caches of the replays at full size are not used then
    capture: CaptureSpec = CaptureSpecMake(&settings, width, height)
    interleaved: bool = field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER
    capture.wanted = capture.wanted && !interlaced && !(interleaved && settings.signal) && !wants_rate && !wants_video
    if capture.wanted && interleaved { field = .BOTH }       // without the signal the fields make no difference
    workspace, ok := instanceWorkspace(effect, inst, width, height, wants_previous || sense_first || capture.wanted, (wants_mosh || wants_rate || wants_video) && !capture.wanted, AliasWanted(settings.resolution) && !capture.wanted)
    if !ok { return ofx.OFX_STAT_ERR_MEMORY }
    small: Workspace
    if capture.wanted {
        small, ok = instanceCapture(effect, inst, capture.width, capture.height, wants_previous, wants_mosh)
        if !ok { return ofx.OFX_STAT_ERR_MEMORY }
    }

    // The job is memory of the host while the threads run
    raw: rawptr
    if status = memory.memoryAlloc(rawptr(effect), size_of(Job), &raw); ofx.OfxFailed(status) { return status }
    defer memory.memoryFree(raw)
    job: ^Job = cast(^Job)raw
    // interlaced cameras: the odd lines come from the frame before
    fields: CameraFields = settings.camera.fields if settings.camera.enabled else .PROGRESSIVE
    before: ofx.OfxImage = source
    before_fetched: bool                // not by comparing the pixels: a host may hand out the same buffer for another time (a still picture), the image is ours to give back all the same
    if fields == .WOVEN || fields == .BLENDED {
        earlier, earlier_status := ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, source_time - 1)
        if !ofx.OfxFailed(earlier_status) {
            if earlier.depth == source.depth && earlier.components == source.components { before, before_fetched = earlier, true } else { ofx.OfxImageRelease(effects, earlier) }
        }
    }
    defer if before_fetched { ofx.OfxImageRelease(effects, before) }
    job^ = {workspace = workspace, source = source, output = output, window = window, field = Field.BOTH if capture.wanted else field, host_field = ofx.OfxFieldToRender(properties, in_args), before = before, fields = fields}
    sense_first = sense_first && before.data != source.data
    loadSource(job, settings.camera, sense_first)
    if sense_first && !wants_previous { job.workspace.previous = {} }       // the room only held the sensed frame before
    at: SourceAt = {job = job, effect = effect, settings = &settings, capture = capture, runner = {parts = ofx.OfxCpus(threads), run = runnerRun}}
    if wants_rate {
        planes: MoshPlanes = job.workspace.mosh
        fill, shown, rate_ok := RateReplay(settings.compression, interval, frame, width, FieldRows(field, height), &planes, moshLoad, &at, {parts = ofx.OfxCpus(threads), run = runnerRun}, &inst.rate if comp.reuse else nil, valuesKey(values, 1))
        if rate_ok {
            job.workspace.mosh.active = false
            settings.compression.fill = f32(fill)
            if shown != frame {
                // the codec sent nothing: the decoder shows the frame it had, the effect works on that source
                held: ofx.OfxImage
                held, status = ofx.OfxImageFetch(effects, properties, effect, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, heldTime(effect, f64(shown), settings))
                if ofx.OfxFailed(status) { return status }
                ofx.OfxImageRelease(effects, source)
                source, job.source = held, held
                job.workspace.sensed = false
                loadSource(job, settings.camera, sense_first)
            }
        }
    }
    if capture.wanted {
        // the picture itself is scaled first: the room `previous` holds the frame before while the replays load, which clobbers the planes of the picture only after it was captured
        CaptureFromYiq({job.workspace.y, job.workspace.i, job.workspace.q}, width, height, {small.y, small.i, small.q}, capture.width, capture.height, job.workspace.scratch, capture.aliasing, capture.one_chip, capture.one_field, at.runner)
        if wants_previous && !sourceCaptured(&at, time - 1, small.previous) { small.previous = {} }
        if wants_mosh {
            planes: MoshPlanes = small.mosh
            if MoshReplay(comp, interval, frame, capture.width, capture.height, &planes, small.scratch, small.previous, u64(u32(settings.random_seed)), 1, moshLoad, &at, at.runner) {
                small.mosh = planes
                small.mosh.active = true
            }
        }
        inst.mosh = {}
        aspect: f32 = f32(source.pixel_aspect)
        EffectRunCaptured(&job.workspace, &small, &settings, field, frame, {1 / aspect, 1}, at.runner)
        job.store = true
        ofx.OfxBandRun(threads, ofx.OfxCpus(threads), convertRows, job)
        return ofx.OFX_STAT_OK
    }
    if wants_previous && !sourceInto(&at, time - 1, job.workspace.previous) { job.workspace.previous = {} }      // no picture before: the block stays as it is
    if wants_mosh {
        planes: MoshPlanes = job.workspace.mosh
        frame_mul: int = 2 if field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER else 1
        // the replay writes the picture the decoder held before into `previous` (when it has planes)
        cache: ^MoshCache = &inst.mosh if comp.reuse else nil
        if cache == nil { inst.mosh = {} }
        if MoshReplay(comp, interval, frame, width, height, &planes, job.workspace.scratch, job.workspace.previous, u64(u32(settings.random_seed)), frame_mul, moshLoad, &at,
                      {parts = ofx.OfxCpus(threads), run = runnerRun}, cache, valuesKey(values, frame_mul)) {
            job.workspace.mosh = planes
            job.workspace.mosh.active = true
        }
    }
    if wants_video {
        // Video 1 does not send a block that did not change: its encoder's picture at the frame before is what such a block keeps
        planes: MoshPlanes = job.workspace.mosh
        video_cache: ^Video1Cache = &inst.video if comp.reuse else nil
        if video_cache == nil { inst.video = {} }
        if Video1Replay(settings.compression, interval, frame, width, FieldRows(field, height), &planes, moshLoad, &at, {parts = ofx.OfxCpus(threads), run = runnerRun}, video_cache, valuesKey(values, 1)) {
            job.workspace.mosh.reference = true
        }
    }
    // wide pixels (aspect above 1) hold less of the picture horizontally, so the horizontal filters shrink by the same ratio
    aspect: f32 = f32(source.pixel_aspect)
    EffectRun(&job.workspace, &settings, field, frame, {1 / aspect, 1}, {parts = ofx.OfxCpus(threads), run = runnerRun})
    job.store = true
    ofx.OfxBandRun(threads, ofx.OfxCpus(threads), convertRows, job)
    return ofx.OFX_STAT_OK
}

@(private="file") plugin: ofx.OfxPlugin = {
    pluginApi = ofx.OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = ofx.OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.odin_utilities.openfx.ntsc",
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

@(test)
testFieldRows :: proc(t: ^testing.T) {
    now, earlier: [4 * 4 * 3]f32
    for k in 0 ..< len(now) { now[k], earlier[k] = 0.8, 0.2 }
    job: Job = {window = {0, 0, 4, 4}}
    job.workspace.height = 4
    job.source = {data = cast([^]u8)&now, row_bytes = 4 * 3 * 4, depth = .Float, components = .RGB}
    job.before = {data = cast([^]u8)&earlier, row_bytes = 4 * 3 * 4, depth = .Float, components = .RGB}
    r, g, b: [4]f32
    check :: proc(t: ^testing.T, job: ^Job, fields: CameraFields, py: int, want: f32, r, g, b: []f32) {
        job.fields = fields
        readFieldRow(job, py, r, g, b)
        testing.expect(t, abs(r[0] - want) < 1e-6 && abs(g[3] - want) < 1e-6 && abs(b[1] - want) < 1e-6, "the line of the fields")
    }
    check(t, &job, .WOVEN, 0, 0.8, r[:], g[:], b[:])        // even lines are the frame
    check(t, &job, .WOVEN, 1, 0.2, r[:], g[:], b[:])        // odd lines the frame before
    check(t, &job, .ONE_FIELD, 1, 0.8, r[:], g[:], b[:])    // one field repeats the even line
    check(t, &job, .BLENDED, 1, 0.5, r[:], g[:], b[:])      // 1-2-1 of 0.8, 0.2, 0.8
    check(t, &job, .BLENDED, 0, 0.65, r[:], g[:], b[:])     // the top line has no line above: it counts twice
}
