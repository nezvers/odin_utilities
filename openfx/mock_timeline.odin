// Timeline and dialog suites for the mock host (mock_host.odin). The timeline is the time of the mock (`mock.time`, the time the
// parameter suite answers without a time) between two bounds; a plug-in that moves it with `gotoTime` makes the host follow.
// A dialog request has no host handle in its call (like the memory suite), so the queue is per thread: a host takes the requests
// with `OfxMockDialogTake` and answers each with the dialog action of the plug-in.
package openfx

import "core:c"
import "core:testing"

OFX_MOCK_DIALOGS :: 4

@(private="file") mock_timeline: OfxTimeLineSuiteV1
@(private="file") mock_dialog: OfxDialogSuiteV1
@(private="file") mock_timeline_ready: bool
@(private="file", thread_local) mock_dialog_queue: [OFX_MOCK_DIALOGS]rawptr
@(private="file", thread_local) mock_dialog_count: int
@(private="file", thread_local) mock_redraw_notes: int

mockTimelineFetch :: proc "contextless" (suiteName: cstring) -> rawptr {
    if !mock_timeline_ready {
        mock_timeline.getTime = mockGetTime
        mock_timeline.gotoTime = mockGotoTime
        mock_timeline.getTimeBounds = mockTimeBounds
        mock_dialog.RequestDialog = mockRequestDialog
        mock_dialog.NotifyRedrawPending = mockRedrawPending
        mock_timeline_ready = true
    }
    if suiteName == OFX_TIME_LINE_SUITE { return &mock_timeline }
    if suiteName == OFX_DIALOG_SUITE { return &mock_dialog }
    return nil
}

@(private="file")
mockGetTime :: proc "c" (instance: rawptr, time: ^c.double) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(instance)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    time^ = mock.time
    return OFX_STAT_OK
}

// The time is kept inside of the bounds, as a host timeline would; the demo or test reads `mock.time` and `mock.goto_count`.
@(private="file")
mockGotoTime :: proc "c" (instance: rawptr, time: c.double) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(instance)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.time = clamp(time, mock.timeline_first, mock.timeline_last)
    mock.goto_count += 1
    return OFX_STAT_OK
}

@(private="file")
mockTimeBounds :: proc "c" (instance: rawptr, firstTime: ^c.double, lastTime: ^c.double) -> OfxStatus {
    mock: ^OfxMockHost = mockMessageHost(instance)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    firstTime^, lastTime^ = mock.timeline_first, mock.timeline_last
    return OFX_STAT_OK
}

@(private="file")
mockRequestDialog :: proc "c" (user_data: rawptr) -> OfxStatus {
    if mock_dialog_count >= OFX_MOCK_DIALOGS { return OFX_STAT_FAILED }       // the host cannot queue more: the plug-in has to cope
    mock_dialog_queue[mock_dialog_count] = user_data
    mock_dialog_count += 1
    return OFX_STAT_OK
}

@(private="file")
mockRedrawPending :: proc "c" () -> OfxStatus {
    mock_redraw_notes += 1
    return OFX_STAT_REPLY_DEFAULT
}

// The oldest request of a dialog that was not answered yet: its user data goes to the plug-in as the handle of OFX_ACTION_DIALOG.
OfxMockDialogTake :: proc "contextless" () -> (user_data: rawptr, ok: bool) {
    if mock_dialog_count == 0 { return }
    user_data = mock_dialog_queue[0]
    for i in 1 ..< mock_dialog_count { mock_dialog_queue[i - 1] = mock_dialog_queue[i] }
    mock_dialog_count -= 1
    return user_data, true
}

// How often a plug-in said that its user interface needs a redraw (NotifyRedrawPending).
OfxMockRedrawNotes :: proc "contextless" () -> int { return mock_redraw_notes }

OfxMockDialogReset :: proc "contextless" () {
    mock_dialog_count = 0
    mock_redraw_notes = 0
}

@(test)
test_the_mock_timeline_and_dialog_suites_work :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    OfxMockDialogReset()
    timeline: ^OfxTimeLineSuiteV1 = cast(^OfxTimeLineSuiteV1)mockTimelineFetch(OFX_TIME_LINE_SUITE)
    dialog: ^OfxDialogSuiteV1 = cast(^OfxDialogSuiteV1)mockTimelineFetch(OFX_DIALOG_SUITE)
    if timeline == nil || dialog == nil { testing.fail_now(t) }
    effect: rawptr = rawptr(OfxMockEffectHandle(&mock))
    first, last, now: c.double
    testing.expect_value(t, timeline.getTimeBounds(effect, &first, &last), OFX_STAT_OK)
    testing.expect_value(t, [2]f64{first, last}, [2]f64{0, 10})
    testing.expect_value(t, timeline.gotoTime(effect, 4), OFX_STAT_OK)
    testing.expect_value(t, timeline.getTime(effect, &now), OFX_STAT_OK)
    testing.expect_value(t, now, 4)
    testing.expect_value(t, timeline.gotoTime(effect, 99), OFX_STAT_OK)
    testing.expect_value(t, mock.time, 10)                   // kept inside of the bounds
    testing.expect_value(t, mock.goto_count, 2)
    testing.expect_value(t, timeline.getTime(nil, &now), OFX_STAT_ERR_BAD_HANDLE)

    for i in 0 ..< OFX_MOCK_DIALOGS { testing.expect_value(t, dialog.RequestDialog(rawptr(uintptr(i + 1))), OFX_STAT_OK) }
    testing.expect_value(t, dialog.RequestDialog(rawptr(uintptr(9))), OFX_STAT_FAILED)     // the queue is full
    for i in 0 ..< OFX_MOCK_DIALOGS {
        data, ok := OfxMockDialogTake()
        testing.expect(t, ok && data == rawptr(uintptr(i + 1)))         // in the order of the requests
    }
    _, more := OfxMockDialogTake()
    testing.expect(t, !more)
    testing.expect_value(t, dialog.NotifyRedrawPending(), OFX_STAT_REPLY_DEFAULT)
    testing.expect_value(t, OfxMockRedrawNotes(), 1)
}
