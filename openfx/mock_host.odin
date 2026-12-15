// A small host in Odin for testing plug-ins without a real host: property sets in fixed storage, the property suite and the
// parts of the image effect suite that describing an effect uses (its property set, clips). Not part of the OpenFX headers.
// The mock keeps pointers to the strings it is given (a string of a plug-in binary stays valid while the binary is loaded).
// Not thread safe, and it has no parameter suite: a call to a suite it does not have is answered with nil by fetchSuite.
package openfx

import "core:c"

OFX_MOCK_PROPS  :: 24      // properties of one set
OFX_MOCK_VALUES :: 8       // values of one property
OFX_MOCK_SETS   :: 240     // property sets: the host, the effect, and one per defined clip or parameter (the ntsc plug-in has 207 parameters and 16 groups)
OFX_MOCK_PARAMS :: 240
OFX_MOCK_KEYS   :: 8       // keyframes of one parameter
OFX_MOCK_IMAGES :: 16

OfxMockKind :: enum { None, String, Int, Double, Pointer }

OfxMockProp :: struct {
    name:     cstring,
    kind:     OfxMockKind,
    count:    int,
    using values: struct #raw_union {      // a property has one kind: the values share the space (the mock holds many sets)
        strings:  [OFX_MOCK_VALUES]cstring,
        ints:     [OFX_MOCK_VALUES]c.int,
        doubles:  [OFX_MOCK_VALUES]c.double,
        pointers: [OFX_MOCK_VALUES]rawptr,
    },
}

OfxMockSet :: struct {
    props: [OFX_MOCK_PROPS]OfxMockProp,
    used:  int,
    name:  cstring,                 // the name of a clip, for the sets made by clipDefine
    owner: ^OfxMockHost,            // the mock the set belongs to, so a handle leads back to it
    released: bool,                 // an image set given back while a later one was still out
}

OfxMockHost :: struct {
    host: OfxHost,                  // what a plug-in gets in setHost
    sets: [OFX_MOCK_SETS]OfxMockSet,
    sets_used: int,
    params: [OFX_MOCK_PARAMS]OfxMockParam,     // see mock_params.odin
    params_used: int,
    images: [OFX_MOCK_IMAGES]OfxMockClipImage, // see mock_images.odin
    images_used: int,
    time: c.double,                 // the time of the effect: what paramGetValue (without a time) answers
    overlay_entry: OfxPluginEntryPoint,        // the overlay interact of the plug-in, see mock_interact.odin
    overlay: ^OfxMockSet,           // its instance (a set that is the interact handle)
    redraws: int,                   // how often the plug-in asked for a redraw
    draws: [OFX_MOCK_DRAWS]OfxMockDraw,        // what the last draw action drew
    draw_count: int,
    draw_colour: OfxRGBAColourF,
    draw_width: f32,
    message: [OFX_MOCK_MESSAGE]u8,  // the last message, see mock_messages.odin
    message_len: int,
    message_type: cstring,
    messages: int,
    progress_label: cstring,
    progress: f64,
    progress_active: bool,
    progress_updates: int,
    progress_ends: int,
    cancel: bool,                   // the user "cancels": progressUpdate answers reply no
    timeline_first, timeline_last: c.double,   // the bounds of the timeline suite, see mock_timeline.odin
    goto_count: int,                // how often a plug-in moved the timeline
    vararg_calls: int,              // calls of the vararg procs (parameter values, message) that reached the mock: proves a platform path (mock_va.odin) is used
}

// The effect handle that describe actions are given is the set of the effect: sets[1].
@(private="file") mock_properties: OfxPropertySuiteV1
@(private="file") mock_image_effect: OfxImageEffectSuiteV1
@(private="file") mock_ready: bool

// Prepare the mock: set 0 holds the host properties, set 1 is the effect. Call again to start over.
OfxMockHostInit :: proc(mock: ^OfxMockHost, name: cstring = "OdinMockHost") {
    mockSuitesInit()
    mock^ = {}
    mock.sets_used = 2
    mock.timeline_last = 10
    mock.sets[0].owner = mock
    mock.sets[1].owner = mock
    mock.host = {host = OfxPropertySetHandle(&mock.sets[0]), fetchSuite = mockFetchSuite}
    OfxMockSetString(&mock.sets[0], OFX_PROP_NAME, name)
    OfxMockSetString(&mock.sets[0], OFX_PROP_LABEL, name)
}

