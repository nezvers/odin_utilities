// Parametric (curve) parameters for the mock host (mock_params.odin): each curve is a list of control points sorted by position,
// the value in between is linear and outside of the points it is held, like the end points. Without points a curve answers 0.
// Animated control points are not supported (the host would say so with OfxParamHostPropSupportsParametricAnimation 0).
package openfx

import "core:c"
import "core:testing"

OFX_MOCK_CURVES :: 3         // curves of one parameter (its dimension at most)
OFX_MOCK_POINTS :: 8         // control points of one curve

OfxMockPoint :: struct { key, value: c.double }

OfxMockCurves :: struct {
    points: [OFX_MOCK_CURVES][OFX_MOCK_POINTS]OfxMockPoint,
    counts: [OFX_MOCK_CURVES]int,
}

@(private="file") mock_parametric: OfxParametricParameterSuiteV1
@(private="file") mock_parametric_ready: bool
@(private="file", thread_local) mock_curve_reads: int

// How often a plug-in asked for a value of a curve (getValue): a test counts what a render sequence saves.
OfxMockCurveReads :: proc "contextless" () -> int { return mock_curve_reads }

mockParametricSuite :: proc "contextless" () -> ^OfxParametricParameterSuiteV1 {
    if !mock_parametric_ready {
        mock_parametric.parametricParamGetValue = mockCurveValue
        mock_parametric.parametricParamGetNControlPoints = mockCurveCount
        mock_parametric.parametricParamGetNthControlPoint = mockCurveGetPoint
        mock_parametric.parametricParamSetNthControlPoint = mockCurveSetPoint
        mock_parametric.parametricParamAddControlPoint = mockCurveAddPoint
        mock_parametric.parametricParamDeleteControlPoint = mockCurveDeletePoint
        mock_parametric.parametricParamDeleteAllControlPoints = mockCurveDeleteAll
        mock_parametric_ready = true
    }
    return &mock_parametric
}

// The curves of a parametric parameter handle, nil when it is not one or the curve index is outside of its dimension.
@(private="file")
mockCurveOf :: proc "contextless" (param: OfxParamHandle, curve: c.int) -> (curves: ^OfxMockCurves, index: int) {
    p: ^OfxMockParam = cast(^OfxMockParam)param
    if p == nil || p.type != OFX_PARAM_TYPE_PARAMETRIC { return nil, 0 }
    dimension: c.int = 1
    if prop := OfxMockFind(p.set, OFX_PARAM_PROP_PARAMETRIC_DIMENSION); prop != nil && prop.kind == .Int && prop.count > 0 { dimension = prop.ints[0] }
    if curve < 0 || curve >= dimension || curve >= OFX_MOCK_CURVES { return nil, 0 }
    return &p.curves, int(curve)
}

@(private="file")
curveEvaluate :: proc "contextless" (curves: ^OfxMockCurves, index: int, at: c.double) -> c.double {
    count: int = curves.counts[index]
    points: ^[OFX_MOCK_POINTS]OfxMockPoint = &curves.points[index]
    if count == 0 { return 0 }
    if at <= points[0].key { return points[0].value }
    for i in 1 ..< count {
        if at > points[i].key { continue }
        before, after: OfxMockPoint = points[i - 1], points[i]
        if after.key == before.key { return after.value }
        return before.value + (after.value - before.value) * (at - before.key) / (after.key - before.key)
    }
    return points[count - 1].value
}

@(private="file")
mockCurveValue :: proc "c" (param: OfxParamHandle, curveIndex: c.int, time: OfxTime, parametricPosition: c.double, returnValue: ^c.double) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    returnValue^ = curveEvaluate(curves, index, parametricPosition)
    mock_curve_reads += 1
    return OFX_STAT_OK
}

@(private="file")
mockCurveCount :: proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, returnValue: ^c.int) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    returnValue^ = c.int(curves.counts[index])
    return OFX_STAT_OK
}

@(private="file")
mockCurveGetPoint :: proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, nthCtl: c.int, key: ^c.double, value: ^c.double) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if nthCtl < 0 || int(nthCtl) >= curves.counts[index] { return OFX_STAT_ERR_BAD_INDEX }
    key^, value^ = curves.points[index][nthCtl].key, curves.points[index][nthCtl].value
    return OFX_STAT_OK
}

