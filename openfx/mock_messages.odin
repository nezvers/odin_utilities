// Message and progress suites for the mock host (mock_host.odin): the last message a plug-in sent is kept (type and text, with the
// simple printf of the standard: %s, %d and %%), and progress is tracked, with a cancel flag that makes progressUpdate answer "no".
package openfx

import "core:c"

OFX_MOCK_MESSAGE :: 256

@(private="file") mock_message: OfxMessageSuiteV1
@(private="file") mock_progress: OfxProgressSuiteV1
@(private="file") mock_messages_ready: bool

mockMessageFetch :: proc "contextless" (suiteName: cstring) -> rawptr {
    if !mock_messages_ready {
        // The message call takes C varargs: a fixed argument proc with the same registers, or an assembly shim on macOS arm64 (mock_va.odin).
        when MOCK_VA_STACK {
            mock_message.message = cast(type_of(mock_message.message))mockVaShimMessage
        } else when MOCK_VA_CAST {
            mock_message.message = cast(type_of(mock_message.message))mockMessage
        }
        mock_progress.progressStart = mockProgressStart
        mock_progress.progressUpdate = mockProgressUpdate
        mock_progress.progressEnd = mockProgressEnd
        mock_messages_ready = true
    }
    when MOCK_VA {
        if suiteName == OFX_MESSAGE_SUITE { return &mock_message }
    }
    if suiteName == OFX_PROGRESS_SUITE { return &mock_progress }
    return nil
}

// The handle is an effect (its set) or nil: the mock is found through the effect.
mockMessageHost :: proc "contextless" (handle: rawptr) -> ^OfxMockHost {
    if handle == nil { return nil }
    return (cast(^OfxMockSet)handle).owner
}

// Up to four arguments after the format: integers, or C strings as pointers.
@(private="file")
mockMessage :: proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, a, b, c_, d: uintptr) -> OfxStatus {
    return mockMessageText(handle, messageType, format, {a, b, c_, d})
}

// The message with its arguments as words, from the registers or from the stack (mock_va.odin).
mockMessageText :: proc "contextless" (handle: rawptr, messageType: cstring, format: cstring, args: [4]uintptr) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(handle)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.vararg_calls += 1
    used: int
    out: int
    put :: proc "contextless" (mock: ^OfxMockHost, out: ^int, ch: u8) {
        if out^ < OFX_MOCK_MESSAGE { mock.message[out^] = ch; out^ += 1 }
    }
    text: [^]u8 = cast([^]u8)format
    for i := 0; text != nil && text[i] != 0; i += 1 {
        if text[i] != '%' || text[i + 1] == 0 { put(mock, &out, text[i]); continue }
        i += 1
        switch text[i] {
        case '%': put(mock, &out, '%')
        case 'd':
            if used >= 4 { continue }
            value: i64 = i64(i32(args[used]))
            used += 1
            if value < 0 { put(mock, &out, '-'); value = -value }
            digits: [20]u8
            count: int
            for { digits[count] = u8('0' + value % 10); count += 1; value /= 10; if value == 0 { break } }
            for k := count - 1; k >= 0; k -= 1 { put(mock, &out, digits[k]) }
        case 's':
            if used >= 4 { continue }
            s: [^]u8 = cast([^]u8)rawptr(args[used])
            used += 1
            for k := 0; s != nil && s[k] != 0; k += 1 { put(mock, &out, s[k]) }
        case: put(mock, &out, '%'); put(mock, &out, text[i])
        }
    }
    mock.message_len = out
    mock.message_type = messageType
    mock.messages += 1
    if messageType == OFX_MESSAGE_QUESTION { return OFX_STAT_REPLY_YES }
    return OFX_STAT_OK
}

// The last message as text (valid until the next one).
OfxMockMessage :: proc(mock: ^OfxMockHost) -> string {
    return string(mock.message[:mock.message_len])
}

@(private="file")
mockProgressStart :: proc "c" (effectInstance: rawptr, label: cstring) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(effectInstance)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.progress_label = label
    mock.progress = 0
    mock.progress_active = true
    return OFX_STAT_OK
}

// "Reply no" is the standard's way to tell the plug-in that the user cancelled: it should stop and call progressEnd.
@(private="file")
mockProgressUpdate :: proc "c" (effectInstance: rawptr, progress: c.double) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(effectInstance)
    if mock == nil || !mock.progress_active { return OFX_STAT_ERR_BAD_HANDLE }
    mock.progress = progress
    mock.progress_updates += 1
    return OFX_STAT_REPLY_NO if mock.cancel else OFX_STAT_OK
}

@(private="file")
mockProgressEnd :: proc "c" (effectInstance: rawptr) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(effectInstance)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.progress_active = false
    mock.progress_ends += 1
    return OFX_STAT_OK
}
