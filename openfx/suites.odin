// Helpers for the plug-in side of OpenFX: fetching suites and reading and writing properties with Odin types.
// They are thin: every one is one call through the suite struct, with the status passed on. Not part of the C headers.
package openfx

import "base:runtime"
import "core:c"
import "core:testing"

// Whether a status is an error. The Reply... codes answer a question and are not errors.
OfxFailed :: proc "contextless" (status: OfxStatus) -> bool {
    switch status {
    case OFX_STAT_OK, OFX_STAT_REPLY_YES, OFX_STAT_REPLY_NO, OFX_STAT_REPLY_DEFAULT: return false
    }
    return true
}

// The name of a status for logs.
OfxStatusName :: proc "contextless" (status: OfxStatus) -> string {
    switch status {
    case OFX_STAT_OK:                       return "OK"
    case OFX_STAT_FAILED:                   return "Failed"
    case OFX_STAT_ERR_FATAL:                return "ErrFatal"
    case OFX_STAT_ERR_UNKNOWN:              return "ErrUnknown"
    case OFX_STAT_ERR_MISSING_HOST_FEATURE: return "ErrMissingHostFeature"
    case OFX_STAT_ERR_UNSUPPORTED:          return "ErrUnsupported"
    case OFX_STAT_ERR_EXISTS:               return "ErrExists"
    case OFX_STAT_ERR_FORMAT:               return "ErrFormat"
    case OFX_STAT_ERR_MEMORY:               return "ErrMemory"
    case OFX_STAT_ERR_BAD_HANDLE:           return "ErrBadHandle"
    case OFX_STAT_ERR_BAD_INDEX:            return "ErrBadIndex"
    case OFX_STAT_ERR_VALUE:                return "ErrValue"
    case OFX_STAT_REPLY_YES:                return "ReplyYes"
    case OFX_STAT_REPLY_NO:                 return "ReplyNo"
    case OFX_STAT_REPLY_DEFAULT:            return "ReplyDefault"
    case OFX_STAT_UNLICENSED:               return "Unlicensed"
    case OFX_STAT_ERR_IMAGE_FORMAT:         return "ErrImageFormat"
    case OFX_STAT_GPU_OUT_OF_MEMORY:        return "GPUOutOfMemory"
    case OFX_STAT_GPU_RENDER_FAILED:        return "GPURenderFailed"
    }
    return "unknown"
}

// Fetch a suite of a given version as its struct type. Returns nil when the host does not have it:
// `suite := OfxFetchSuite(host, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 1)`.
OfxFetchSuite :: proc "contextless" (host: ^OfxHost, $T: typeid, name: cstring, version: c.int) -> ^T {
    if host == nil || host.fetchSuite == nil { return nil }
    return cast(^T)host.fetchSuite(host.host, name, version)
}

OfxPropGetString :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, index: c.int = 0) -> (value: cstring, status: OfxStatus) {
    status = suite.propGetString(props, name, index, &value)
    return
}

OfxPropGetInt :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, index: c.int = 0) -> (value: c.int, status: OfxStatus) {
    status = suite.propGetInt(props, name, index, &value)
    return
}

// The per clip properties of the regions of interest and frames needed actions are named with the clip name added to these.
OFX_IMAGE_CLIP_PROP_ROI_PREFIX         :: "OfxImageClipPropRoI_"
OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX :: "OfxImageClipPropFrameRange_"

OfxPropGetDouble :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, index: c.int = 0) -> (value: c.double, status: OfxStatus) {
    status = suite.propGetDouble(props, name, index, &value)
    return
}

OfxPropGetPointer :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, index: c.int = 0) -> (value: rawptr, status: OfxStatus) {
    status = suite.propGetPointer(props, name, index, &value)
    return
}

// The number of values a property holds (0 when it is not set).
OfxPropDimension :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring) -> (count: c.int, status: OfxStatus) {
    status = suite.propGetDimension(props, name, &count)
    return
}

OfxPropSetString :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, value: cstring, index: c.int = 0) -> OfxStatus {
    return suite.propSetString(props, name, index, value)
}

