// The parameter suite of the mock host (mock_host.odin): define, find, read and write the values of parameters.
//
// The value procs of the standard are C varargs, which Odin cannot implement. On Windows x64 and on System V (Linux) they are written
// here as procs with fixed arguments and used as the vararg type: the arguments of a vararg call sit in the same registers as the
// arguments of a fixed call (a double of a vararg call is also copied to the integer register on Windows). On macOS arm64 vararg
// arguments go on the stack: assembly shims pass the address of that stack to the `mockVa...` procs of mock_va.odin, which call into
// the same code below. Other platforms have no parameter suite in the mock (fetchSuite answers nil).
package openfx

import "core:c"

OfxMockParam :: struct {
    name:     cstring,
    type:     cstring,              // OFX_PARAM_TYPE_...
    set:      ^OfxMockSet,          // the property set of the parameter: the plug-in puts the default there
    assigned: bool,                 // a value was written: it wins over the default
    ints:     [4]c.int,
    doubles:  [4]c.double,
    text:     cstring,
    owner:    ^OfxMockHost,         // for the time of the effect
    keys:     [OFX_MOCK_KEYS]OfxMockKey,   // keyframes sorted by time; with any, the value depends on the time
    key_count: int,
    curves:   OfxMockCurves,        // the control points of a parametric parameter, see mock_curves.odin
}

OfxMockKey :: struct {
    time:    c.double,
    ints:    [4]c.int,
    doubles: [4]c.double,
    text:    cstring,
}

@(private="file") MockParamClass :: enum { None, Int, Double, Text }

@(private="file") mock_parameter: OfxParameterSuiteV1
@(private="file") mock_parameter_ready: bool

// The suite, or nil where the mock cannot make one.
mockParameterSuite :: proc "contextless" () -> ^OfxParameterSuiteV1 {
    when !MOCK_VA { return nil }
    if !mock_parameter_ready {
        // Field by field: as one struct literal of this many casted procs the first call through the suite crashed (compiler, 2026-12-02).
        mock_parameter.paramDefine = mockParamDefine
        mock_parameter.paramGetHandle = mockParamGetHandle
        mock_parameter.paramSetGetPropertySet = mockParamSetPropertySet
        mock_parameter.paramGetPropertySet = mockParamPropertySet
        when MOCK_VA_STACK {
            mock_parameter.paramGetValue = cast(type_of(mock_parameter.paramGetValue))mockVaShimParamGet
            mock_parameter.paramGetValueAtTime = cast(type_of(mock_parameter.paramGetValueAtTime))mockVaShimParamGetAtTime
            mock_parameter.paramSetValue = cast(type_of(mock_parameter.paramSetValue))mockVaShimParamSet
            mock_parameter.paramGetDerivative = cast(type_of(mock_parameter.paramGetDerivative))mockVaShimParamDerivative
            mock_parameter.paramGetIntegral = cast(type_of(mock_parameter.paramGetIntegral))mockVaShimParamIntegral
            mock_parameter.paramSetValueAtTime = cast(type_of(mock_parameter.paramSetValueAtTime))mockVaShimParamSetAtTime
        } else {
            mock_parameter.paramGetValue = cast(type_of(mock_parameter.paramGetValue))mockParamGet
            mock_parameter.paramGetValueAtTime = cast(type_of(mock_parameter.paramGetValueAtTime))mockParamGetAtTime
            mock_parameter.paramSetValue = cast(type_of(mock_parameter.paramSetValue))mockParamSet
            mock_parameter.paramGetDerivative = cast(type_of(mock_parameter.paramGetDerivative))mockParamDerivative
            mock_parameter.paramGetIntegral = cast(type_of(mock_parameter.paramGetIntegral))mockParamIntegral
            mock_parameter.paramSetValueAtTime = cast(type_of(mock_parameter.paramSetValueAtTime))mockParamSetAtTime
        }
        mock_parameter.paramGetNumKeys = mockParamNumKeys
        mock_parameter.paramGetKeyTime = mockParamKeyTime
        mock_parameter.paramGetKeyIndex = mockParamKeyIndex
        mock_parameter.paramDeleteKey = mockParamDeleteKey
        mock_parameter.paramDeleteAllKeys = mockParamDeleteAllKeys
        mock_parameter.paramCopy = mockParamCopy
        mock_parameter.paramEditBegin = mockParamEditBegin
        mock_parameter.paramEditEnd = mockParamEditEnd
        mock_parameter_ready = true
    }
    return &mock_parameter
}

