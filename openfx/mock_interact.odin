// Overlay interacts for the mock host (mock_host.odin): the interact suite (redraw requests), the draw suite (the primitives a
// plug-in draws are recorded for the test or the demo to show) and a small host side for the actions: create the interact of a
// plug-in, ask it to draw, send it pen events.
package openfx

import "core:c"

OFX_MOCK_DRAWS :: 32       // primitives of one draw
OFX_MOCK_DRAW_POINTS :: 8

OfxMockDraw :: struct {
    primitive: OfxDrawPrimitive,
    points:    [OFX_MOCK_DRAW_POINTS]OfxPointD,
    count:     int,
    colour:    OfxRGBAColourF,
    width:     f32,
}

@(private="file") mock_interact: OfxInteractSuiteV1
@(private="file") mock_draw: OfxDrawSuiteV1
@(private="file") mock_overlay_ready: bool

// The interact and draw suites, set up on first use. Field by field: see mockParameterSuite for why.
mockOverlaySuites :: proc "contextless" () {
    if mock_overlay_ready { return }
    mock_interact.interactSwapBuffers = mockInteractSwap
    mock_interact.interactRedraw = mockInteractRedraw
    mock_interact.interactGetPropertySet = mockInteractPropertySet
    mock_draw.getColour = mockDrawGetColour
    mock_draw.setColour = mockDrawSetColour
    mock_draw.setLineWidth = mockDrawSetLineWidth
    mock_draw.setLineStipple = mockDrawSetStipple
    mock_draw.draw = mockDrawPrimitive
    mock_draw.drawText = mockDrawText
    mock_overlay_ready = true
}

mockOverlayFetch :: proc "contextless" (suiteName: cstring) -> rawptr {
    mockOverlaySuites()
    if suiteName == OFX_INTERACT_SUITE { return &mock_interact }
    if suiteName == OFX_DRAW_SUITE { return &mock_draw }
    return nil
}

@(private="file")
mockInteractSwap :: proc "c" (interactInstance: OfxInteractHandle) -> OfxStatus {
    return OFX_STAT_OK
}

// The plug-in asks for a new draw: the host sees the count go up and draws again.
@(private="file")
mockInteractRedraw :: proc "c" (interactInstance: OfxInteractHandle) -> OfxStatus {
    set: ^OfxMockSet = cast(^OfxMockSet)interactInstance
    if set == nil { return OFX_STAT_ERR_BAD_HANDLE }
    set.owner.redraws += 1
    return OFX_STAT_OK
}

// The interact handle is its own property set.
@(private="file")
mockInteractPropertySet :: proc "c" (interactInstance: OfxInteractHandle, property: ^OfxPropertySetHandle) -> OfxStatus {
    if interactInstance == nil { return OFX_STAT_ERR_BAD_HANDLE }
    property^ = OfxPropertySetHandle(interactInstance)
    return OFX_STAT_OK
}

// The draw context handle is the mock itself.
@(private="file")
mockDrawOf :: proc "contextless" (context_: OfxDrawContextHandle) -> ^OfxMockHost {
    return cast(^OfxMockHost)context_
}

@(private="file")
mockDrawGetColour :: proc "c" (context_: OfxDrawContextHandle, std_colour: OfxStandardColour, colour: ^OfxRGBAColourF) -> OfxStatus {
    colour^ = {1, 1, 1, 1}
    return OFX_STAT_OK
}

@(private="file")
mockDrawSetColour :: proc "c" (context_: OfxDrawContextHandle, colour: ^OfxRGBAColourF) -> OfxStatus {
    mock: ^OfxMockHost = mockDrawOf(context_)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.draw_colour = colour^
    return OFX_STAT_OK
}

@(private="file")
mockDrawSetLineWidth :: proc "c" (context_: OfxDrawContextHandle, width: c.float) -> OfxStatus {
    mock: ^OfxMockHost = mockDrawOf(context_)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    mock.draw_width = width
    return OFX_STAT_OK
}

@(private="file")
mockDrawSetStipple :: proc "c" (context_: OfxDrawContextHandle, pattern: OfxDrawLineStipplePattern) -> OfxStatus {
    return OFX_STAT_OK
}

