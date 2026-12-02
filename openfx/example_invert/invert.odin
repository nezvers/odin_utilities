// An example OpenFX image effect plug-in written with the openfx package: it describes an "Invert" filter (source and output clip,
// RGBA, byte, short and float). Build it as a DLL: `odin build openfx/example_invert -build-mode:dll -out:Invert.ofx`.
// The render action is not implemented (see openfx/AGENTS.md): a host that asks for it gets a "reply default".
package invert

import "core:c"
import ofx ".."

@(private="file") host: ^ofx.OfxHost
@(private="file") properties: ^ofx.OfxPropertySuiteV1
@(private="file") effects: ^ofx.OfxImageEffectSuiteV1
@(private="file") parameters: ^ofx.OfxParameterSuiteV1

// What the instance reads from its parameters: the host finds it through the OfxPropInstanceData of the effect.
// One instance only: an example keeps it simple, a real plug-in allocates one per instance.
Instance :: struct {
    amount: f64,
    tint:   [3]f64,
    mode:   i32,
}
@(private="file") instance: Instance

@(private="file")
setHost :: proc "c" (given: ^ofx.OfxHost) {
    host = given
}

@(private="file")
mainEntry :: proc "c" (action: cstring, handle: rawptr, in_args: ofx.OfxPropertySetHandle, out_args: ofx.OfxPropertySetHandle) -> ofx.OfxStatus {
    switch action {
    case ofx.OFX_ACTION_LOAD:
        properties = ofx.OfxFetchSuite(host, ofx.OfxPropertySuiteV1, ofx.OFX_PROPERTY_SUITE, 1)
        effects = ofx.OfxFetchSuite(host, ofx.OfxImageEffectSuiteV1, ofx.OFX_IMAGE_EFFECT_SUITE, 1)
        parameters = ofx.OfxFetchSuite(host, ofx.OfxParameterSuiteV1, ofx.OFX_PARAMETER_SUITE, 1)
        if properties == nil || effects == nil || parameters == nil { return ofx.OFX_STAT_ERR_MISSING_HOST_FEATURE }
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_UNLOAD:
        properties = nil
        effects = nil
        parameters = nil
        return ofx.OFX_STAT_OK
    case ofx.OFX_ACTION_DESCRIBE:
        return describe(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_ACTION_CREATE_INSTANCE, ofx.OFX_ACTION_INSTANCE_CHANGED:
        return readParameters(ofx.OfxImageEffectHandle(handle))
    case ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT:
        return describeInContext(ofx.OfxImageEffectHandle(handle))
    }
    return ofx.OFX_STAT_REPLY_DEFAULT
}

@(private="file")
describe :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    set: ofx.OfxPropertySetHandle
    if status := effects.getPropertySet(effect, &set); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetString(properties, set, ofx.OFX_PROP_LABEL, "Invert")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING, "Odin utilities")
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_BYTE, 0)
    ofx.OfxPropSetString(properties, set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, ofx.OFX_BIT_DEPTH_FLOAT, 1)
    return ofx.OFX_STAT_OK
}

@(private="file")
describeInContext :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    names: [2]cstring = {ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME}
    for name in names {
        clip: ofx.OfxPropertySetHandle
        if status := effects.clipDefine(effect, name, &clip); ofx.OfxFailed(status) { return status }
        ofx.OfxPropSetString(properties, clip, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS, ofx.OFX_IMAGE_COMPONENT_RGBA)
    }

    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    definition: ofx.OfxPropertySetHandle
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_DOUBLE, "amount", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 0.5)
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_RGB, "tint", &definition); ofx.OfxFailed(status) { return status }
    for value, i in ([3]f64{1, 0.5, 0.25}) { ofx.OfxPropSetDouble(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, value, i32(i)) }
    if status := parameters.paramDefine(param_set, ofx.OFX_PARAM_TYPE_CHOICE, "mode", &definition); ofx.OfxFailed(status) { return status }
    ofx.OfxPropSetInt(properties, definition, ofx.OFX_PARAM_PROP_DEFAULT, 1)
    return ofx.OFX_STAT_OK
}

// Read the parameters into the instance and tell the host where it is. Runs on create and when a parameter changed.
@(private="file")
readParameters :: proc "contextless" (effect: ofx.OfxImageEffectHandle) -> ofx.OfxStatus {
    param_set: ofx.OfxParamSetHandle
    if status := effects.getParamSet(effect, &param_set); ofx.OfxFailed(status) { return status }
    handle: ofx.OfxParamHandle
    status: ofx.OfxStatus
    if status = parameters.paramGetHandle(param_set, "amount", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.amount, status = ofx.OfxParamGetDouble(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, "tint", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.tint, status = ofx.OfxParamGetRGB(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    if status = parameters.paramGetHandle(param_set, "mode", &handle, nil); ofx.OfxFailed(status) { return status }
    instance.mode, status = ofx.OfxParamGetInt(parameters, handle)
    if ofx.OfxFailed(status) { return status }
    effect_set: ofx.OfxPropertySetHandle
    if status = effects.getPropertySet(effect, &effect_set); ofx.OfxFailed(status) { return status }
    return ofx.OfxPropSetPointer(properties, effect_set, ofx.OFX_PROP_INSTANCE_DATA, &instance)
}

@(private="file") plugin: ofx.OfxPlugin = {
    pluginApi = ofx.OFX_IMAGE_EFFECT_PLUGIN_API,
    apiVersion = ofx.OFX_IMAGE_EFFECT_PLUGIN_API_VERSION,
    pluginIdentifier = "org.odin_utilities.openfx.invert",
    pluginVersionMajor = 1,
    pluginVersionMinor = 0,
    setHost = setHost,
    mainEntry = mainEntry,
}

// The two exports every OFX binary has; the names are fixed by the standard.
@(export)
OfxGetNumberOfPlugins :: proc "c" () -> c.int {
    return 1
}

@(export)
OfxGetPlugin :: proc "c" (nth: c.int) -> ^ofx.OfxPlugin {
    if nth != 0 { return nil }
    return &plugin
}