// The handle that stands for the effect in the actions (OfxImageEffectHandle), set 1.
OfxMockEffectHandle :: proc(mock: ^OfxMockHost) -> OfxImageEffectHandle {
    return OfxImageEffectHandle(&mock.sets[1])
}

OfxMockSetHandle :: proc(set: ^OfxMockSet) -> OfxPropertySetHandle {
    return OfxPropertySetHandle(set)
}

// Find a property of a set, or nil.
OfxMockFind :: proc "contextless" (set: ^OfxMockSet, name: cstring) -> ^OfxMockProp {
    for i in 0 ..< set.used {
        if set.props[i].name == name { return &set.props[i] }
    }
    return nil
}

// Find the set that clipDefine made for a clip name, or nil.
OfxMockClip :: proc "contextless" (mock: ^OfxMockHost, name: cstring) -> ^OfxMockSet {
    for i in 2 ..< mock.sets_used {
        if mock.sets[i].name == name { return &mock.sets[i] }
    }
    return nil
}

// Set value 0 of a string property (what a test uses to prepare the arguments of an action).
OfxMockSetString :: proc(set: ^OfxMockSet, name: cstring, value: cstring) {
    _ = mockSetString(OfxPropertySetHandle(set), name, 0, value)
}

// Value of a string property at an index, "" when it is not there.
OfxMockGetString :: proc(set: ^OfxMockSet, name: cstring, index: int = 0) -> string {
    prop: ^OfxMockProp = OfxMockFind(set, name)
    if prop == nil || prop.kind != .String || index >= prop.count { return "" }
    return string(prop.strings[index])
}

OfxMockGetDouble :: proc(set: ^OfxMockSet, name: cstring, index: int = 0) -> (value: c.double, ok: bool) {
    prop: ^OfxMockProp = OfxMockFind(set, name)
    if prop == nil || prop.kind != .Double || index >= prop.count { return 0, false }
    return prop.doubles[index], true
}

OfxMockGetInt :: proc(set: ^OfxMockSet, name: cstring, index: int = 0) -> (value: c.int, ok: bool) {
    prop: ^OfxMockProp = OfxMockFind(set, name)
    if prop == nil || prop.kind != .Int || index >= prop.count { return 0, false }
    return prop.ints[index], true
}

@(private="file")
mockSuitesInit :: proc() {
    if mock_ready { return }
    mock_properties = {
        propSetPointer = mockSetPointer, propSetString = mockSetString, propSetDouble = mockSetDouble, propSetInt = mockSetInt,
        propSetPointerN = mockSetPointerN, propSetStringN = mockSetStringN, propSetDoubleN = mockSetDoubleN, propSetIntN = mockSetIntN,
        propGetPointer = mockGetPointer, propGetString = mockGetString, propGetDouble = mockGetDouble, propGetInt = mockGetInt,
        propGetPointerN = mockGetPointerN, propGetStringN = mockGetStringN, propGetDoubleN = mockGetDoubleN, propGetIntN = mockGetIntN,
        propReset = mockReset, propGetDimension = mockDimension,
    }
    mock_image_effect = {
        getPropertySet = mockEffectPropertySet,
        getParamSet = mockEffectParamSet,
        clipGetHandle = mockClipGetHandle,
        clipGetImage = mockClipGetImage,
        clipReleaseImage = mockClipReleaseImage,
        abort = mockAbort,
        clipDefine = mockClipDefine,
        clipGetPropertySet = mockClipPropertySet,
    }
    // Assigned apart from the literal: a literal of casted procs crashed once (see mock_params.odin).
    mock_image_effect.clipGetRegionOfDefinition = mockClipRegionOfDefinition
    mock_ready = true
}