@(private="file")
mockParamEditEnd :: proc "c" (paramSet: OfxParamSetHandle) -> OfxStatus {
    return OFX_STAT_OK
}

@(private="file")
mockParamEditBegin :: proc "c" (paramSet: OfxParamSetHandle, name: cstring) -> OfxStatus {
    return OFX_STAT_OK
}

// How many values a parameter type holds, and of which kind.
@(private="file")
mockParamShape :: proc "contextless" (type: cstring) -> (class: MockParamClass, dimension: int) {
    switch type {
    case OFX_PARAM_TYPE_INTEGER, OFX_PARAM_TYPE_BOOLEAN, OFX_PARAM_TYPE_CHOICE: return .Int, 1
    case OFX_PARAM_TYPE_INTEGER2D: return .Int, 2
    case OFX_PARAM_TYPE_INTEGER3D: return .Int, 3
    case OFX_PARAM_TYPE_DOUBLE:     return .Double, 1
    case OFX_PARAM_TYPE_DOUBLE2D:  return .Double, 2
    case OFX_PARAM_TYPE_DOUBLE3D, OFX_PARAM_TYPE_RGB: return .Double, 3
    case OFX_PARAM_TYPE_RGBA:       return .Double, 4
    case OFX_PARAM_TYPE_STRING:     return .Text, 1
    }
    return .None, 0
}

@(private="file")
mockParamDefine :: proc "c" (paramSet: OfxParamSetHandle, paramType: cstring, name: cstring, propertySet: ^OfxPropertySetHandle) -> OfxStatus {
    mock: ^OfxMockHost = cast(^OfxMockHost)paramSet
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if class, _ := mockParamShape(paramType); class == .None && paramType != OFX_PARAM_TYPE_PARAMETRIC && paramType != OFX_PARAM_TYPE_GROUP { return OFX_STAT_ERR_UNSUPPORTED }
    if mock.params_used >= OFX_MOCK_PARAMS || mock.sets_used >= OFX_MOCK_SETS { return OFX_STAT_ERR_MEMORY }
    set: ^OfxMockSet = mockNewSet(mock, name)
    param: ^OfxMockParam = &mock.params[mock.params_used]
    mock.params_used += 1
    param^ = {name = name, type = paramType, set = set, owner = mock}
    propertySet^ = OfxPropertySetHandle(set)
    return OFX_STAT_OK
}

// Find a parameter by name, or nil.
OfxMockParamFind :: proc "contextless" (mock: ^OfxMockHost, name: cstring) -> ^OfxMockParam {
    for i in 0 ..< mock.params_used {
        if mock.params[i].name == name { return &mock.params[i] }
    }
    return nil
}

@(private="file")
mockParamGetHandle :: proc "c" (paramSet: OfxParamSetHandle, name: cstring, param: ^OfxParamHandle, propertySet: ^OfxPropertySetHandle) -> OfxStatus {
    mock: ^OfxMockHost = cast(^OfxMockHost)paramSet
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    found: ^OfxMockParam = OfxMockParamFind(mock, name)
    if found == nil { return OFX_STAT_ERR_UNKNOWN }
    param^ = OfxParamHandle(found)
    if propertySet != nil { propertySet^ = OfxPropertySetHandle(found.set) }
    return OFX_STAT_OK
}