OfxPropSetInt :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, value: c.int, index: c.int = 0) -> OfxStatus {
    return suite.propSetInt(props, name, index, value)
}

OfxPropSetDouble :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, value: c.double, index: c.int = 0) -> OfxStatus {
    return suite.propSetDouble(props, name, index, value)
}

OfxPropSetPointer :: proc "contextless" (suite: ^OfxPropertySuiteV1, props: OfxPropertySetHandle, name: cstring, value: rawptr, index: c.int = 0) -> OfxStatus {
    return suite.propSetPointer(props, name, index, value)
}

// Parameter values: the host writes through the pointer given after the handle. One wrapper per kind of parameter that has a single value.
OfxParamGetInt :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: c.int, status: OfxStatus) {
    status = suite.paramGetValue(param, &value)
    return
}

OfxParamGetDouble :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: c.double, status: OfxStatus) {
    status = suite.paramGetValue(param, &value)
    return
}

OfxParamGetDoubleAtTime :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, time: OfxTime) -> (value: c.double, status: OfxStatus) {
    status = suite.paramGetValueAtTime(param, time, &value)
    return
}

OfxParamGetString :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: cstring, status: OfxStatus) {
    status = suite.paramGetValue(param, &value)
    return
}

OfxParamSetInt :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: c.int) -> OfxStatus {
    return suite.paramSetValue(param, value)
}

OfxParamSetDouble :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: c.double) -> OfxStatus {
    return suite.paramSetValue(param, value)
}

OfxParamSetString :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: cstring) -> OfxStatus {
    return suite.paramSetValue(param, value)
}

// Parameters with several values: the host writes one value through each pointer.
OfxParamGetDouble2D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [2]c.double, status: OfxStatus) {
    status = suite.paramGetValue(param, &value[0], &value[1])
    return
}

OfxParamGetDouble3D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [3]c.double, status: OfxStatus) {
    status = suite.paramGetValue(param, &value[0], &value[1], &value[2])
    return
}

// An RGB parameter: red, green, blue.
OfxParamGetRGB :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [3]c.double, status: OfxStatus) {
    return OfxParamGetDouble3D(suite, param)
}

OfxParamGetRGBA :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [4]c.double, status: OfxStatus) {
    status = suite.paramGetValue(param, &value[0], &value[1], &value[2], &value[3])
    return
}

OfxParamGetInt2D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [2]c.int, status: OfxStatus) {
    status = suite.paramGetValue(param, &value[0], &value[1])
    return
}

OfxParamGetInt3D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle) -> (value: [3]c.int, status: OfxStatus) {
    status = suite.paramGetValue(param, &value[0], &value[1], &value[2])
    return
}

OfxParamSetDouble2D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: [2]c.double) -> OfxStatus {
    return suite.paramSetValue(param, value[0], value[1])
}

OfxParamSetDouble3D :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: [3]c.double) -> OfxStatus {
    return suite.paramSetValue(param, value[0], value[1], value[2])
}

OfxParamSetRGB :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: [3]c.double) -> OfxStatus {
    return OfxParamSetDouble3D(suite, param, value)
}

OfxParamSetRGBA :: proc "contextless" (suite: ^OfxParameterSuiteV1, param: OfxParamHandle, value: [4]c.double) -> OfxStatus {
    return suite.paramSetValue(param, value[0], value[1], value[2], value[3])
}

OfxImageDepth :: enum { Other, Byte, Short, Float, Half }
OfxImageComponents :: enum { Other, RGBA, RGB, Alpha, YUVA }

// An image of a clip as a plug-in reads it: the buffer, where its first pixel is, the bytes of a row and the depth of the pixels.
// The origin of the bounds is the first pixel of the buffer. Release it with OfxImageRelease, in the reverse order of getting.
OfxImage :: struct {
    props:     OfxPropertySetHandle,
    data:      [^]u8,
    x1, y1:    c.int,
    row_bytes: c.int,
    components: OfxImageComponents,   // Other (none) answers OFX_STAT_ERR_FORMAT like an unknown depth
    depth:     OfxImageDepth,  // Other for a depth these helpers do not read (a plug-in answers OFX_STAT_ERR_FORMAT)
    pixel_aspect: c.double,    // width / height of a pixel (1 when the host does not say)
}