@(private="file")
mockFetchSuite :: proc "c" (host: OfxPropertySetHandle, suiteName: cstring, suiteVersion: c.int) -> rawptr {
    if suiteVersion != 1 { return nil }
    if suiteName == OFX_PROPERTY_SUITE { return &mock_properties }
    if suiteName == OFX_IMAGE_EFFECT_SUITE { return &mock_image_effect }
    if suiteName == OFX_PARAMETER_SUITE { return mockParameterSuite() }
    if suiteName == OFX_PARAMETRIC_PARAMETER_SUITE { return mockParametricSuite() }
    if suiteName == OFX_INTERACT_SUITE || suiteName == OFX_DRAW_SUITE { return mockOverlayFetch(suiteName) }
    if suiteName == OFX_MESSAGE_SUITE || suiteName == OFX_PROGRESS_SUITE { return mockMessageFetch(suiteName) }
    if suiteName == OFX_TIME_LINE_SUITE || suiteName == OFX_DIALOG_SUITE { return mockTimelineFetch(suiteName) }
    if suiteName == OFX_MULTI_THREAD_SUITE || suiteName == OFX_MEMORY_SUITE { return mockThreadsFetch(suiteName) }
    return nil
}

// The slot of a property for writing: kept if it has the same kind, else started again.
@(private="file")
mockSlot :: proc "contextless" (handle: OfxPropertySetHandle, name: cstring, kind: OfxMockKind, index: int) -> ^OfxMockProp {
    set: ^OfxMockSet = cast(^OfxMockSet)handle
    if set == nil || index < 0 || index >= OFX_MOCK_VALUES { return nil }
    prop: ^OfxMockProp = OfxMockFind(set, name)
    if prop == nil {
        if set.used >= OFX_MOCK_PROPS { return nil }
        prop = &set.props[set.used]
        set.used += 1
        prop^ = {name = name}
    }
    if prop.kind != kind { prop^ = {name = name, kind = kind} }
    if index >= prop.count { prop.count = index + 1 }
    return prop
}

// The property for reading: its kind has to match and the index has to be inside.
@(private="file")
mockRead :: proc "contextless" (handle: OfxPropertySetHandle, name: cstring, kind: OfxMockKind, index: c.int) -> (^OfxMockProp, OfxStatus) {
    set: ^OfxMockSet = cast(^OfxMockSet)handle
    if set == nil { return nil, OFX_STAT_ERR_BAD_HANDLE }
    prop: ^OfxMockProp = OfxMockFind(set, name)
    if prop == nil { return nil, OFX_STAT_ERR_UNKNOWN }
    if prop.kind != kind { return nil, OFX_STAT_ERR_BAD_HANDLE }
    if index < 0 || int(index) >= prop.count { return nil, OFX_STAT_ERR_BAD_INDEX }
    return prop, OFX_STAT_OK
}

@(private="package")
mockSetString :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: cstring) -> OfxStatus {
    prop: ^OfxMockProp = mockSlot(properties, property, .String, int(index))
    if prop == nil { return OFX_STAT_ERR_BAD_INDEX }
    prop.strings[index] = value
    return OFX_STAT_OK
}

@(private="package")
mockSetInt :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: c.int) -> OfxStatus {
    prop: ^OfxMockProp = mockSlot(properties, property, .Int, int(index))
    if prop == nil { return OFX_STAT_ERR_BAD_INDEX }
    prop.ints[index] = value
    return OFX_STAT_OK
}

@(private="package")
mockSetDouble :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: c.double) -> OfxStatus {
    prop: ^OfxMockProp = mockSlot(properties, property, .Double, int(index))
    if prop == nil { return OFX_STAT_ERR_BAD_INDEX }
    prop.doubles[index] = value
    return OFX_STAT_OK
}

@(private="package")
mockSetPointer :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: rawptr) -> OfxStatus {
    prop: ^OfxMockProp = mockSlot(properties, property, .Pointer, int(index))
    if prop == nil { return OFX_STAT_ERR_BAD_INDEX }
    prop.pointers[index] = value
    return OFX_STAT_OK
}

@(private="file")
mockSetStringN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]cstring) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockSetString(properties, property, i, value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockSetIntN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.int) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockSetInt(properties, property, i, value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockSetDoubleN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.double) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockSetDouble(properties, property, i, value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockSetPointerN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]rawptr) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockSetPointer(properties, property, i, value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockGetString :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^cstring) -> OfxStatus {
    prop, status := mockRead(properties, property, .String, index)
    if status == OFX_STAT_OK { value^ = prop.strings[index] }
    return status
}