@(private="file")
mockParamSetPropertySet :: proc "c" (paramSet: OfxParamSetHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus {
    propHandle^ = OfxPropertySetHandle(&(cast(^OfxMockHost)paramSet).sets[1])
    return OFX_STAT_OK
}

@(private="file")
mockParamPropertySet :: proc "c" (param: OfxParamHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus {
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    propHandle^ = OfxPropertySetHandle((cast(^OfxMockParam)param).set)
    return OFX_STAT_OK
}

// The value of a parameter: what was written, else the default the plug-in put in its property set.
@(private="file")
mockParamValue :: proc "contextless" (param: ^OfxMockParam, index: int) -> (i: c.int, d: c.double, text: cstring) {
    if param.assigned { return param.ints[index], param.doubles[index], param.text }
    prop: ^OfxMockProp = OfxMockFind(param.set, OFX_PARAM_PROP_DEFAULT)
    if prop == nil || index >= prop.count { return }
    return prop.ints[index], prop.doubles[index], prop.strings[index]
}

// The value of a parameter at a time: without keys it is the value of mockParamValue; with keys a double is interpolated linearly
// between the two keys around the time (and held before the first and after the last), an int or a string holds the value of the key before.
@(private="file")
mockParamValueAt :: proc "contextless" (param: ^OfxMockParam, index: int, time: c.double) -> (i: c.int, d: c.double, text: cstring) {
    if param.key_count == 0 { return mockParamValue(param, index) }
    next: int = param.key_count
    for k in 0 ..< param.key_count {
        if param.keys[k].time >= time { next = k; break }
    }
    pick: ^OfxMockKey
    if next == 0 { pick = &param.keys[0] }
    else if next == param.key_count { pick = &param.keys[param.key_count - 1] }
    else {
        before, after: ^OfxMockKey = &param.keys[next - 1], &param.keys[next]
        if after.time == time { pick = after }
        else {
            span: c.double = after.time - before.time
            t: c.double = (time - before.time) / span
            return before.ints[index], before.doubles[index] + (after.doubles[index] - before.doubles[index]) * t, before.text
        }
    }
    return pick.ints[index], pick.doubles[index], pick.text
}

// paramGetValue: the handle, then one pointer per value of the parameter (the C call has as many as the type needs).
@(private="file")
mockParamGet :: proc "c" (handle: OfxParamHandle, a, b, c_, d: rawptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    return mockParamRead(param, param.owner.time, {a, b, c_, d})
}

mockParamRead :: proc "contextless" (param: ^OfxMockParam, time: c.double, outs: [4]rawptr) -> OfxStatus {
    param.owner.vararg_calls += 1
    class, dimension := mockParamShape(param.type)
    for i in 0 ..< dimension {
        iv, dv, tv := mockParamValueAt(param, i, time)
        switch class {
        case .Int:    (cast(^c.int)outs[i])^ = iv
        case .Double: (cast(^c.double)outs[i])^ = dv
        case .Text:   (cast(^cstring)outs[i])^ = tv
        case .None:   return OFX_STAT_ERR_BAD_HANDLE
        }
    }
    return OFX_STAT_OK
}

@(private="file")
mockParamGetAtTime :: proc "c" (handle: OfxParamHandle, time: c.double, a, b, c_, d: rawptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    return mockParamRead(param, time, {a, b, c_, d})
}

// Put a key at a time, in the sorted place, or replace the key that is there. False when the parameter has no room.
@(private="file")
mockKeySet :: proc "contextless" (param: ^OfxMockParam, key: OfxMockKey) -> bool {
    at: int = param.key_count
    for k in 0 ..< param.key_count {
        if param.keys[k].time == key.time { param.keys[k] = key; return true }
        if param.keys[k].time > key.time { at = k; break }
    }
    if param.key_count >= OFX_MOCK_KEYS { return false }
    for k := param.key_count; k > at; k -= 1 { param.keys[k] = param.keys[k - 1] }
    param.keys[at] = key
    param.key_count += 1
    return true
}

// The slope of a double parameter at a time: the slope of the segment between the keys that start at or before the time and end after it,
// and 0 before the first key, from the last key on, and without keys (the value is held there).
mockParamDerivative :: proc "c" (handle: OfxParamHandle, time: c.double, a, b, c_, d: rawptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    class, dimension := mockParamShape(param.type)
    if class != .Double { return OFX_STAT_ERR_BAD_HANDLE }
    outs: [4]rawptr = {a, b, c_, d}
    for i in 0 ..< dimension {
        slope: c.double
        for k in 0 ..< param.key_count - 1 {
            before, after: ^OfxMockKey = &param.keys[k], &param.keys[k + 1]
            if time >= before.time && time < after.time {
                slope = (after.doubles[i] - before.doubles[i]) / (after.time - before.time)
                break
            }
        }
        (cast(^c.double)outs[i])^ = slope
    }
    return OFX_STAT_OK
}

// The integral of a double parameter between two times (negative when the second is earlier). The value between the keys is linear
// and constant outside of them, so the trapezoids between the keys inside of the range, and the two ends, are exact.
mockParamIntegral :: proc "c" (handle: OfxParamHandle, time1: c.double, time2: c.double, a, b, c_, d: rawptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    class, dimension := mockParamShape(param.type)
    if class != .Double { return OFX_STAT_ERR_BAD_HANDLE }
    outs: [4]rawptr = {a, b, c_, d}
    low, high: c.double = min(time1, time2), max(time1, time2)
    sign: c.double = 1 if time2 >= time1 else -1
    for i in 0 ..< dimension {
        _, start, _ := mockParamValueAt(param, i, low)
        total: c.double
        previous_time, previous_value: c.double = low, start
        for k in 0 ..< param.key_count {
            key: ^OfxMockKey = &param.keys[k]
            if key.time <= low || key.time >= high { continue }
            total += (previous_value + key.doubles[i]) * 0.5 * (key.time - previous_time)
            previous_time, previous_value = key.time, key.doubles[i]
        }
        _, finish, _ := mockParamValueAt(param, i, high)
        total += (previous_value + finish) * 0.5 * (high - previous_time)
        (cast(^c.double)outs[i])^ = total * sign
    }
    return OFX_STAT_OK
}

// paramCopy: the keys of the source in the frame range (all of them and its plain value without a range), moved later by dstOffset.
// The keys of the destination inside of the moved range are replaced, the others stay. The two parameters have to be of one type.
@(private="file")
mockParamCopy :: proc "c" (paramTo: OfxParamHandle, paramFrom: OfxParamHandle, dstOffset: OfxTime, frameRange: ^OfxRangeD) -> OfxStatus {
    to, from: ^OfxMockParam = cast(^OfxMockParam)paramTo, cast(^OfxMockParam)paramFrom
    if to == nil || from == nil || to.type != from.type { return OFX_STAT_ERR_BAD_HANDLE }
    if frameRange == nil {
        to.ints, to.doubles, to.text, to.assigned = from.ints, from.doubles, from.text, from.assigned
        to.key_count = 0
        for k in 0 ..< from.key_count {
            key: OfxMockKey = from.keys[k]
            key.time += dstOffset
            mockKeySet(to, key)
        }
        return OFX_STAT_OK
    }
    kept: int
    for k in 0 ..< to.key_count {
        time: c.double = to.keys[k].time
        if time >= frameRange.min + dstOffset && time <= frameRange.max + dstOffset { continue }
        to.keys[kept] = to.keys[k]
        kept += 1
    }
    to.key_count = kept
    for k in 0 ..< from.key_count {
        key: OfxMockKey = from.keys[k]
        if key.time < frameRange.min || key.time > frameRange.max { continue }
        key.time += dstOffset
        if !mockKeySet(to, key) { return OFX_STAT_ERR_MEMORY }
    }
    return OFX_STAT_OK
}

@(private="file")
mockParamNumKeys :: proc "c" (paramHandle: OfxParamHandle, numberOfKeys: ^c.uint) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)paramHandle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    numberOfKeys^ = c.uint(param.key_count)
    return OFX_STAT_OK
}