// Keep the points sorted: a point moved past its neighbours swaps places with them.
@(private="file")
curveSort :: proc "contextless" (curves: ^OfxMockCurves, index: int) {
    points: ^[OFX_MOCK_POINTS]OfxMockPoint = &curves.points[index]
    for i in 1 ..< curves.counts[index] {
        for j := i; j > 0 && points[j].key < points[j - 1].key; j -= 1 { points[j], points[j - 1] = points[j - 1], points[j] }
    }
}

@(private="file")
mockCurveSetPoint :: proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, nthCtl: c.int, key: c.double, value: c.double, addAnimationKey: c.bool) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if addAnimationKey { return OFX_STAT_ERR_UNSUPPORTED }
    if nthCtl < 0 || int(nthCtl) >= curves.counts[index] { return OFX_STAT_ERR_BAD_INDEX }
    curves.points[index][nthCtl] = {key, value}
    curveSort(curves, index)
    return OFX_STAT_OK
}

@(private="file")
mockCurveAddPoint :: proc "c" (param: OfxParamHandle, curveIndex: c.int, time: c.double, key: c.double, value: c.double, addAnimationKey: c.bool) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if addAnimationKey { return OFX_STAT_ERR_UNSUPPORTED }
    if curves.counts[index] >= OFX_MOCK_POINTS { return OFX_STAT_ERR_MEMORY }
    curves.points[index][curves.counts[index]] = {key, value}
    curves.counts[index] += 1
    curveSort(curves, index)
    return OFX_STAT_OK
}

@(private="file")
mockCurveDeletePoint :: proc "c" (param: OfxParamHandle, curveIndex: c.int, nthCtl: c.int) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if nthCtl < 0 || int(nthCtl) >= curves.counts[index] { return OFX_STAT_ERR_BAD_INDEX }
    for i in int(nthCtl) ..< curves.counts[index] - 1 { curves.points[index][i] = curves.points[index][i + 1] }
    curves.counts[index] -= 1
    return OFX_STAT_OK
}

@(private="file")
mockCurveDeleteAll :: proc "c" (param: OfxParamHandle, curveIndex: c.int) -> OfxStatus {
    curves, index := mockCurveOf(param, curveIndex)
    if curves == nil { return OFX_STAT_ERR_BAD_HANDLE }
    curves.counts[index] = 0
    return OFX_STAT_OK
}

// For a test or a host: replace the points of a curve of the named parameter, as the host's own curve editor would.
// False when there is no such parametric parameter or too many points.
OfxMockCurveSet :: proc "contextless" (mock: ^OfxMockHost, name: cstring, curve: int, points: [][2]f64) -> bool {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    curves, index := mockCurveOf(OfxParamHandle(param), c.int(curve))
    if curves == nil || len(points) > OFX_MOCK_POINTS { return false }
    for p, i in points { curves.points[index][i] = {p[0], p[1]} }
    curves.counts[index] = len(points)
    curveSort(curves, index)
    return true
}

// The value of a curve at a position (what getValue answers).
OfxMockCurveValue :: proc "contextless" (mock: ^OfxMockHost, name: cstring, curve: int, at: f64) -> (value: f64, ok: bool) {
    param: ^OfxMockParam = OfxMockParamFind(mock, name)
    curves, index := mockCurveOf(OfxParamHandle(param), c.int(curve))
    if curves == nil { return }
    return curveEvaluate(curves, index, at), true
}

