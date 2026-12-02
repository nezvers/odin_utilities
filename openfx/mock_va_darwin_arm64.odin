#+build darwin arm64
package openfx

// The vararg shims of the mock host on macOS arm64 (see mock_va.odin): the assembly file is built by the Odin compiler. The shims have
// no Odin signature (they are called with the C vararg convention, which the suite field types describe), so they are declared without
// arguments and cast where they are put into a suite. The `target` procs are what the shims jump to.
foreign import mock_va "mock_va_darwin_arm64.s"

foreign mock_va {
    @(link_name="ofx_va_param_get")         mockVaShimParamGet :: proc "c" () ---
    @(link_name="ofx_va_param_get_at_time") mockVaShimParamGetAtTime :: proc "c" () ---
    @(link_name="ofx_va_param_derivative")  mockVaShimParamDerivative :: proc "c" () ---
    @(link_name="ofx_va_param_integral")    mockVaShimParamIntegral :: proc "c" () ---
    @(link_name="ofx_va_param_set")         mockVaShimParamSet :: proc "c" () ---
    @(link_name="ofx_va_param_set_at_time") mockVaShimParamSetAtTime :: proc "c" () ---
    @(link_name="ofx_va_message")           mockVaShimMessage :: proc "c" () ---
}

@(export, link_name="ofx_va_target_param_get")
mockVaTargetParamGet :: proc "c" (handle: OfxParamHandle, words: [^]uintptr) -> OfxStatus { return mockVaParamGet(handle, words) }

@(export, link_name="ofx_va_target_param_get_at_time")
mockVaTargetParamGetAtTime :: proc "c" (handle: OfxParamHandle, time: f64, words: [^]uintptr) -> OfxStatus { return mockVaParamGetAtTime(handle, time, words) }

@(export, link_name="ofx_va_target_param_derivative")
mockVaTargetParamDerivative :: proc "c" (handle: OfxParamHandle, time: f64, words: [^]uintptr) -> OfxStatus { return mockVaParamDerivative(handle, time, words) }

@(export, link_name="ofx_va_target_param_integral")
mockVaTargetParamIntegral :: proc "c" (handle: OfxParamHandle, time1, time2: f64, words: [^]uintptr) -> OfxStatus { return mockVaParamIntegral(handle, time1, time2, words) }

@(export, link_name="ofx_va_target_param_set")
mockVaTargetParamSet :: proc "c" (handle: OfxParamHandle, words: [^]uintptr) -> OfxStatus { return mockVaParamSet(handle, words) }

@(export, link_name="ofx_va_target_param_set_at_time")
mockVaTargetParamSetAtTime :: proc "c" (handle: OfxParamHandle, time: f64, words: [^]uintptr) -> OfxStatus { return mockVaParamSetAtTime(handle, time, words) }

@(export, link_name="ofx_va_target_message")
mockVaTargetMessage :: proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, words: [^]uintptr) -> OfxStatus {
    return mockVaMessage(handle, messageType, messageId, format, words)
}
