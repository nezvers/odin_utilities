// Translation of the OpenFX C headers (https://github.com/AcademySoftwareFoundation/openfx), BSD-3-Clause.
// Copyright (c) OpenFX and contributors to the OpenFX project. See LICENSE-OPENFX.md in this folder.
// Translated from ofxImageEffect.h, ofxParam.h, ofxParametricParam.h, ofxInteract.h, ofxDrawSuite.h and ofxGPURender.h.
package openfx

import "core:c"

OfxImageEffectSuiteV1 :: struct {
    getPropertySet:           proc "c" (imageEffect: OfxImageEffectHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus,
    getParamSet:              proc "c" (imageEffect: OfxImageEffectHandle, paramSet: ^OfxParamSetHandle) -> OfxStatus,
    clipDefine:               proc "c" (imageEffect: OfxImageEffectHandle, name: cstring, propertySet: ^OfxPropertySetHandle) -> OfxStatus,
    clipGetHandle:            proc "c" (imageEffect: OfxImageEffectHandle, name: cstring, clip: ^OfxImageClipHandle, propertySet: ^OfxPropertySetHandle) -> OfxStatus,
    clipGetPropertySet:       proc "c" (clip: OfxImageClipHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus,
    clipGetImage:             proc "c" (clip: OfxImageClipHandle, time: OfxTime, region: ^OfxRectD, imageHandle: ^OfxPropertySetHandle) -> OfxStatus,
    clipReleaseImage:         proc "c" (imageHandle: OfxPropertySetHandle) -> OfxStatus,
    clipGetRegionOfDefinition: proc "c" (clip: OfxImageClipHandle, time: OfxTime, bounds: ^OfxRectD) -> OfxStatus,
    abort:                    proc "c" (imageEffect: OfxImageEffectHandle) -> c.int,
    imageMemoryAlloc:         proc "c" (instanceHandle: OfxImageEffectHandle, nBytes: c.size_t, memoryHandle: ^OfxImageMemoryHandle) -> OfxStatus,
    imageMemoryFree:          proc "c" (memoryHandle: OfxImageMemoryHandle) -> OfxStatus,
    imageMemoryLock:          proc "c" (memoryHandle: OfxImageMemoryHandle, returnedPtr: ^rawptr) -> OfxStatus,
    imageMemoryUnlock:        proc "c" (memoryHandle: OfxImageMemoryHandle) -> OfxStatus,
}

OfxBytes :: struct {
    data:   [^]c.uchar,
    length: c.size_t,
}

OfxCustomParamInterpFuncV1 :: proc "c" (instance: OfxParamSetHandle, inArgs: OfxPropertySetHandle, outArgs: OfxPropertySetHandle) -> OfxStatus

// The value procs are C varargs: the pointers (or values, for the set procs) that follow depend on the type of the parameter
// (int: ^c.int, double: ^c.double, boolean: ^c.int, choice: ^c.int, string: ^cstring, RGB: three ^c.double, 2D: two ^c.double, ...).
// The typed wrappers OfxParamGet... in suites.odin call them for a plug-in. A host cannot define a C vararg proc in Odin (see AGENTS.md).
OfxParameterSuiteV1 :: struct {
    paramDefine:             proc "c" (paramSet: OfxParamSetHandle, paramType: cstring, name: cstring, propertySet: ^OfxPropertySetHandle) -> OfxStatus,
    paramGetHandle:          proc "c" (paramSet: OfxParamSetHandle, name: cstring, param: ^OfxParamHandle, propertySet: ^OfxPropertySetHandle) -> OfxStatus,
    paramSetGetPropertySet:  proc "c" (paramSet: OfxParamSetHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus,
    paramGetPropertySet:     proc "c" (param: OfxParamHandle, propHandle: ^OfxPropertySetHandle) -> OfxStatus,
    paramGetValue:           proc "c" (paramHandle: OfxParamHandle, #c_vararg args: ..any) -> OfxStatus,
    paramGetValueAtTime:     proc "c" (paramHandle: OfxParamHandle, time: OfxTime, #c_vararg args: ..any) -> OfxStatus,
    paramGetDerivative:      proc "c" (paramHandle: OfxParamHandle, time: OfxTime, #c_vararg args: ..any) -> OfxStatus,
    paramGetIntegral:        proc "c" (paramHandle: OfxParamHandle, time1: OfxTime, time2: OfxTime, #c_vararg args: ..any) -> OfxStatus,
    paramSetValue:           proc "c" (paramHandle: OfxParamHandle, #c_vararg args: ..any) -> OfxStatus,
    paramSetValueAtTime:     proc "c" (paramHandle: OfxParamHandle, time: OfxTime, #c_vararg args: ..any) -> OfxStatus,
    paramGetNumKeys:         proc "c" (paramHandle: OfxParamHandle, numberOfKeys: ^c.uint) -> OfxStatus,
    paramGetKeyTime:         proc "c" (paramHandle: OfxParamHandle, nthKey: c.uint, time: ^OfxTime) -> OfxStatus,
    paramGetKeyIndex:        proc "c" (paramHandle: OfxParamHandle, time: OfxTime, direction: c.int, index: ^c.int) -> OfxStatus,
    paramDeleteKey:          proc "c" (paramHandle: OfxParamHandle, time: OfxTime) -> OfxStatus,
    paramDeleteAllKeys:      proc "c" (paramHandle: OfxParamHandle) -> OfxStatus,
    paramCopy:               proc "c" (paramTo: OfxParamHandle, paramFrom: OfxParamHandle, dstOffset: OfxTime, frameRange: ^OfxRangeD) -> OfxStatus,
    paramEditBegin:          proc "c" (paramSet: OfxParamSetHandle, name: cstring) -> OfxStatus,
    paramEditEnd:            proc "c" (paramSet: OfxParamSetHandle) -> OfxStatus,
}

OfxParametricParameterSuiteV1 :: struct {
    parametricParamGetValue:                proc "c" (param: OfxParamHandle, curveIndex: c.int, time: OfxTime, parametricPosition: c.double, returnValue: ^c.double) -> OfxStatus,
    parametricParamGetNControlPoints:       proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, returnValue: ^c.int) -> OfxStatus,
    parametricParamGetNthControlPoint:      proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, nthCtl: c.int, key: ^c.double, value: ^c.double) -> OfxStatus,
    parametricParamSetNthControlPoint:      proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, nthCtl: c.int, key: c.double, value: c.double, addAnimationKey: c.bool) -> OfxStatus,
    parametricParamAddControlPoint:         proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, key: c.double, value: c.double, addAnimationKey: c.bool) -> OfxStatus,
    parametricParamDeleteControlPoint:      proc "c" (param: OfxParamHandle, curveIndex: c.int, nthCtl: c.int) -> OfxStatus,
    parametricParamDeleteAllControlPoints:  proc "c" (param: OfxParamHandle, curveIndex: c.int) -> OfxStatus,
}

OfxInteractSuiteV1 :: struct {
    interactSwapBuffers:    proc "c" (interactInstance: OfxInteractHandle) -> OfxStatus,
    interactRedraw:         proc "c" (interactInstance: OfxInteractHandle) -> OfxStatus,
    interactGetPropertySet: proc "c" (interactInstance: OfxInteractHandle, property: ^OfxPropertySetHandle) -> OfxStatus,
}

OfxStandardColour :: enum c.int {
    OverlayBackground,
    OverlayActive,
    OverlaySelected,
    OverlayDeselected,
    OverlayMarqueeFG,
    OverlayMarqueeBG,
    OverlayText,
}

OfxDrawLineStipplePattern :: enum c.int {
    Solid,
    Dot,
    Dash,
    AltDash,
    DotDash,
}

OfxDrawPrimitive :: enum c.int {
    Lines,
    LineStrip,
    LineLoop,
    Rectangle,
    Polygon,
    Ellipse,
}

// Bit flags passed as the `alignment` int of drawText; CENTER_H and CENTER_V are combinations, as in the header.
OFX_DRAW_TEXT_ALIGNMENT_LEFT     :: 0x0001
OFX_DRAW_TEXT_ALIGNMENT_RIGHT    :: 0x0002
OFX_DRAW_TEXT_ALIGNMENT_TOP      :: 0x0004
OFX_DRAW_TEXT_ALIGNMENT_BOTTOM   :: 0x0008
OFX_DRAW_TEXT_ALIGNMENT_BASELINE :: 0x0010
OFX_DRAW_TEXT_ALIGNMENT_CENTER_H :: OFX_DRAW_TEXT_ALIGNMENT_LEFT | OFX_DRAW_TEXT_ALIGNMENT_RIGHT
OFX_DRAW_TEXT_ALIGNMENT_CENTER_V :: OFX_DRAW_TEXT_ALIGNMENT_TOP | OFX_DRAW_TEXT_ALIGNMENT_BASELINE

OfxDrawSuiteV1 :: struct {
    getColour:     proc "c" (context_: OfxDrawContextHandle, std_colour: OfxStandardColour, colour: ^OfxRGBAColourF) -> OfxStatus,
    setColour:     proc "c" (context_: OfxDrawContextHandle, colour: ^OfxRGBAColourF) -> OfxStatus,
    setLineWidth:  proc "c" (context_: OfxDrawContextHandle, width: c.float) -> OfxStatus,
    setLineStipple: proc "c" (context_: OfxDrawContextHandle, pattern: OfxDrawLineStipplePattern) -> OfxStatus,
    draw:          proc "c" (context_: OfxDrawContextHandle, primitive: OfxDrawPrimitive, points: [^]OfxPointD, point_count: c.int) -> OfxStatus,
    drawText:      proc "c" (context_: OfxDrawContextHandle, text: cstring, pos: ^OfxPointD, alignment: c.int) -> OfxStatus,
}

OfxImageEffectOpenGLRenderSuiteV1 :: struct {
    clipLoadTexture: proc "c" (clip: OfxImageClipHandle, time: OfxTime, format: cstring, region: ^OfxRectD, textureHandle: ^OfxPropertySetHandle) -> OfxStatus,
    clipFreeTexture: proc "c" (textureHandle: OfxPropertySetHandle) -> OfxStatus,
    flushResources:  proc "c" () -> OfxStatus,
}

OfxOpenCLProgramSuiteV1 :: struct {
    compileProgram: proc "c" (pszProgramSource: cstring, fOptional: c.int, pResult: rawptr) -> OfxStatus,
}