@(test)
test_the_mock_curves_interpolate_sort_and_edit_points :: proc(t: ^testing.T) {
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    suite: ^OfxParametricParameterSuiteV1 = cast(^OfxParametricParameterSuiteV1)mock.host.fetchSuite(mock.host.host, OFX_PARAMETRIC_PARAMETER_SUITE, 1)
    parameters: ^OfxParameterSuiteV1 = mockParameterSuite()
    if suite == nil || parameters == nil { testing.fail_now(t) }
    definition: OfxPropertySetHandle
    testing.expect_value(t, parameters.paramDefine(OfxParamSetHandle(&mock), OFX_PARAM_TYPE_PARAMETRIC, "curve", &definition), OFX_STAT_OK)
    testing.expect_value(t, parameters.paramDefine(OfxParamSetHandle(&mock), OFX_PARAM_TYPE_DOUBLE, "plain", &definition), OFX_STAT_OK)
    curve, plain: OfxParamHandle
    testing.expect_value(t, parameters.paramGetHandle(OfxParamSetHandle(&mock), "curve", &curve, nil), OFX_STAT_OK)
    testing.expect_value(t, parameters.paramGetHandle(OfxParamSetHandle(&mock), "plain", &plain, nil), OFX_STAT_OK)

    value: c.double
    testing.expect_value(t, suite.parametricParamGetValue(curve, 0, 0, 0.5, &value), OFX_STAT_OK)
    testing.expect_value(t, value, 0)                                        // no points: 0
    testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, 1, 10, false), OFX_STAT_OK)
    testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, 0, 0, false), OFX_STAT_OK)      // added out of order
    testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, 0.5, 2, false), OFX_STAT_OK)
    count: c.int
    testing.expect_value(t, suite.parametricParamGetNControlPoints(curve, 0, 0, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 3)
    key, point: c.double
    testing.expect_value(t, suite.parametricParamGetNthControlPoint(curve, 0, 0, 1, &key, &point), OFX_STAT_OK)
    testing.expect_value(t, [2]f64{key, point}, [2]f64{0.5, 2})              // sorted by position
    for sample in ([5][2]f64{{-1, 0}, {0.25, 1}, {0.5, 2}, {0.75, 6}, {3, 10}}) {
        testing.expect_value(t, suite.parametricParamGetValue(curve, 0, 0, sample[0], &value), OFX_STAT_OK)
        testing.expect_value(t, value, sample[1])                            // linear in between, held outside
    }
    testing.expect_value(t, suite.parametricParamSetNthControlPoint(curve, 0, 0, 0, 2, 1, false), OFX_STAT_OK)     // the first point moved past the others
    testing.expect_value(t, suite.parametricParamGetNthControlPoint(curve, 0, 0, 2, &key, &point), OFX_STAT_OK)
    testing.expect_value(t, [2]f64{key, point}, [2]f64{2, 1})
    testing.expect_value(t, suite.parametricParamGetNthControlPoint(curve, 0, 0, 3, &key, &point), OFX_STAT_ERR_BAD_INDEX)
    testing.expect_value(t, suite.parametricParamDeleteControlPoint(curve, 0, 2), OFX_STAT_OK)
    testing.expect_value(t, suite.parametricParamGetNControlPoints(curve, 0, 0, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, 1, 1, true), OFX_STAT_ERR_UNSUPPORTED)   // no animated points
    testing.expect_value(t, suite.parametricParamGetValue(curve, 1, 0, 0, &value), OFX_STAT_ERR_BAD_HANDLE)           // only one curve (dimension 1)
    testing.expect_value(t, suite.parametricParamGetValue(plain, 0, 0, 0, &value), OFX_STAT_ERR_BAD_HANDLE)           // not a parametric parameter
    testing.expect_value(t, suite.parametricParamDeleteAllControlPoints(curve, 0), OFX_STAT_OK)
    testing.expect_value(t, suite.parametricParamGetNControlPoints(curve, 0, 0, &count), OFX_STAT_OK)
    testing.expect_value(t, count, 0)
    for i in 0 ..< OFX_MOCK_POINTS { testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, c.double(i), 0, false), OFX_STAT_OK) }
    testing.expect_value(t, suite.parametricParamAddControlPoint(curve, 0, 0, 9, 0, false), OFX_STAT_ERR_MEMORY)       // full: fail, never grow

    // The host side helpers
    testing.expect(t, OfxMockCurveSet(&mock, "curve", 0, {{0, 0}, {1, 1}}))
    v, ok := OfxMockCurveValue(&mock, "curve", 0, 0.25)
    testing.expect(t, ok && v == 0.25)
    testing.expect(t, !OfxMockCurveSet(&mock, "plain", 0, {{0, 0}}))
}