// Get the image of a clip at a time. Fails with the status of the host, or OFX_STAT_FAILED when the host gave no buffer.
OfxImageFetch :: proc "contextless" (effects: ^OfxImageEffectSuiteV1, properties: ^OfxPropertySuiteV1, effect: OfxImageEffectHandle, clip_name: cstring, time: OfxTime) -> (image: OfxImage, status: OfxStatus) {
    clip: OfxImageClipHandle
    if status = effects.clipGetHandle(effect, clip_name, &clip, nil); OfxFailed(status) { return }
    if status = effects.clipGetImage(clip, time, nil, &image.props); OfxFailed(status) { return }
    data: rawptr
    data, status = OfxPropGetPointer(properties, image.props, OFX_IMAGE_PROP_DATA)
    image.data = cast([^]u8)data
    image.x1, _ = OfxPropGetInt(properties, image.props, OFX_IMAGE_PROP_BOUNDS, 0)
    image.y1, _ = OfxPropGetInt(properties, image.props, OFX_IMAGE_PROP_BOUNDS, 1)
    image.row_bytes, _ = OfxPropGetInt(properties, image.props, OFX_IMAGE_PROP_ROW_BYTES)
    depth: cstring
    depth, _ = OfxPropGetString(properties, image.props, OFX_IMAGE_EFFECT_PROP_PIXEL_DEPTH)
    components: cstring
    components, _ = OfxPropGetString(properties, image.props, OFX_IMAGE_EFFECT_PROP_COMPONENTS)
    image.components = .Other
    switch components {
    case OFX_IMAGE_COMPONENT_RGBA:  image.components = .RGBA
    case OFX_IMAGE_COMPONENT_RGB:   image.components = .RGB
    case OFX_IMAGE_COMPONENT_ALPHA: image.components = .Alpha
    case OFX_IMAGE_COMPONENT_YUVA:  image.components = .YUVA      // channels 0..2 are Y, U, V as stored: the plug-in converts
    }
    aspect, aspect_status := OfxPropGetDouble(properties, image.props, OFX_IMAGE_PROP_PIXEL_ASPECT_RATIO)
    image.pixel_aspect = aspect if !OfxFailed(aspect_status) && aspect > 0 else 1
    image.depth = .Other
    switch depth {
    case OFX_BIT_DEPTH_BYTE:  image.depth = .Byte
    case OFX_BIT_DEPTH_SHORT: image.depth = .Short
    case OFX_BIT_DEPTH_FLOAT: image.depth = .Float
    case OFX_BIT_DEPTH_HALF:  image.depth = .Half
    }
    if image.data == nil { status = OFX_STAT_FAILED }
    return
}

OfxImageRelease :: proc "contextless" (effects: ^OfxImageEffectSuiteV1, image: OfxImage) -> OfxStatus {
    return effects.clipReleaseImage(image.props)
}

// The first byte of the RGBA pixel at x, y (four bytes, shorts or floats); cast it to [^]f32, [^]f16 or [^]u16 for those depths.
OfxImagePixel :: proc "contextless" (image: OfxImage, x, y: c.int) -> [^]u8 {
    channel_size: int = 1
    #partial switch image.depth {
    case .Short, .Half: channel_size = 2
    case .Float: channel_size = 4
    }
    pixel_size: int = channel_size * OfxImageChannels(image)
    return image.data[int(y - image.y1) * int(image.row_bytes) + int(x - image.x1) * pixel_size:]
}

// How many channels a pixel of the image has.
OfxImageChannels :: proc "contextless" (image: OfxImage) -> int {
    #partial switch image.components {
    case .RGB:   return 3
    case .Alpha: return 1
    }
    return 4
}

