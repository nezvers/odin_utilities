// Translation of the OpenFX C headers (https://github.com/AcademySoftwareFoundation/openfx), BSD-3-Clause.
// Copyright (c) OpenFX and contributors to the OpenFX project. See LICENSE-OPENFX.md in this folder.
// Translated from ofxCore.h, ofxProperty.h, ofxMemory.h, ofxMultiThread.h, ofxMessage.h, ofxProgress.h, ofxTimeLine.h,
// ofxDialog.h, ofxPixels.h and ofxOld.h.

// Package openfx is the OpenFX plug-in API (host side and plug-in side) in Odin. Everything here is the binary interface:
// the structs have the layout of the C ones and every callback is `proc "c"`, so a plug-in written with it is a normal OFX
// binary and a host written with it loads normal OFX plug-ins. Names of actions, properties and values are in names.odin.
package openfx

import "core:c"

// Status codes come back from every call. Anything but OK or a Reply... code is an error.
OfxStatus :: distinct c.int

OFX_STAT_OK:                       OfxStatus : 0
OFX_STAT_FAILED:                   OfxStatus : 1
OFX_STAT_ERR_FATAL:                OfxStatus : 2
OFX_STAT_ERR_UNKNOWN:              OfxStatus : 3
OFX_STAT_ERR_MISSING_HOST_FEATURE: OfxStatus : 4
OFX_STAT_ERR_UNSUPPORTED:          OfxStatus : 5
OFX_STAT_ERR_EXISTS:               OfxStatus : 6
OFX_STAT_ERR_FORMAT:               OfxStatus : 7
OFX_STAT_ERR_MEMORY:               OfxStatus : 8
OFX_STAT_ERR_BAD_HANDLE:           OfxStatus : 9
OFX_STAT_ERR_BAD_INDEX:            OfxStatus : 10
OFX_STAT_ERR_VALUE:                OfxStatus : 11
OFX_STAT_REPLY_YES:                OfxStatus : 12
OFX_STAT_REPLY_NO:                 OfxStatus : 13
OFX_STAT_REPLY_DEFAULT:            OfxStatus : 14
OFX_STAT_UNLICENSED:               OfxStatus : 15
OFX_STAT_ERR_IMAGE_FORMAT:         OfxStatus : 1000   // ofxImageEffect.h
OFX_STAT_GPU_OUT_OF_MEMORY:        OfxStatus : 1001   // ofxGPURender.h, also kOfxStatGLOutOfMemory
OFX_STAT_GPU_RENDER_FAILED:        OfxStatus : 1002   // ofxGPURender.h, also kOfxStatGLRenderFailed
OFX_STAT_GL_OUT_OF_MEMORY:         OfxStatus : OFX_STAT_GPU_OUT_OF_MEMORY
OFX_STAT_GL_RENDER_FAILED:         OfxStatus : OFX_STAT_GPU_RENDER_FAILED

// Range of an unbounded rectangle (kOfxFlagInfiniteMin / kOfxFlagInfiniteMax: INT_MIN and INT_MAX of C).
OFX_FLAG_INFINITE_MIN: c.int : min(c.int)
OFX_FLAG_INFINITE_MAX: c.int : max(c.int)

// The blind handles: a host hands them out, a plug-in only passes them back.
OfxPropertySetHandle :: distinct rawptr
OfxImageEffectHandle :: distinct rawptr
OfxImageClipHandle   :: distinct rawptr
OfxImageMemoryHandle :: distinct rawptr
OfxParamHandle       :: distinct rawptr
OfxParamSetHandle    :: distinct rawptr
OfxInteractHandle    :: distinct rawptr
OfxDrawContextHandle :: distinct rawptr
OfxMutexHandle       :: distinct rawptr

OfxTime :: c.double

OfxRangeI :: struct { min, max: c.int }
OfxRangeD :: struct { min, max: c.double }
OfxPointI :: struct { x, y: c.int }
OfxPointD :: struct { x, y: c.double }
OfxRectI  :: struct { x1, y1, x2, y2: c.int }
OfxRectD  :: struct { x1, y1, x2, y2: c.double }

