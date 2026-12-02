// The parameter suite of the mock host (mock_host.odin): define, find, read and write the values of parameters.
//
// The value procs of the standard are C varargs, which Odin cannot implement. They are written here as procs with fixed arguments
// and used as the vararg type: on Windows x64 and on System V (Linux) the arguments of a vararg call sit in the same registers as the
// arguments of a fixed call (a double of a vararg call is also copied to the integer register on Windows). On macOS arm64 vararg
// arguments go on the stack, so the mock has no parameter suite there (fetchSuite answers nil).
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
}

@(private="file") MockParamClass :: enum { None, Int, Double, Text }

@(private="file") mock_parameter: OfxParameterSuiteV1
@(private="file") mock_parameter_ready: bool

// The suite, or nil where the mock cannot make one.
mockParameterSuite :: proc "contextless" () -> ^OfxParameterSuiteV1 {
    when !(ODIN_OS == .Windows || ODIN_OS == .Linux) { return nil }
    if !mock_parameter_ready {
        stub: proc "c" () -> OfxStatus = mockUnsupported
        mock_parameter = {
            paramDefine = mockParamDefine,
            paramGetHandle = mockParamGetHandle,
            paramSetGetPropertySet = mockParamSetPropertySet,
            paramGetPropertySet = mockParamPropertySet,
            paramGetValue = cast(type_of(mock_parameter.paramGetValue))mockParamGet,
            paramGetValueAtTime = cast(type_of(mock_parameter.paramGetValueAtTime))mockParamGetAtTime,
            paramSetValue = cast(type_of(mock_parameter.paramSetValue))mockParamSet,
            paramGetDerivative = cast(type_of(mock_parameter.paramGetDerivative))stub,
            paramGetIntegral = cast(type_of(mock_parameter.paramGetIntegral))stub,
            paramSetValueAtTime = cast(type_of(mock_parameter.paramSetValueAtTime))stub,
            paramGetNumKeys = cast(type_of(mock_parameter.paramGetNumKeys))stub,
            paramGetKeyTime = cast(type_of(mock_parameter.paramGetKeyTime))stub,
            paramGetKeyIndex = cast(type_of(mock_parameter.paramGetKeyIndex))stub,
            paramDeleteKey = cast(type_of(mock_parameter.paramDeleteKey))stub,
            paramDeleteAllKeys = cast(type_of(mock_parameter.paramDeleteAllKeys))stub,
            paramCopy = cast(type_of(mock_parameter.paramCopy))stub,
            paramEditBegin = mockParamEditBegin,
            paramEditEnd = cast(type_of(mock_parameter.paramEditEnd))stub,
        }
        mock_parameter_ready = true
    }
    return &mock_parameter
}

@(private="file")
mockUnsupported :: proc "c" () -> OfxStatus {
    return OFX_STAT_ERR_UNSUPPORTED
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
    if class, _ := mockParamShape(paramType); class == .None { return OFX_STAT_ERR_UNSUPPORTED }
    if mock.params_used >= OFX_MOCK_PARAMS || mock.sets_used >= OFX_MOCK_SETS { return OFX_STAT_ERR_MEMORY }
    set: ^OfxMockSet = mockNewSet(mock, name)
    param: ^OfxMockParam = &mock.params[mock.params_used]
    mock.params_used += 1
    param^ = {name = name, type = paramType, set = set}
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

// paramGetValue: the handle, then one pointer per value of the parameter (the C call has as many as the type needs).
@(private="file")
mockParamGet :: proc "c" (handle: OfxParamHandle, a, b, c_, d: rawptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    outs: [4]rawptr = {a, b, c_, d}
    class, dimension := mockParamShape(param.type)
    for i in 0 ..< dimension {
        iv, dv, tv := mockParamValue(param, i)
        switch class {
        case .Int:    (cast(^c.int)outs[i])^ = iv
        case .Double: (cast(^c.double)outs[i])^ = dv
        case .Text:   (cast(^cstring)outs[i])^ = tv
        case .None:   return OFX_STAT_ERR_BAD_HANDLE
        }
    }
    return OFX_STAT_OK
}

// paramGetValueAtTime: the mock has no animation, so the value is the same at every time.
@(private="file")
mockParamGetAtTime :: proc "c" (handle: OfxParamHandle, time: c.double, a, b, c_, d: rawptr) -> OfxStatus {
    return mockParamGet(handle, a, b, c_, d)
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

@(private="file")
mockParamStore :: proc "c" (handle: OfxParamHandle, ints: [4]uintptr, doubles: [4]c.double) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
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