@(private="file")
mockParamKeyTime :: proc "c" (paramHandle: OfxParamHandle, nthKey: c.uint, time: ^OfxTime) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)paramHandle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if int(nthKey) >= param.key_count { return OFX_STAT_ERR_BAD_INDEX }
    time^ = param.keys[nthKey].time
    return OFX_STAT_OK
}

// direction 0: the key at the time, below 0: the last key before it, above 0: the first key after it.
@(private="file")
mockParamKeyIndex :: proc "c" (paramHandle: OfxParamHandle, time: OfxTime, direction: c.int, index: ^c.int) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)paramHandle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    found: int = -1
    for k in 0 ..< param.key_count {
        key: c.double = param.keys[k].time
        switch {
        case direction == 0 && key == time: found = k
        case direction < 0 && key < time:   found = k
        case direction > 0 && key > time && found < 0: found = k
        }
    }
    if found < 0 { return OFX_STAT_FAILED }
    index^ = c.int(found)
    return OFX_STAT_OK
}

@(private="file")
mockParamDeleteKey :: proc "c" (paramHandle: OfxParamHandle, time: OfxTime) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)paramHandle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    for k in 0 ..< param.key_count {
        if param.keys[k].time != time { continue }
        for j in k ..< param.key_count - 1 { param.keys[j] = param.keys[j + 1] }
        param.key_count -= 1
        return OFX_STAT_OK
    }
    return OFX_STAT_ERR_BAD_INDEX
}