// The place of channel k (0 red .. 3 alpha) in the pixel, -1 when the image has none (alpha of RGB, colours of an alpha image).
@(private="file")
imageChannel :: proc "contextless" (image: OfxImage, k: int) -> int {
    #partial switch image.components {
    case .RGB:   return k if k < 3 else -1
    case .Alpha: return 0 if k == 3 else -1
    }
    return k
}

// The field a render call asks for (OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER): a host that does not fields says nothing, which is both.
OfxFieldToRender :: proc "contextless" (props: ^OfxPropertySuiteV1, in_args: OfxPropertySetHandle) -> cstring {
    field, status := OfxPropGetString(props, in_args, OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER)
    if OfxFailed(status) || field == nil { return OFX_IMAGE_FIELD_NONE }
    return field
}

// Whether the row y belongs to the field: the lower field is the rows 0, 2, 4 ..., the upper one 1, 3, 5 ... (the rows of the
// image as the plug-in sees them, row 0 at the lower left corner); anything else (none, both) is every row.
OfxFieldHasRow :: proc "contextless" (field: cstring, y: c.int) -> bool {
    if field == OFX_IMAGE_FIELD_LOWER { return y & 1 == 0 }
    if field == OFX_IMAGE_FIELD_UPPER { return y & 1 == 1 }
    return true
}

// A channel of a pixel (k 0..3) as a number where 1 is white whatever the depth (bytes /255, shorts /65535, floats and halves as they are).
OfxImageGet :: proc "contextless" (image: OfxImage, x, y: c.int, k: int) -> f32 {
    pixel: [^]u8 = OfxImagePixel(image, x, y)
    // A missing alpha is opaque, missing colours are black.
    place: int = imageChannel(image, k)
    if place < 0 { return 1 if k == 3 else 0 }
    switch image.depth {
    case .Byte:  return f32(pixel[place]) / 255
    case .Short: return f32((cast([^]u16)pixel)[place]) / 65535
    case .Float: return (cast([^]f32)pixel)[place]
    case .Half:  return f32((cast([^]f16)pixel)[place])
    case .Other: return 0
    }
    return 0
}

// The colour channels (red, green, blue) of `count` pixels of row y from x, as numbers where 1 is white, into r, g and b: the same numbers as OfxImageGet, one loop per depth instead of a call per
// channel (several times quicker on a picture of a real size). For RGB and RGBA images only; any other image reads as black.
OfxImageReadRow :: proc "contextless" (image: OfxImage, x, y: c.int, count: int, r, g, b: []f32) {
    channels: int = OfxImageChannels(image)
    if image.components != .RGB && image.components != .RGBA {
        for i in 0 ..< count { r[i], g[i], b[i] = 0, 0, 0 }
        return
    }
    row: [^]u8 = OfxImagePixel(image, x, y)
    switch image.depth {
    case .Byte:
        for i in 0 ..< count { p: [^]u8 = row[i * channels:]; r[i], g[i], b[i] = f32(p[0]) / 255, f32(p[1]) / 255, f32(p[2]) / 255 }          // divided, as OfxImageGet does: the same bits
    case .Short:
        for i in 0 ..< count { p: [^]u16 = (cast([^]u16)row)[i * channels:]; r[i], g[i], b[i] = f32(p[0]) / 65535, f32(p[1]) / 65535, f32(p[2]) / 65535 }
    case .Float:
        for i in 0 ..< count { p: [^]f32 = (cast([^]f32)row)[i * channels:]; r[i], g[i], b[i] = p[0], p[1], p[2] }
    case .Half:
        for i in 0 ..< count { p: [^]f16 = (cast([^]f16)row)[i * channels:]; r[i], g[i], b[i] = f32(p[0]), f32(p[1]), f32(p[2]) }
    case .Other:
        for i in 0 ..< count { r[i], g[i], b[i] = 0, 0, 0 }
    }
}