// What a plug-in is given to reach the host: the property set of the host and the way to fetch suites by name and version.
// fetchSuite returns nil for an unknown suite or version.
OfxHost :: struct {
    host:       OfxPropertySetHandle,
    fetchSuite: proc "c" (host: OfxPropertySetHandle, suiteName: cstring, suiteVersion: c.int) -> rawptr,
}

// How the host talks to a plug-in. The handle depends on the action: nil, an instance handle, ... (see the action list of OpenFX).
OfxPluginEntryPoint :: proc "c" (action: cstring, handle: rawptr, inArgs: OfxPropertySetHandle, outArgs: OfxPropertySetHandle) -> OfxStatus

// What OfxGetPlugin returns. pluginApi is for example OFX_IMAGE_EFFECT_PLUGIN_API.
OfxPlugin :: struct {
    pluginApi:          cstring,
    apiVersion:         c.int,
    pluginIdentifier:   cstring,
    pluginVersionMajor: c.uint,
    pluginVersionMinor: c.uint,
    setHost:            proc "c" (host: ^OfxHost),
    mainEntry:          OfxPluginEntryPoint,
}

// The two procs every plug-in binary exports (the names are fixed by the standard, so a plug-in declares them in its own package):
//
//     @(export) OfxGetNumberOfPlugins :: proc "c" () -> c.int { return 1 }
//     @(export) OfxGetPlugin :: proc "c" (nth: c.int) -> ^openfx.OfxPlugin { return &plugin }
//
// and optionally `@(export) OfxSetHost :: proc "c" (host: ^openfx.OfxHost) -> openfx.OfxStatus`.
// On Windows the host finds them by name in the DLL; a plug-in binary is a `.ofx` file, a DLL renamed, inside a `Name.ofx.bundle` folder.
OfxGetPluginProc           :: proc "c" (nth: c.int) -> ^OfxPlugin
OfxGetNumberOfPluginsProc  :: proc "c" () -> c.int
OfxSetHostProc             :: proc "c" (host: ^OfxHost) -> OfxStatus

// Property suite: typed values by name and index. The N variants move count values at once starting at index 0.
// String values are owned by the host: a pointer returned by propGetString is valid until the next call that sets it.
OfxPropertySuiteV1 :: struct {
    propSetPointer:  proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: rawptr) -> OfxStatus,
    propSetString:   proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: cstring) -> OfxStatus,
    propSetDouble:   proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: c.double) -> OfxStatus,
    propSetInt:      proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: c.int) -> OfxStatus,
    propSetPointerN: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]rawptr) -> OfxStatus,
    propSetStringN:  proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]cstring) -> OfxStatus,
    propSetDoubleN:  proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.double) -> OfxStatus,
    propSetIntN:     proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.int) -> OfxStatus,
    propGetPointer:  proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^rawptr) -> OfxStatus,
    propGetString:   proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^cstring) -> OfxStatus,
    propGetDouble:   proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^c.double) -> OfxStatus,
    propGetInt:      proc "c" (properties: OfxPropertySetHandle, property: cstring, index: c.int, value: ^c.int) -> OfxStatus,
    propGetPointerN: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]rawptr) -> OfxStatus,
    propGetStringN:  proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]cstring) -> OfxStatus,
    propGetDoubleN:  proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.double) -> OfxStatus,
    propGetIntN:     proc "c" (properties: OfxPropertySetHandle, property: cstring, count: c.int, value: [^]c.int) -> OfxStatus,
    propReset:       proc "c" (properties: OfxPropertySetHandle, property: cstring) -> OfxStatus,
    propGetDimension: proc "c" (properties: OfxPropertySetHandle, property: cstring, count: ^c.int) -> OfxStatus,
}

OfxMemorySuiteV1 :: struct {
    memoryAlloc: proc "c" (handle: rawptr, nBytes: c.size_t, allocatedData: ^rawptr) -> OfxStatus,
    memoryFree:  proc "c" (allocatedData: rawptr) -> OfxStatus,
}