@(private="file")
mockParamDeleteAllKeys :: proc "c" (paramHandle: OfxParamHandle) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)paramHandle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    param.key_count = 0
    return OFX_STAT_OK
}

// paramSetValueAtTime: the time, then the values like paramSetValue (on Windows x64 the slots are positional, so the time is
// the third argument and the values are the integer registers after it).
when ODIN_OS == .Windows {
    @(private="file")
    mockParamSetAtTime :: proc "c" (handle: OfxParamHandle, time: c.double, a, b, c_, d: uintptr) -> OfxStatus {
        words: [4]uintptr = {a, b, c_, d}
        doubles: [4]c.double
        for i in 0 ..< 4 { doubles[i] = transmute(c.double)u64(words[i]) }
        return mockKeyStore(handle, time, words, doubles)
    }
} else {
    @(private="file")
    mockParamSetAtTime :: proc "c" (handle: OfxParamHandle, a, b, c_, d: uintptr, time: c.double, d0, d1, d2, d3: c.double) -> OfxStatus {
        return mockKeyStore(handle, time, {a, b, c_, d}, {d0, d1, d2, d3})
    }
}

mockKeyStore :: proc "contextless" (handle: OfxParamHandle, time: c.double, ints: [4]uintptr, doubles: [4]c.double) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    class, dimension := mockParamShape(param.type)
    key: OfxMockKey = {time = time}
    for i in 0 ..< dimension {
        switch class {
        case .Int:    key.ints[i] = c.int(ints[i])
        case .Double: key.doubles[i] = doubles[i]
        case .Text:   key.text = cast(cstring)rawptr(ints[i])
        case .None:   return OFX_STAT_ERR_BAD_HANDLE
        }
    }
    return OFX_STAT_OK if mockKeySet(param, key) else OFX_STAT_ERR_MEMORY
}

// For a test or a host: a keyframe of a double parameter (one value per dimension). False when the name is unknown or there is no room.
OfxMockParamKey :: proc "contextless" (mock: ^OfxMockHost, name: cstring, time: c.double, values: ..c.double) -> bool {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return false }
    key: OfxMockKey = {time = time}
    for v, i in values { if i < 4 { key.doubles[i] = v } }
    return mockKeySet(param, key)
}

// Remove every keyframe of a parameter: it goes back to its plain value.
OfxMockParamClearKeys :: proc "contextless" (mock: ^OfxMockHost, name: cstring) {
    if param := OfxMockParamFind(mock, name); param != nil { param.key_count = 0 }
}