@(private="file")
mockDrawPrimitive :: proc "c" (context_: OfxDrawContextHandle, primitive: OfxDrawPrimitive, points: [^]OfxPointD, point_count: c.int) -> OfxStatus {
    mock: ^OfxMockHost = mockDrawOf(context_)
    if mock == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if mock.draw_count >= OFX_MOCK_DRAWS || point_count > OFX_MOCK_DRAW_POINTS { return OFX_STAT_ERR_MEMORY }
    record: ^OfxMockDraw = &mock.draws[mock.draw_count]
    mock.draw_count += 1
    record^ = {primitive = primitive, count = int(point_count), colour = mock.draw_colour, width = mock.draw_width}
    for i in 0 ..< int(point_count) { record.points[i] = points[i] }
    return OFX_STAT_OK
}

// Text is not shown by the mock.
@(private="file")
mockDrawText :: proc "c" (context_: OfxDrawContextHandle, text: cstring, pos: ^OfxPointD, alignment: c.int) -> OfxStatus {
    return OFX_STAT_OK
}

// ---- the host side of the actions

// Find the overlay interact the plug-in announced while describing (the pointer property of the effect), make its interact
// instance and send describe and create instance. False when the plug-in has no overlay or fails to create it.
OfxMockOverlayCreate :: proc "contextless" (mock: ^OfxMockHost) -> bool {
    effect: ^OfxMockSet = &mock.sets[1]
    prop: ^OfxMockProp = OfxMockFind(effect, OFX_IMAGE_EFFECT_PLUGIN_PROP_OVERLAY_INTERACT_V1)
    if prop == nil || prop.count == 0 || prop.pointers[0] == nil || mock.sets_used >= OFX_MOCK_SETS { return false }
    mock.overlay_entry = cast(OfxPluginEntryPoint)prop.pointers[0]
    set: ^OfxMockSet = mockNewSet(mock)
    mock.overlay = set
    _ = mockSetPointer(OfxPropertySetHandle(set), OFX_PROP_EFFECT_INSTANCE, 0, effect)
    for action in ([2]cstring{OFX_ACTION_DESCRIBE, OFX_ACTION_CREATE_INSTANCE}) {
        if OfxFailed(mock.overlay_entry(action, set, nil, nil)) { return false }
    }
    return true
}

// Ask the overlay to draw: the primitives it draws replace the ones of the last draw. The canvas is the image: one unit a pixel.
OfxMockOverlayDraw :: proc(mock: ^OfxMockHost, time: f64) -> OfxStatus {
    if mock.overlay_entry == nil { return OFX_STAT_FAILED }
    mock.draw_count = 0
    mock.draw_colour = {1, 1, 1, 1}
    mock.draw_width = 1
    args: OfxMockSet
    _ = mockSetPointer(OfxPropertySetHandle(&args), OFX_INTERACT_PROP_DRAW_CONTEXT, 0, mock)
    OfxMockSetDouble(&args, OFX_PROP_TIME, time)
    for v, i in ([2]f64{1, 1}) { OfxMockSetDouble(&args, OFX_INTERACT_PROP_PIXEL_SCALE, v, i) }
    return mock.overlay_entry(OFX_INTERACT_ACTION_DRAW, mock.overlay, OfxMockSetHandle(&args), nil)
}

// Send a pen action (OFX_INTERACT_ACTION_PEN_DOWN, _MOTION, _UP) at a position of the canvas.
OfxMockOverlayPen :: proc(mock: ^OfxMockHost, action: cstring, x, y: f64, time: f64) -> OfxStatus {
    if mock.overlay_entry == nil { return OFX_STAT_FAILED }
    args: OfxMockSet
    OfxMockSetDouble(&args, OFX_PROP_TIME, time)
    for v, i in ([2]f64{x, y}) { OfxMockSetDouble(&args, OFX_INTERACT_PROP_PEN_POSITION, v, i) }
    for v, i in ([2]f64{1, 1}) { OfxMockSetDouble(&args, OFX_INTERACT_PROP_PIXEL_SCALE, v, i) }
    OfxMockSetDouble(&args, OFX_INTERACT_PROP_PEN_PRESSURE, 1)
    return mock.overlay_entry(action, mock.overlay, OfxMockSetHandle(&args), nil)
}