// The reverse of OfxImageReadRow for the colour channels (the alpha is left alone, see OfxImageCopyAlphaRow); integer depths round and clamp like OfxImageSet. RGB and RGBA images only.
OfxImageWriteRow :: proc "contextless" (image: OfxImage, x, y: c.int, count: int, r, g, b: []f32) {
    if image.components != .RGB && image.components != .RGBA { return }
    channels: int = OfxImageChannels(image)
    row: [^]u8 = OfxImagePixel(image, x, y)
    switch image.depth {
    case .Byte:
        for i in 0 ..< count {
            p: [^]u8 = row[i * channels:]
            p[0], p[1], p[2] = u8(clamp(r[i] * 255 + 0.5, 0, 255)), u8(clamp(g[i] * 255 + 0.5, 0, 255)), u8(clamp(b[i] * 255 + 0.5, 0, 255))
        }
    case .Short:
        for i in 0 ..< count {
            p: [^]u16 = (cast([^]u16)row)[i * channels:]
            p[0], p[1], p[2] = u16(clamp(r[i] * 65535 + 0.5, 0, 65535)), u16(clamp(g[i] * 65535 + 0.5, 0, 65535)), u16(clamp(b[i] * 65535 + 0.5, 0, 65535))
        }
    case .Float:
        for i in 0 ..< count { p: [^]f32 = (cast([^]f32)row)[i * channels:]; p[0], p[1], p[2] = r[i], g[i], b[i] }
    case .Half:
        for i in 0 ..< count {
            p: [^]f16 = (cast([^]f16)row)[i * channels:]
            p[0], p[1], p[2] = f16(clamp(r[i], -65504, 65504)), f16(clamp(g[i], -65504, 65504)), f16(clamp(b[i], -65504, 65504))
        }
    case .Other:
    }
}

// The alpha of `count` pixels of the source into the output (an output without alpha has nowhere to put it; a source without one is opaque). Raw copy when both have the same depth and an alpha.
OfxImageCopyAlphaRow :: proc "contextless" (output, source: OfxImage, x, y: c.int, count: int) {
    if output.components != .RGBA { return }
    if source.components == .RGBA && source.depth == output.depth {
        out_channels, in_channels: int = 4, 4
        out_row, in_row: [^]u8 = OfxImagePixel(output, x, y), OfxImagePixel(source, x, y)
        #partial switch output.depth {
        case .Byte:  for i in 0 ..< count { out_row[i * out_channels + 3] = in_row[i * in_channels + 3] }
        case .Short, .Half: for i in 0 ..< count { (cast([^]u16)out_row)[i * out_channels + 3] = (cast([^]u16)in_row)[i * in_channels + 3] }
        case .Float: for i in 0 ..< count { (cast([^]f32)out_row)[i * out_channels + 3] = (cast([^]f32)in_row)[i * in_channels + 3] }
        }
        return
    }
    for i in 0 ..< count { OfxImageSet(output, x + c.int(i), y, 3, OfxImageGet(source, x + c.int(i), y, 3)) }
}

// The reverse of OfxImageGet: integer depths round and clamp to black and white, floats keep any value.
OfxImageSet :: proc "contextless" (image: OfxImage, x, y: c.int, k: int, value: f32) {
    place: int = imageChannel(image, k)
    if place < 0 { return }                  // writing a channel the image does not have is not an error: it has nowhere to go
    pixel: [^]u8 = OfxImagePixel(image, x, y)
    switch image.depth {
    case .Byte:  pixel[place] = u8(clamp(value * 255 + 0.5, 0, 255))
    case .Short: (cast([^]u16)pixel)[place] = u16(clamp(value * 65535 + 0.5, 0, 65535))
    case .Float: (cast([^]f32)pixel)[place] = value
    case .Half:  (cast([^]f16)pixel)[place] = f16(clamp(value, -65504, 65504))     // beyond the largest half a float would turn infinite
    case .Other:
    }
}

// The threads the host offers (1 when it has no multi thread suite).
OfxCpus :: proc "contextless" (threads: ^OfxMultiThreadSuiteV1) -> int {
    cpus: c.uint = 1
    if threads != nil { if OfxFailed(threads.multiThreadNumCPUs(&cpus)) || cpus == 0 { cpus = 1 } }
    return int(cpus)
}