// paramSetValue: the values follow the handle in the integer registers (doubles as their bits on Windows) or, on System V,
// the integers in the integer registers and the doubles in the floating point registers.
when ODIN_OS == .Windows {
    @(private="file")
    mockParamSet :: proc "c" (handle: OfxParamHandle, a, b, c_, d: uintptr) -> OfxStatus {
        words: [4]uintptr = {a, b, c_, d}
        ints: [4]uintptr = words
        doubles: [4]c.double
        for i in 0 ..< 4 { doubles[i] = transmute(c.double)u64(words[i]) }
        return mockParamStore(handle, ints, doubles)
    }
} else {
    @(private="file")
    mockParamSet :: proc "c" (handle: OfxParamHandle, a, b, c_, d: uintptr, d0, d1, d2, d3: c.double) -> OfxStatus {
        return mockParamStore(handle, {a, b, c_, d}, {d0, d1, d2, d3})
    }
}

mockParamStore :: proc "c" (handle: OfxParamHandle, ints: [4]uintptr, doubles: [4]c.double) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    param.owner.vararg_calls += 1
    class, dimension := mockParamShape(param.type)
    for i in 0 ..< dimension {
        switch class {
        case .Int:    param.ints[i] = c.int(ints[i])
        case .Double: param.doubles[i] = doubles[i]
        case .Text:   param.text = cast(cstring)rawptr(ints[i])
        case .None:   return OFX_STAT_ERR_BAD_HANDLE
        }
    }
    param.assigned = true
    return OFX_STAT_OK
}

// For a test: write the values of a parameter the way a host does when the user edits it (before an instance changed action).
OfxMockParamSetDoubles :: proc "contextless" (mock: ^OfxMockHost, name: cstring, values: ..c.double) -> bool {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return false }
    for v, i in values { if i < 4 { param.doubles[i] = v } }
    param.assigned = true
    return true
}

// Write the value of an int, boolean or choice parameter (before an instance changed action). False for an unknown name.
OfxMockParamSetInts :: proc "contextless" (mock: ^OfxMockHost, name: cstring, values: ..c.int) -> bool {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return false }
    for v, i in values { if i < 4 { param.ints[i] = v } }
    param.assigned = true
    return true
}

// The value at an index of an int or choice parameter as the plug-in would read it (written, else the default).
// A string parameter's value: the caller keeps the memory of the text (it is not copied).
OfxMockParamSetText :: proc "contextless" (mock: ^OfxMockHost, name: cstring, text: cstring) -> bool {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return false }
    param.text = text
    param.assigned = true
    return true
}

OfxMockParamText :: proc "contextless" (mock: ^OfxMockHost, name: cstring) -> (text: cstring, ok: bool) {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return }
    _, _, text = mockParamValue(param, 0)
    return text, true
}

OfxMockParamInt :: proc "contextless" (mock: ^OfxMockHost, name: cstring, index: int = 0) -> (value: c.int, ok: bool) {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return }
    value, _, _ = mockParamValue(param, index)
    return value, true
}

// The first value of a double parameter as the plug-in would read it (what was written, else the default), and its range
// from the min and max properties (0 and 1 when the plug-in set none). ok is false for an unknown name.
OfxMockParamDouble :: proc "contextless" (mock: ^OfxMockHost, name: cstring, index: int = 0) -> (value: c.double, minimum: c.double, maximum: c.double, ok: bool) {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    if param == nil { return }
    _, value, _ = mockParamValue(param, index)
    minimum, maximum = 0, 1
    if prop := OfxMockFind(param.set, OFX_PARAM_PROP_MIN); prop != nil && prop.kind == .Double { minimum = prop.doubles[0] }
    if prop := OfxMockFind(param.set, OFX_PARAM_PROP_MAX); prop != nil && prop.kind == .Double { maximum = prop.doubles[0] }
    return value, minimum, maximum, true
}

// ---- tests

import "core:testing"

