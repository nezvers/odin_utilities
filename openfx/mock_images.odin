// Images for the mock host (mock_host.odin): a test gives each clip a pixel buffer, a plug-in gets it through clipGetImage
// with the properties of the standard (data, bounds, row bytes, depth, components) and releases it again.
package openfx

import "core:c"
import "core:testing"

OfxMockClipImage :: struct {
    clip:       ^OfxMockSet,
    data:       rawptr,
    bounds:     OfxRectI,
    row_bytes:  c.int,
    depth:      cstring,        // OFX_BIT_DEPTH_...
    components: cstring,        // OFX_IMAGE_COMPONENT_...
    pixel_aspect: c.double,     // 0 is a square pixel (1)
    timed:      bool,           // the image of one time only (OfxMockSetClipImageAt); else it answers every time
    time:       c.double,
}

// Give a clip (defined by the plug-in) a buffer of width x height pixels. The caller keeps the memory. Returns false for an unknown clip.
OfxMockSetClipImage :: proc(mock: ^OfxMockHost, clip: cstring, data: rawptr, width, height: int, row_bytes: int, depth: cstring, components: cstring = OFX_IMAGE_COMPONENT_RGBA) -> bool {
    set: ^OfxMockSet = OfxMockClip(mock, clip)
    if set == nil || mock.images_used >= OFX_MOCK_IMAGES { return false }
    mock.images[mock.images_used] = {
        clip = set, data = data, bounds = {0, 0, c.int(width), c.int(height)}, row_bytes = c.int(row_bytes), depth = depth, components = components,
    }
    mock.images_used += 1
    return true
}

// The image of a clip at one time: a clip may have one for every frame (a plug-in that reads the frames around the one it renders). A time without an image gets the one that answers every time.
OfxMockSetClipImageAt :: proc(mock: ^OfxMockHost, clip: cstring, time: f64, data: rawptr, width, height: int, row_bytes: int, depth: cstring, components: cstring = OFX_IMAGE_COMPONENT_RGBA) -> bool {
    if !OfxMockSetClipImage(mock, clip, data, width, height, row_bytes, depth, components) { return false }
    mock.images[mock.images_used - 1].timed, mock.images[mock.images_used - 1].time = true, time
    return true
}

// The pixel aspect ratio (width / height of a pixel) the host reports for the image of a clip; call it after OfxMockSetClipImage.
OfxMockSetClipPixelAspect :: proc(mock: ^OfxMockHost, clip: cstring, aspect: f64) -> bool {
    set: ^OfxMockSet = OfxMockClip(mock, clip)
    for i in 0 ..< mock.images_used {
        if mock.images[i].clip == set { mock.images[i].pixel_aspect = c.double(aspect); return true }
    }
    return false
}

// Set one value of an int or double property (arguments of an action such as the render window).
OfxMockSetInt :: proc(set: ^OfxMockSet, name: cstring, value: c.int, index: int = 0) {
    _ = mockSetInt(OfxPropertySetHandle(set), name, c.int(index), value)
}

OfxMockSetDouble :: proc(set: ^OfxMockSet, name: cstring, value: c.double, index: int = 0) {
    _ = mockSetDouble(OfxPropertySetHandle(set), name, c.int(index), value)
}

// A clip handle is its property set, as for clipDefine.
@(private="package")
mockClipGetHandle :: proc "c" (imageEffect: OfxImageEffectHandle, name: cstring, clip: ^OfxImageClipHandle, propertySet: ^OfxPropertySetHandle) -> OfxStatus {
    mock: ^OfxMockHost = mockOfEffect(imageEffect)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    set: ^OfxMockSet = OfxMockClip(mock, name)
    if set == nil { return OFX_STAT_ERR_UNKNOWN }
    clip^ = OfxImageClipHandle(set)
    if propertySet != nil { propertySet^ = OfxPropertySetHandle(set) }
    return OFX_STAT_OK
}