@(private="file")
BandTask :: struct {
    body: proc(part, parts: int, arg: rawptr),
    arg: rawptr,
}

@(private="file")
bandEntry :: proc "c" (index: c.uint, count: c.uint, arg: rawptr) {
    context = runtime.default_context()
    task: ^BandTask = cast(^BandTask)arg
    task.body(int(index), int(count), task.arg)
}

// Run `body(part, parts, arg)` for every part 0 ..< parts on the threads of the host and return when all are done. A band of rows is the usual part: part p of n
// works on the rows height * p / n up to height * (p + 1) / n, so the parts never touch the same row and need no lock. Without the suite, with one part or when the
// host refuses, the parts run one after the other on this thread: the work must not depend on the number of parts for the picture to be the same.
OfxBandRun :: proc(threads: ^OfxMultiThreadSuiteV1, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    count: int = max(parts, 1)
    task: BandTask = {body, arg}
    if threads == nil || count == 1 || OfxFailed(threads.multiThread(bandEntry, c.uint(count), &task)) {
        for part in 0 ..< count { body(part, count, arg) }
    }
}

// ---- tests: the mock host of mock_host.odin and a plug-in that describes itself to it.

@(private="file") test_fetched: ^OfxHost

@(private="file")
testSetHost :: proc "c" (host: ^OfxHost) { test_fetched = host }

// What a plug-in does on the describe action: it reads the host, then writes its label and its context through the property suite.
@(private="file")
testMain :: proc "c" (action: cstring, handle: rawptr, inArgs: OfxPropertySetHandle, outArgs: OfxPropertySetHandle) -> OfxStatus {
    if test_fetched == nil { return OFX_STAT_ERR_MISSING_HOST_FEATURE }
    props: ^OfxPropertySuiteV1 = OfxFetchSuite(test_fetched, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 1)
    if props == nil { return OFX_STAT_ERR_MISSING_HOST_FEATURE }
    if action == OFX_ACTION_DESCRIBE {
        effect: OfxPropertySetHandle = cast(OfxPropertySetHandle)handle
        OfxPropSetString(props, effect, OFX_PROP_LABEL, "Test effect")
        OfxPropSetInt(props, effect, OFX_IMAGE_EFFECT_PLUGIN_PROP_SINGLE_INSTANCE, 1)
        return OFX_STAT_OK
    }
    return OFX_STAT_REPLY_DEFAULT
}

@(private="file") test_plugin: OfxPlugin = {
    pluginApi = OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.example.test",
    pluginVersionMajor = 1,
    pluginVersionMinor = 2,
    setHost = testSetHost,
    mainEntry = testMain,
}

@(test)
test_a_plugin_describes_itself_through_the_host_suites :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    test_fetched = nil

    testing.expect_value(t, test_plugin.apiVersion, 1)
    test_plugin.setHost(&mock.host)
    testing.expect(t, OfxFetchSuite(&mock.host, OfxPropertySuiteV1, OFX_OPEN_GL_RENDER_SUITE, 1) == nil)
    testing.expect(t, OfxFetchSuite(&mock.host, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 2) == nil)

    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    status: OfxStatus = test_plugin.mainEntry(OFX_ACTION_DESCRIBE, rawptr(effect), nil, nil)
    testing.expect_value(t, status, OFX_STAT_OK)

    props: ^OfxPropertySuiteV1 = OfxFetchSuite(&mock.host, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 1)
    handle: OfxPropertySetHandle = OfxPropertySetHandle(effect)
    label, label_status := OfxPropGetString(props, handle, OFX_PROP_LABEL)
    testing.expect_value(t, label_status, OFX_STAT_OK)
    testing.expect_value(t, string(label), "Test effect")
    single, single_status := OfxPropGetInt(props, handle, OFX_IMAGE_EFFECT_PLUGIN_PROP_SINGLE_INSTANCE)
    testing.expect_value(t, single_status, OFX_STAT_OK)
    testing.expect_value(t, single, 1)

    _, missing := OfxPropGetInt(props, handle, OFX_PROP_NAME)
    testing.expect_value(t, missing, OFX_STAT_ERR_UNKNOWN)
    testing.expect(t, OfxFailed(missing))
    testing.expect(t, !OfxFailed(OFX_STAT_REPLY_DEFAULT))
    testing.expect_value(t, test_plugin.mainEntry("OfxActionUnload", nil, nil, nil), OFX_STAT_REPLY_DEFAULT)
}