@(test)
test_keyframes_of_a_mock_parameter_interpolate_and_the_key_calls_work :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    suite: ^OfxParameterSuiteV1 = OfxFetchSuite(&mock.host, OfxParameterSuiteV1, OFX_PARAMETER_SUITE, 1)
    testing.expect(t, suite != nil)
    if suite == nil { return }
    set: OfxParamSetHandle = OfxParamSetHandle(&mock)
    definition: OfxPropertySetHandle
    value_param, step_param: OfxParamHandle
    testing.expect_value(t, suite.paramDefine(set, OFX_PARAM_TYPE_DOUBLE, "x", &definition), OFX_STAT_OK)
    testing.expect_value(t, suite.paramDefine(set, OFX_PARAM_TYPE_CHOICE, "n", &definition), OFX_STAT_OK)
    testing.expect_value(t, suite.paramGetHandle(set, "x", &value_param, nil), OFX_STAT_OK)
    testing.expect_value(t, suite.paramGetHandle(set, "n", &step_param, nil), OFX_STAT_OK)

    // Keys written the way a plug-in or a host does, through the vararg call; one set later than another to test the order.
    testing.expect_value(t, suite.paramSetValueAtTime(value_param, 10.0, 20.0), OFX_STAT_OK)
    testing.expect_value(t, suite.paramSetValueAtTime(value_param, 0.0, 10.0), OFX_STAT_OK)
    count: c.uint
    testing.expect_value(t, suite.paramGetNumKeys(value_param, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 2)
    key_time: OfxTime
    testing.expect_value(t, suite.paramGetKeyTime(value_param, 0, &key_time), OFX_STAT_OK)
    testing.expect_value(t, key_time, 0)
    testing.expect_value(t, suite.paramGetKeyTime(value_param, 2, &key_time), OFX_STAT_ERR_BAD_INDEX)

    // Doubles are interpolated and held outside of the keys, ints hold the key before.
    for sample in ([4][2]f64{{-3, 10}, {0, 10}, {2.5, 12.5}, {20, 20}}) {
        value: c.double
        value, _ = OfxParamGetDoubleAtTime(suite, value_param, sample[0])
        testing.expect_value(t, value, sample[1])
    }
    mock.time = 5
    now, _ := OfxParamGetDouble(suite, value_param)
    testing.expect_value(t, now, 15)       // the value without a time is the one at the time of the effect

    testing.expect_value(t, suite.paramSetValueAtTime(step_param, 0.0, c.int(3)), OFX_STAT_OK)
    testing.expect_value(t, suite.paramSetValueAtTime(step_param, 4.0, c.int(7)), OFX_STAT_OK)
    chosen: c.int
    testing.expect_value(t, suite.paramGetValueAtTime(step_param, 3.9, &chosen), OFX_STAT_OK)
    testing.expect_value(t, chosen, 3)
    testing.expect_value(t, suite.paramGetValueAtTime(step_param, 4.0, &chosen), OFX_STAT_OK)
    testing.expect_value(t, chosen, 7)

    index: c.int
    testing.expect_value(t, suite.paramGetKeyIndex(value_param, 0, 1, &index), OFX_STAT_OK)      // the key after time 0
    testing.expect_value(t, index, 1)
    testing.expect_value(t, suite.paramGetKeyIndex(value_param, 10, -1, &index), OFX_STAT_OK)    // the key before time 10
    testing.expect_value(t, index, 0)
    testing.expect_value(t, suite.paramGetKeyIndex(value_param, 3, 0, &index), OFX_STAT_FAILED)  // no key exactly there
    testing.expect_value(t, suite.paramDeleteKey(value_param, 10), OFX_STAT_OK)
    testing.expect_value(t, suite.paramDeleteKey(value_param, 10), OFX_STAT_ERR_BAD_INDEX)
    held, _ := OfxParamGetDoubleAtTime(suite, value_param, 8)
    testing.expect_value(t, held, 10)      // one key left: held everywhere
    testing.expect_value(t, suite.paramDeleteAllKeys(value_param), OFX_STAT_OK)
    testing.expect_value(t, OfxMockParamKey(&mock, "x", 1, 5), true)
    testing.expect_value(t, mock.params[0].key_count, 1)
}