// The region of definition of a clip: the bounds of the image the test gave it (the mock has no time varying images).
mockClipRegionOfDefinition :: proc "c" (clip: OfxImageClipHandle, time: OfxTime, bounds: ^OfxRectD) -> OfxStatus {
    set: ^OfxMockSet = cast(^OfxMockSet)clip
    if set == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock: ^OfxMockHost = set.owner
    for i in 0 ..< mock.images_used {
        image: ^OfxMockClipImage = &mock.images[i]
        if image.clip != set { continue }
        bounds^ = {f64(image.bounds.x1), f64(image.bounds.y1), f64(image.bounds.x2), f64(image.bounds.y2)}
        return OFX_STAT_OK
    }
    return OFX_STAT_FAILED
}

// The image is a new property set, taken from the end of the sets of the mock and given back by clipReleaseImage. A host takes releases in any order: a set below the end is marked and
// goes when everything above it has gone (releasing in another order used to lose the set for good, and after some renders no image could be had).
@(private="package")
mockClipGetImage :: proc "c" (clip: OfxImageClipHandle, time: OfxTime, region: ^OfxRectD, imageHandle: ^OfxPropertySetHandle) -> OfxStatus {
    set: ^OfxMockSet = cast(^OfxMockSet)clip
    if set == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock: ^OfxMockHost = set.owner
    found: int = -1
    for i in 0 ..< mock.images_used {
        if mock.images[i].clip != set { continue }
        if mock.images[i].timed && abs(mock.images[i].time - time) < 1e-6 { found = i; break }
        if !mock.images[i].timed && found < 0 { found = i }
    }
    if found >= 0 {
        image: ^OfxMockClipImage = &mock.images[found]
        if mock.sets_used >= OFX_MOCK_SETS { return OFX_STAT_ERR_MEMORY }
        props: ^OfxMockSet = mockNewSet(mock)
        handle: OfxPropertySetHandle = OfxPropertySetHandle(props)
        _ = mockSetPointer(handle, OFX_IMAGE_PROP_DATA, 0, image.data)
        bounds: [4]c.int = {image.bounds.x1, image.bounds.y1, image.bounds.x2, image.bounds.y2}
        for v, k in bounds { _ = mockSetInt(handle, OFX_IMAGE_PROP_BOUNDS, c.int(k), v) }
        _ = mockSetInt(handle, OFX_IMAGE_PROP_ROW_BYTES, 0, image.row_bytes)
        _ = mockSetString(handle, OFX_IMAGE_EFFECT_PROP_PIXEL_DEPTH, 0, image.depth)
        _ = mockSetString(handle, OFX_IMAGE_EFFECT_PROP_COMPONENTS, 0, image.components)
        _ = mockSetDouble(handle, OFX_IMAGE_PROP_PIXEL_ASPECT_RATIO, 0, image.pixel_aspect if image.pixel_aspect > 0 else 1)
        imageHandle^ = handle
        return OFX_STAT_OK
    }
    return OFX_STAT_FAILED     // a clip without an image: the plug-in has to cope (the host says there is nothing to read)
}

@(private="package")
mockClipReleaseImage :: proc "c" (imageHandle: OfxPropertySetHandle) -> OfxStatus {
    props: ^OfxMockSet = cast(^OfxMockSet)imageHandle
    if props == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock: ^OfxMockHost = props.owner
    props.released = true
    for mock.sets_used > 0 && mock.sets[mock.sets_used - 1].released { mock.sets_used -= 1 }
    return OFX_STAT_OK
}

@(private="package")
mockAbort :: proc "c" (imageEffect: OfxImageEffectHandle) -> c.int {
    return 0
}

@(test)
test_images_released_in_any_order_are_all_given_back :: proc(t: ^testing.T) {
    mock: ^OfxMockHost = new(OfxMockHost)
    defer free(mock)
    OfxMockHostInit(mock)
    first: int = mock.sets_used
    held: [3]^OfxMockSet
    for round in 0 ..< 100 {
        for &set in held { set = mockNewSet(mock) }
        order: [3]int = {round % 3, (round + 1) % 3, (round + 2) % 3}
        for k in order { _ = mockClipReleaseImage(OfxPropertySetHandle(held[k])) }
        testing.expect_value(t, mock.sets_used, first)
    }
}

