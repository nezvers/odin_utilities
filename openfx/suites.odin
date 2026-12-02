// Helpers for the plug-in side of OpenFX: fetching suites and reading and writing properties with Odin types.
// They are thin: every one is one call through the suite struct, with the status passed on. Not part of the C headers.
package openfx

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

// An image of a clip as a plug-in reads it: the buffer, where its first pixel is, the bytes of a row and whether the pixels are floats.
// The origin of the bounds is the first pixel of the buffer. Release it with OfxImageRelease, in the reverse order of getting.
OfxImage :: struct {
    props:     OfxPropertySetHandle,
    data:      [^]u8,
    x1, y1:    c.int,
    row_bytes: c.int,
    float:     bool,           // the depth is OFX_BIT_DEPTH_FLOAT, else it is bytes (other depths are not read)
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
    image.float = depth == OFX_BIT_DEPTH_FLOAT
    if image.data == nil { status = OFX_STAT_FAILED }
    return
}

OfxImageRelease :: proc "contextless" (effects: ^OfxImageEffectSuiteV1, image: OfxImage) -> OfxStatus {
    return effects.clipReleaseImage(image.props)
}

// The first byte of the RGBA pixel at x, y (4 bytes or four floats); cast it to [^]f32 for float images.
OfxImagePixel :: proc "contextless" (image: OfxImage, x, y: c.int) -> [^]u8 {
    pixel_size: int = 16 if image.float else 4
    return image.data[int(y - image.y1) * int(image.row_bytes) + int(x - image.x1) * pixel_size:]
}

// ---- tests: a host written in Odin (property sets in a fixed table) and a plug-in that describes itself to it.

@(private="file") TEST_PROP_MAX :: 8

@(private="file")
TestProp :: struct {
    name: cstring,
    text: cstring,
    number: c.int,
    used: bool,
}

@(private="file")
TestSet :: struct { props: [TEST_PROP_MAX]TestProp }

@(private="file")
testFind :: proc "contextless" (set: ^TestSet, name: cstring, create: bool) -> ^TestProp {
    for &p in set.props {
        if p.used && p.name == name { return &p }
    }
    if !create { return nil }
    for &p in set.props {
        if !p.used { p = {name = name, used = true}; return &p }
    }
    return nil
}

@(private="file")
testSetString :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: cstring) -> OfxStatus {
    p: ^TestProp = testFind(cast(^TestSet)properties, property, true)
    if p == nil { return OFX_STAT_ERR_MEMORY }
    p.text = value
    return OFX_STAT_OK
}

@(private="file")
testSetInt :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: c.int) -> OfxStatus {
    p: ^TestProp = testFind(cast(^TestSet)properties, property, true)
    if p == nil { return OFX_STAT_ERR_MEMORY }
    p.number = value
    return OFX_STAT_OK
}

@(private="file")
testGetString :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^cstring) -> OfxStatus {
    p: ^TestProp = testFind(cast(^TestSet)properties, property, false)
    if p == nil { return OFX_STAT_ERR_UNKNOWN }
    value^ = p.text
    return OFX_STAT_OK
}

@(private="file")
testGetInt :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^c.int) -> OfxStatus {
    p: ^TestProp = testFind(cast(^TestSet)properties, property, false)
    if p == nil { return OFX_STAT_ERR_UNKNOWN }
    value^ = p.number
    return OFX_STAT_OK
}

@(private="file") test_properties: OfxPropertySuiteV1 = {
    propSetString = testSetString, propSetInt = testSetInt,
    propGetString = testGetString, propGetInt = testGetInt,
}

@(private="file")
testFetch :: proc "c" (host: OfxPropertySetHandle, suiteName: cstring, suiteVersion: c.int) -> rawptr {
    if suiteName == OFX_PROPERTY_SUITE && suiteVersion == 1 { return &test_properties }
    return nil
}

@(private="file") test_host_set: TestSet
@(private="file") test_host: OfxHost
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
    test_host_set = {}
    test_fetched = nil
    test_host = {host = cast(OfxPropertySetHandle)&test_host_set, fetchSuite = testFetch}

    testing.expect_value(t, test_plugin.apiVersion, 1)
    test_plugin.setHost(&test_host)
    testing.expect(t, OfxFetchSuite(&test_host, OfxPropertySuiteV1, OFX_MEMORY_SUITE, 1) == nil)
    testing.expect(t, OfxFetchSuite(&test_host, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 2) == nil)

    status: OfxStatus = test_plugin.mainEntry(OFX_ACTION_DESCRIBE, &test_host_set, nil, nil)
    testing.expect_value(t, status, OFX_STAT_OK)

    props: ^OfxPropertySuiteV1 = OfxFetchSuite(&test_host, OfxPropertySuiteV1, OFX_PROPERTY_SUITE, 1)
    handle: OfxPropertySetHandle = cast(OfxPropertySetHandle)&test_host_set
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