@(test)
test_the_mock_derives_integrates_and_copies_keyed_parameters :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    suite: ^OfxParameterSuiteV1 = OfxFetchSuite(&mock.host, OfxParameterSuiteV1, OFX_PARAMETER_SUITE, 1)
    testing.expect(t, suite != nil)
    if suite == nil { return }
    set: OfxParamSetHandle = OfxParamSetHandle(&mock)
    definition: OfxPropertySetHandle
    x, y, rgb: OfxParamHandle
    for def in ([3]struct{ name: cstring, type: cstring }{{"x", OFX_PARAM_TYPE_DOUBLE}, {"y", OFX_PARAM_TYPE_DOUBLE}, {"rgb", OFX_PARAM_TYPE_RGB}}) {
        testing.expect_value(t, suite.paramDefine(set, def.type, def.name, &definition), OFX_STAT_OK)
    }
    testing.expect_value(t, suite.paramGetHandle(set, "x", &x, nil), OFX_STAT_OK)
    testing.expect_value(t, suite.paramGetHandle(set, "y", &y, nil), OFX_STAT_OK)
    testing.expect_value(t, suite.paramGetHandle(set, "rgb", &rgb, nil), OFX_STAT_OK)
    testing.expect(t, OfxMockParamKey(&mock, "x", 0, 10))
    testing.expect(t, OfxMockParamKey(&mock, "x", 10, 20))
    testing.expect(t, OfxMockParamKey(&mock, "rgb", 0, 0, 0, 0))
    testing.expect(t, OfxMockParamKey(&mock, "rgb", 10, 10, 20, 30))

    slope: c.double
    testing.expect_value(t, suite.paramGetDerivative(x, 5.0, &slope), OFX_STAT_OK)
    testing.expect_value(t, slope, 1)
    testing.expect_value(t, suite.paramGetDerivative(x, -1.0, &slope), OFX_STAT_OK)
    testing.expect_value(t, slope, 0)      // held before the first key
    testing.expect_value(t, suite.paramGetDerivative(x, 10.0, &slope), OFX_STAT_OK)
    testing.expect_value(t, slope, 0)      // held from the last key on
    r, g, b: c.double
    testing.expect_value(t, suite.paramGetDerivative(rgb, 5.0, &r, &g, &b), OFX_STAT_OK)
    testing.expect_value(t, [3]f64{r, g, b}, [3]f64{1, 2, 3})

    area: c.double
    testing.expect_value(t, suite.paramGetIntegral(x, 0.0, 10.0, &area), OFX_STAT_OK)
    testing.expect_value(t, area, 150)
    testing.expect_value(t, suite.paramGetIntegral(x, 5.0, 20.0, &area), OFX_STAT_OK)
    testing.expect_value(t, area, 287.5)   // 5..10 average 17.5, then 10 more at the held 20
    testing.expect_value(t, suite.paramGetIntegral(x, 20.0, 5.0, &area), OFX_STAT_OK)
    testing.expect_value(t, area, -287.5)
    testing.expect_value(t, suite.paramGetIntegral(x, -4.0, 0.0, &area), OFX_STAT_OK)
    testing.expect_value(t, area, 40)      // held at 10 before the first key
    testing.expect_value(t, suite.paramGetIntegral(rgb, 0.0, 10.0, &r, &g, &b), OFX_STAT_OK)
    testing.expect_value(t, [3]f64{r, g, b}, [3]f64{50, 100, 150})

    // Copy a range of keys later in time: the key of the destination outside of the range stays.
    testing.expect(t, OfxMockParamKey(&mock, "y", 50, 7))
    range: OfxRangeD = {0, 10}
    testing.expect_value(t, suite.paramCopy(y, x, 100, &range), OFX_STAT_OK)
    count: c.uint
    testing.expect_value(t, suite.paramGetNumKeys(y, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 3)
    copied, _ := OfxParamGetDoubleAtTime(suite, y, 105)
    testing.expect_value(t, copied, 15)
    kept, _ := OfxParamGetDoubleAtTime(suite, y, 50)
    testing.expect_value(t, kept, 7)
    testing.expect_value(t, suite.paramCopy(y, rgb, 0, nil), OFX_STAT_ERR_BAD_HANDLE)    // types differ
    testing.expect_value(t, suite.paramCopy(y, x, 0, nil), OFX_STAT_OK)                  // no range: all of it, the old keys go
    testing.expect_value(t, suite.paramGetNumKeys(y, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 2)
}