@(test)
test_the_structs_have_the_layout_of_the_c_headers :: proc(t: ^testing.T) {
    testing.expect_value(t, size_of(OfxRectD), 32)
    testing.expect_value(t, size_of(OfxRectI), 16)
    testing.expect_value(t, size_of(OfxRGBAColourF), 16)
    testing.expect_value(t, size_of(OfxHost), 2 * size_of(rawptr))
    when size_of(rawptr) == 8 { testing.expect_value(t, size_of(OfxPlugin), 48) }
    testing.expect_value(t, size_of(OfxPropertySuiteV1), 18 * size_of(rawptr))
    testing.expect_value(t, size_of(OfxParameterSuiteV1), 18 * size_of(rawptr))
    testing.expect_value(t, size_of(OfxImageEffectSuiteV1), 13 * size_of(rawptr))
    testing.expect_value(t, size_of(OfxMultiThreadSuiteV1), 9 * size_of(rawptr))
    testing.expect_value(t, OFX_KEY_a, 0x061)
    testing.expect_value(t, OFX_KEY_A, 0x041)
    testing.expect_value(t, OFX_PROPERTY_SUITE, "OfxPropertySuite")
}

@(test)
test_image_helpers_read_and_write_every_depth_and_components :: proc(t: ^testing.T) {
    // A missing alpha reads opaque, missing colours read black, writes to a missing channel go nowhere.
    rgb: [2][3]u16 = {{65535, 0, 32768}, {1, 2, 3}}
    image: OfxImage = {data = cast([^]u8)&rgb, row_bytes = 12, depth = .Short, components = .RGB}
    testing.expect_value(t, OfxImageGet(image, 0, 0, 0), 1)
    testing.expect_value(t, OfxImageGet(image, 0, 0, 3), 1)                  // opaque
    OfxImageSet(image, 0, 0, 3, 0)
    testing.expect_value(t, rgb[0], [3]u16{65535, 0, 32768})                // nothing written
    OfxImageSet(image, 1, 0, 1, 0.5)
    testing.expect_value(t, rgb[1], [3]u16{1, 32768, 3})                    // only the green channel of the second pixel
    alpha: [2]u8 = {255, 51}
    mask: OfxImage = {data = cast([^]u8)&alpha, row_bytes = 2, depth = .Byte, components = .Alpha}
    testing.expect_value(t, OfxImageGet(mask, 1, 0, 3), 0.2)
    testing.expect_value(t, OfxImageGet(mask, 1, 0, 0), 0)                   // a mask has no colour
    OfxImageSet(mask, 0, 0, 3, 2)                                            // out of range clamps
    testing.expect_value(t, alpha[0], 255)
    // half floats: the same scale as floats (1 is white, values beyond 1 are kept), the largest finite half is the limit
    half: [2][4]f16
    picture: OfxImage = {data = cast([^]u8)&half, row_bytes = 8, depth = .Half, components = .RGBA}
    testing.expect_value(t, OfxImagePixel(picture, 1, 0), cast([^]u8)&half[1])
    OfxImageSet(picture, 1, 0, 0, 0.5)
    OfxImageSet(picture, 1, 0, 1, 3.25)
    OfxImageSet(picture, 1, 0, 2, 1e9)
    testing.expect_value(t, OfxImageGet(picture, 1, 0, 0), 0.5)
    testing.expect_value(t, OfxImageGet(picture, 1, 0, 1), 3.25)
    testing.expect_value(t, OfxImageGet(picture, 1, 0, 2), 65504)
    testing.expect_value(t, OfxImageGet(picture, 0, 0, 3), 0)
    testing.expect_value(t, OfxFieldHasRow(OFX_IMAGE_FIELD_LOWER, 4), true)
    testing.expect_value(t, OfxFieldHasRow(OFX_IMAGE_FIELD_LOWER, 5), false)
    testing.expect_value(t, OfxFieldHasRow(OFX_IMAGE_FIELD_UPPER, 5), true)
    testing.expect_value(t, OfxFieldHasRow(OFX_IMAGE_FIELD_BOTH, 5), true)
    testing.expect_value(t, OfxFieldHasRow(OFX_IMAGE_FIELD_NONE, 4), true)
}

