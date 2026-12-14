// How the mock host (mock_host.odin) implements the C vararg procs of the suites: paramGetValue and the other value procs of the
// parameter suite, and message. Odin cannot define a vararg proc, so there are two ways, by platform:
//
//   MOCK_VA_CAST   Windows x64, System V (Linux): the arguments of a vararg call sit in the same registers as the arguments of a fixed call
//                  (a double is also copied to the integer register on Windows), so a proc with fixed arguments is used as the vararg type.
//   MOCK_VA_STACK  macOS arm64: every variadic argument goes on the stack (Apple's convention), so a few lines of assembly
//                  (mock_va_darwin_arm64.s, built by the Odin compiler) pass the address of that stack area as one more fixed argument to
//                  the `mockVa...` procs below, which read the words there.
//
// The `mockVa...` procs take the words as they are on the stack (integers and pointers in a slot, a double as its bits). They are plain
// Odin, so they are tested on every platform (the test below calls them with words made by hand); only the assembly is arm64 only.
package openfx

import "core:fmt"
import "core:c"
import "core:testing"

MOCK_VA_CAST  :: ODIN_OS == .Windows || ODIN_OS == .Linux
MOCK_VA_STACK :: ODIN_OS == .Darwin && ODIN_ARCH == .arm64
MOCK_VA       :: MOCK_VA_CAST || MOCK_VA_STACK       // false: the mock has no parameter and message suite on this platform

// Up to four variadic words: the most values a parameter has (RGBA, a 2D or 3D double) and the arguments the message format may use.
mockVaWords :: proc "contextless" (words: [^]uintptr) -> [4]uintptr {
    return {words[0], words[1], words[2], words[3]}
}

mockVaDoubles :: proc "contextless" (words: [^]uintptr) -> (doubles: [4]c.double) {
    for i in 0 ..< 4 { doubles[i] = transmute(c.double)u64(words[i]) }
    return
}

mockVaParamGet :: proc "c" (handle: OfxParamHandle, words: [^]uintptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    return mockParamRead(param, param.owner.time, {rawptr(words[0]), rawptr(words[1]), rawptr(words[2]), rawptr(words[3])})
}

mockVaParamGetAtTime :: proc "c" (handle: OfxParamHandle, time: c.double, words: [^]uintptr) -> OfxStatus {
    param: ^OfxMockParam = cast(^OfxMockParam)handle
    if param == nil { return OFX_STAT_ERR_BAD_HANDLE }
    return mockParamRead(param, time, {rawptr(words[0]), rawptr(words[1]), rawptr(words[2]), rawptr(words[3])})
}

mockVaParamDerivative :: proc "c" (handle: OfxParamHandle, time: c.double, words: [^]uintptr) -> OfxStatus {
    return mockParamDerivative(handle, time, rawptr(words[0]), rawptr(words[1]), rawptr(words[2]), rawptr(words[3]))
}

mockVaParamIntegral :: proc "c" (handle: OfxParamHandle, time1: c.double, time2: c.double, words: [^]uintptr) -> OfxStatus {
    return mockParamIntegral(handle, time1, time2, rawptr(words[0]), rawptr(words[1]), rawptr(words[2]), rawptr(words[3]))
}

mockVaParamSet :: proc "c" (handle: OfxParamHandle, words: [^]uintptr) -> OfxStatus {
    return mockParamStore(handle, mockVaWords(words), mockVaDoubles(words))
}

mockVaParamSetAtTime :: proc "c" (handle: OfxParamHandle, time: c.double, words: [^]uintptr) -> OfxStatus {
    return mockKeyStore(handle, time, mockVaWords(words), mockVaDoubles(words))
}

mockVaMessage :: proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, words: [^]uintptr) -> OfxStatus {
    return mockMessageText(handle, messageType, format, mockVaWords(words))
}

@(test)
test_the_vararg_words_of_the_stack_path_are_read_like_the_register_path :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    definition: OfxPropertySetHandle
    suite: ^OfxParameterSuiteV1 = mockParameterSuite()
    if suite == nil {                          // a platform without the suite has nothing to compare
        fmt.println("SKIPPED: no vararg suite on this platform")
        return
    }
    testing.expect_value(t, suite.paramDefine(OfxParamSetHandle(&mock), OFX_PARAM_TYPE_RGB, "colour", &definition), OFX_STAT_OK)
    testing.expect_value(t, suite.paramDefine(OfxParamSetHandle(&mock), OFX_PARAM_TYPE_INTEGER, "count", &definition), OFX_STAT_OK)
    colour, count: OfxParamHandle
    testing.expect_value(t, suite.paramGetHandle(OfxParamSetHandle(&mock), "colour", &colour, nil), OFX_STAT_OK)
    testing.expect_value(t, suite.paramGetHandle(OfxParamSetHandle(&mock), "count", &count, nil), OFX_STAT_OK)

    // The words as the stack has them: a double as its bits, an int in a slot, a pointer as it is.
    words: [4]uintptr
    for v, i in ([3]c.double{0.25, 0.5, 0.75}) { words[i] = uintptr(transmute(u64)v) }
    testing.expect_value(t, mockVaParamSet(colour, raw_data(words[:])), OFX_STAT_OK)
    got: [3]c.double
    outs: [4]uintptr = {uintptr(&got[0]), uintptr(&got[1]), uintptr(&got[2]), 0}
    testing.expect_value(t, mockVaParamGet(colour, raw_data(outs[:])), OFX_STAT_OK)
    testing.expect_value(t, got, [3]c.double{0.25, 0.5, 0.75})

    testing.expect_value(t, mockVaParamSet(count, raw_data([]uintptr{7, 0, 0, 0})), OFX_STAT_OK)
    count_out: c.int
    testing.expect_value(t, mockVaParamGet(count, raw_data([]uintptr{uintptr(&count_out), 0, 0, 0})), OFX_STAT_OK)
    testing.expect_value(t, count_out, 7)

    // Keys through the at-time words, read back at a time between them, then derivative and integral.
    testing.expect_value(t, mockVaParamSetAtTime(colour, 0, raw_data([]uintptr{0, 0, 0, 0})), OFX_STAT_OK)
    one: uintptr = uintptr(transmute(u64)c.double(1))
    testing.expect_value(t, mockVaParamSetAtTime(colour, 2, raw_data([]uintptr{one, one, one, 0})), OFX_STAT_OK)
    testing.expect_value(t, mockVaParamGetAtTime(colour, 1, raw_data(outs[:])), OFX_STAT_OK)
    testing.expect_value(t, got, [3]c.double{0.5, 0.5, 0.5})
    testing.expect_value(t, mockVaParamDerivative(colour, 1, raw_data(outs[:])), OFX_STAT_OK)
    testing.expect_value(t, got, [3]c.double{0.5, 0.5, 0.5})
    testing.expect_value(t, mockVaParamIntegral(colour, 0, 2, raw_data(outs[:])), OFX_STAT_OK)
    testing.expect_value(t, got, [3]c.double{1, 1, 1})
    testing.expect_value(t, mockVaParamGet(nil, raw_data(outs[:])), OFX_STAT_ERR_BAD_HANDLE)

    // A message: the format, an integer and a string in the words.
    text: cstring = "box"
    effect: rawptr = rawptr(OfxMockEffectHandle(&mock))
    testing.expect_value(t, mockVaMessage(effect, OFX_MESSAGE_MESSAGE, "id", "%d x %s", raw_data([]uintptr{12, uintptr(rawptr(text)), 0, 0})), OFX_STAT_OK)
    testing.expect_value(t, OfxMockMessage(&mock), "12 x box")
}
