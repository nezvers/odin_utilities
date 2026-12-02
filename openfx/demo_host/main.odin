// OpenFX demo: a host and a plug-in, both written in Odin with the openfx package.
//
// The plug-in is openfx/example_invert. The host builds it into a bundle (openfx/Invert.ofx.bundle), scans the openfx folder for bundles,
// loads every plug-in it finds, describes it, lists its parameters, renders a small gradient through it and prints the pixels.
// Build and run it from the openfx folder: `odin build demo_host -out:demo.exe`, then `demo.exe` (the executable and the bundle with the plug-in binary stay in openfx/).
package demo_host

import "core:fmt"
import "core:os"
import "core:strings"
import ofx ".."

WIDTH  :: 8
HEIGHT :: 2

main :: proc() {
    root: string = strings.trim_suffix(#directory, "/demo_host/")
    folder: string = len(os.args) > 1 ? os.args[1] : root

    // The plug-in is made first, as a bundle in the layout the standard describes, so the scan below finds it like any installed one.
    if len(os.args) == 1 && !buildPlugin(root) { os.exit(1) }

    binaries: [dynamic]string = ofx.OfxFindBundles(folder)
    defer ofx.OfxBundlePathsDelete(binaries)
    fmt.printfln("%d plug-in binaries in %s", len(binaries), folder)
    for binary in binaries { runBinary(binary) }
    if len(binaries) == 0 { os.exit(1) }
}

// Build example_invert as the binary of the bundle Invert.ofx.bundle in the root folder.
buildPlugin :: proc(root: string) -> bool {
    bundle: string = fmt.tprintf("%s/Invert.ofx.bundle", root)
    binary: string = ofx.OfxBundleBinaryPath(bundle, context.temp_allocator)
    if i := strings.last_index_byte(binary, '/'); i >= 0 {
        if err := os.make_directory_all(binary[:i]); err != nil {
            fmt.eprintfln("cannot make the bundle folder: %v", err)
            return false
        }
    }
    state, _, error_output, err := os.process_exec({command = {"odin", "build", fmt.tprintf("%s/example_invert", root), "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    if err != nil || state.exit_code != 0 {
        fmt.eprintfln("building the plug-in failed: %s", string(error_output))
        return false
    }
    return true
}

runBinary :: proc(binary: string) {
    library, ok := ofx.OfxLibraryLoad(binary)
    if !ok {
        fmt.printfln("%s: not an OFX binary", binary)
        return
    }
    defer ofx.OfxLibraryUnload(&library)
    for n in 0 ..< ofx.OfxLibraryCount(&library) {
        plugin: ^ofx.OfxPlugin = ofx.OfxLibraryPlugin(&library, n)
        if plugin == nil { continue }
        fmt.printfln("\n%s  (api %s %d, version %d.%d)", plugin.pluginIdentifier, plugin.pluginApi, plugin.apiVersion, plugin.pluginVersionMajor, plugin.pluginVersionMinor)
        if plugin.pluginApi == ofx.OFX_IMAGE_EFFECT_PLUGIN_API { runEffect(&library, plugin) }
    }
}

runEffect :: proc(library: ^ofx.OfxLibrary, plugin: ^ofx.OfxPlugin) {
    mock: ofx.OfxMockHost
    ofx.OfxMockHostInit(&mock, "OdinDemoHost")
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&mock)
    set: ^ofx.OfxMockSet = &mock.sets[1]

    ofx.OfxPluginSetHost(library, plugin, &mock.host)
    if status := ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_LOAD); ofx.OfxFailed(status) {
        fmt.printfln("  load failed: %s", ofx.OfxStatusName(status))
        return
    }
    defer ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_UNLOAD)
    ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect))
    fmt.printfln("  label     %s", ofx.OfxMockGetString(set, ofx.OFX_PROP_LABEL))
    fmt.printfln("  grouping  %s", ofx.OfxMockGetString(set, ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING))
    fmt.printfln("  context   %s", ofx.OfxMockGetString(set, ofx.OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS))

    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args))
    for i in 0 ..< mock.params_used {
        param: ^ofx.OfxMockParam = &mock.params[i]
        fmt.printfln("  parameter %-8s %s", param.name, param.type)
    }
    ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect))

    // A gradient from black to white on two rows, rendered with the full invert.
    source: [HEIGHT][WIDTH][4]f32
    output: [HEIGHT][WIDTH][4]f32
    for y in 0 ..< HEIGHT {
        for x in 0 ..< WIDTH {
            v: f32 = f32(x) / f32(WIDTH - 1)
            source[y][x] = {v, v * v, 1 - v, 1}
        }
    }
    row_bytes: int = WIDTH * size_of([4]f32)
    ofx.OfxMockSetClipImage(&mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source, WIDTH, HEIGHT, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    ofx.OfxMockSetClipImage(&mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output, WIDTH, HEIGHT, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    ofx.OfxMockParamSetDoubles(&mock, "amount", 1.0)

    render_args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&render_args, ofx.OFX_PROP_TIME, 0)
    for v, i in ([4]i32{0, 0, WIDTH, HEIGHT}) { ofx.OfxMockSetInt(&render_args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    status: ofx.OfxStatus = ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&render_args))
    fmt.printfln("  render    %s", ofx.OfxStatusName(status))
    if ofx.OfxFailed(status) { return }
    for name, channel in ([3]string{"red", "green", "blue"}) {
        fmt.printf("  %-5s in ", name)
        for x in 0 ..< WIDTH { fmt.printf(" %.2f", source[0][x][channel]) }
        fmt.printf("\n  %-5s out", name)
        for x in 0 ..< WIDTH { fmt.printf(" %.2f", output[0][x][channel]) }
        fmt.println()
    }
}