@(test)
test_the_row_helpers_give_what_the_pixel_helpers_give_for_every_depth :: proc(t: ^testing.T) {
    width :: 5
    storage: [width * 4 * 4]u8 = {}                                           // room for the largest pixel row: 5 pixels of 4 float channels is 80 bytes
    other: [width * 4 * 4]u8 = {}
    for components in ([]OfxImageComponents{.RGBA, .RGB}) {
        for depth in ([]OfxImageDepth{.Byte, .Short, .Float, .Half}) {
            channels: int = 4 if components == .RGBA else 3
            size: int = 1 if depth == .Byte else 2 if depth == .Short || depth == .Half else 4
            image: OfxImage = {data = raw_data(storage[:]), row_bytes = c.int(width * channels * size), depth = depth, components = components}
            copy_image: OfxImage = {data = raw_data(other[:]), row_bytes = image.row_bytes, depth = depth, components = components}
            for i in 0 ..< width * channels { OfxImageSet(image, c.int(i / channels), 0, i % channels, f32(i) / f32(width * channels)) }
            r, g, b: [width]f32
            OfxImageReadRow(image, 0, 0, width, r[:], g[:], b[:])
            for x in 0 ..< width {
                testing.expectf(t, r[x] == OfxImageGet(image, c.int(x), 0, 0) && g[x] == OfxImageGet(image, c.int(x), 0, 1) && b[x] == OfxImageGet(image, c.int(x), 0, 2), "%v %v: pixel %d read as the pixel helper does", components, depth, x)
            }
            OfxImageWriteRow(copy_image, 0, 0, width, r[:], g[:], b[:])
            OfxImageCopyAlphaRow(copy_image, image, 0, 0, width)
            for x in 0 ..< width {
                for k in 0 ..< 4 { testing.expectf(t, OfxImageGet(copy_image, c.int(x), 0, k) == OfxImageGet(image, c.int(x), 0, k), "%v %v: channel %d of pixel %d copied", components, depth, k, x) }
            }
        }
    }
}

@(test)
test_band_run_gives_every_part_once_with_or_without_threads :: proc(t: ^testing.T) {
    OfxMockThreadsStats().cpus = 4
    mock_suite: ^OfxMultiThreadSuiteV1 = cast(^OfxMultiThreadSuiteV1)mockThreadsFetch(OFX_MULTI_THREAD_SUITE)
    testing.expect_value(t, OfxCpus(mock_suite), 4)
    testing.expect_value(t, OfxCpus(nil), 1)
    seen: [8]int
    mark :: proc(part, parts: int, arg: rawptr) {
        counts: ^[8]int = cast(^[8]int)arg
        counts[part] += 1 + parts * 0
    }
    OfxBandRun(mock_suite, 8, mark, &seen)
    testing.expect_value(t, seen, [8]int{1, 1, 1, 1, 1, 1, 1, 1})
    seen = {}
    OfxBandRun(nil, 5, mark, &seen)                                          // no suite: the same parts on this thread
    testing.expect_value(t, seen, [8]int{1, 1, 1, 1, 1, 0, 0, 0})
    seen = {}
    OfxBandRun(mock_suite, 0, mark, &seen)                        // never fewer than one part
    testing.expect_value(t, seen, [8]int{1, 0, 0, 0, 0, 0, 0, 0})
}