@(private="file")
mockGetInt :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^c.int) -> OfxStatus {
    prop, status := mockRead(properties, property, .Int, index)
    if status == OFX_STAT_OK { value^ = prop.ints[index] }
    return status
}

@(private="file")
mockGetDouble :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^c.double) -> OfxStatus {
    prop, status := mockRead(properties, property, .Double, index)
    if status == OFX_STAT_OK { value^ = prop.doubles[index] }
    return status
}

@(private="file")
mockGetPointer :: proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^rawptr) -> OfxStatus {
    prop, status := mockRead(properties, property, .Pointer, index)
    if status == OFX_STAT_OK { value^ = prop.pointers[index] }
    return status
}

@(private="file")
mockGetStringN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]cstring) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockGetString(properties, property, i, &value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockGetIntN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.int) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockGetInt(properties, property, i, &value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockGetDoubleN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.double) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockGetDouble(properties, property, i, &value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockGetPointerN :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]rawptr) -> OfxStatus {
    for i in 0 ..< count {
        status: OfxStatus = mockGetPointer(properties, property, i, &value[i])
        if status != OFX_STAT_OK { return status }
    }
    return OFX_STAT_OK
}

@(private="file")
mockReset :: proc "c" (properties: OfxPropertySetHandle, property: cstring) -> OfxStatus {
    set: ^OfxMockSet = cast(^OfxMockSet)properties
    if set == nil { return OFX_STAT_ERR_BAD_HANDLE }
    prop: ^OfxMockProp = OfxMockFind(set, property)
    if prop == nil { return OFX_STAT_ERR_UNKNOWN }
    prop^ = {name = property}
    return OFX_STAT_OK
}

@(private="file")
mockDimension :: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: ^c.int) -> OfxStatus {
    set: ^OfxMockSet = cast(^OfxMockSet)properties
    if set == nil { return OFX_STAT_ERR_BAD_HANDLE }
    prop: ^OfxMockProp = OfxMockFind(set, property)
    count^ = c.int(prop.count) if prop != nil else 0
    return OFX_STAT_OK
}

@(private="file")
mockEffectPropertySet :: proc "c" (imageEffect: OfxImageEffectHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus {
    if imageEffect == nil { return OFX_STAT_ERR_BAD_HANDLE }
    propHandle^ = OfxPropertySetHandle(imageEffect)
    return OFX_STAT_OK
}

// A clip is a new set of the mock that the effect owns; the set is found again by the name of the clip.
@(private="file")
mockClipDefine :: proc "c" (imageEffect: OfxImageEffectHandle, name: cstring, propertySet: ^OfxPropertySetHandle) -> OfxStatus {
    mock: ^OfxMockHost = mockOfEffect(imageEffect)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if mock.sets_used >= OFX_MOCK_SETS { return OFX_STAT_ERR_MEMORY }
    set: ^OfxMockSet = mockNewSet(mock, name)
    propertySet^ = OfxPropertySetHandle(set)
    return OFX_STAT_OK
}

@(private="file")
mockClipPropertySet :: proc "c" (clip: OfxImageClipHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus {
    if clip == nil { return OFX_STAT_ERR_BAD_HANDLE }
    propHandle^ = OfxPropertySetHandle(clip)
    return OFX_STAT_OK
}

// The mock of an effect handle (the set of the effect).
mockOfEffect :: proc "contextless" (effect: OfxImageEffectHandle) -> ^OfxMockHost {
    if effect == nil { return nil }
    return (cast(^OfxMockSet)effect).owner
}

// Take the next free set of the mock (the caller checked there is one), empty, with the owner and a name.
mockNewSet :: proc "contextless" (mock: ^OfxMockHost, name: cstring = nil) -> ^OfxMockSet {
    set: ^OfxMockSet = &mock.sets[mock.sets_used]
    mock.sets_used += 1
    set^ = {name = name, owner = mock}
    return set
}

@(private="file")
mockEffectParamSet :: proc "c" (imageEffect: OfxImageEffectHandle, paramSet: ^OfxParamSetHandle) -> OfxStatus {
    mock: ^OfxMockHost = mockOfEffect(imageEffect)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    paramSet^ = OfxParamSetHandle(mock)
    return OFX_STAT_OK
}