OfxThreadFunctionV1 :: proc "c" (threadIndex: c.uint, threadMax: c.uint, customArg: rawptr)

OfxMultiThreadSuiteV1 :: struct {
    multiThread:                proc "c" (func: OfxThreadFunctionV1, nThreads: c.uint, customArg: rawptr) -> OfxStatus,
    multiThreadNumCPUs:         proc "c" (nCPUs: ^c.uint) -> OfxStatus,
    multiThreadIndex:           proc "c" (threadIndex: ^c.uint) -> OfxStatus,
    multiThreadIsSpawnedThread: proc "c" () -> c.int,
    mutexCreate:                proc "c" (mutex: ^OfxMutexHandle, lockCount: c.int) -> OfxStatus,
    mutexDestroy:               proc "c" (mutex: OfxMutexHandle) -> OfxStatus,
    mutexLock:                  proc "c" (mutex: OfxMutexHandle) -> OfxStatus,
    mutexUnLock:                proc "c" (mutex: OfxMutexHandle) -> OfxStatus,
    mutexTryLock:               proc "c" (mutex: OfxMutexHandle) -> OfxStatus,
}

// The message procs take a printf style format and its arguments (C varargs). A plug-in calls them with `#c_vararg`
// arguments; a host cannot implement a C vararg proc in Odin, so it needs a C shim for them (see AGENTS.md).
OfxMessageSuiteV1 :: struct {
    message: proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, #c_vararg args: ..any) -> OfxStatus,
}

OfxMessageSuiteV2 :: struct {
    message:                proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, #c_vararg args: ..any) -> OfxStatus,
    setPersistentMessage:   proc "c" (handle: rawptr, messageType: cstring, messageId: cstring, format: cstring, #c_vararg args: ..any) -> OfxStatus,
    clearPersistentMessage: proc "c" (handle: rawptr) -> OfxStatus,
}

OfxProgressSuiteV1 :: struct {
    progressStart:  proc "c" (effectInstance: rawptr, label: cstring) -> OfxStatus,
    progressUpdate: proc "c" (effectInstance: rawptr, progress: c.double) -> OfxStatus,
    progressEnd:    proc "c" (effectInstance: rawptr) -> OfxStatus,
}

OfxProgressSuiteV2 :: struct {
    progressStart:  proc "c" (effectInstance: rawptr, message: cstring, messageid: cstring) -> OfxStatus,
    progressUpdate: proc "c" (effectInstance: rawptr, progress: c.double) -> OfxStatus,
    progressEnd:    proc "c" (effectInstance: rawptr) -> OfxStatus,
}

OfxTimeLineSuiteV1 :: struct {
    getTime:       proc "c" (instance: rawptr, time: ^c.double) -> OfxStatus,
    gotoTime:      proc "c" (instance: rawptr, time: c.double) -> OfxStatus,
    getTimeBounds: proc "c" (instance: rawptr, firstTime: ^c.double, lastTime: ^c.double) -> OfxStatus,
}

OfxDialogSuiteV1 :: struct {
    RequestDialog:       proc "c" (user_data: rawptr) -> OfxStatus,
    NotifyRedrawPending: proc "c" () -> OfxStatus,
}

OfxRGBAColourB :: struct { r, g, b, a: c.uchar }
OfxRGBAColourS :: struct { r, g, b, a: c.ushort }
OfxRGBAColourF :: struct { r, g, b, a: c.float }
OfxRGBAColourD :: struct { r, g, b, a: c.double }
OfxRGBColourB  :: struct { r, g, b: c.uchar }
OfxRGBColourS  :: struct { r, g, b: c.ushort }
OfxRGBColourF  :: struct { r, g, b: c.float }
OfxRGBColourD  :: struct { r, g, b: c.double }

// ofxOld.h: kept by the standard for old plug-ins.
OfxYUVAColourB :: struct { y, u, v, a: c.uchar }
OfxYUVAColourS :: struct { y, u, v, a: c.ushort }
OfxYUVAColourF :: struct { y, u, v, a: c.float }
