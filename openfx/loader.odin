// Host side: load a plug-in binary (a DLL or shared object, `.ofx` inside of a bundle), find the plug-ins in it and talk to them.
// Not part of the OpenFX headers (a host is written against the C API, the standard only describes the bundle layout).
package openfx

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:testing"
import "core:os"
import "core:fmt"
import "core:slice"
import "core:strings"

OfxLibrary :: struct {
    handle:             dynlib.Library,
    getNumberOfPlugins: OfxGetNumberOfPluginsProc,
    getPlugin:          OfxGetPluginProc,
    setHost:            OfxSetHostProc,     // nil when the binary does not export OfxSetHost (optional in the standard)
}

// Load a binary and look up its entry points. Fails when the file does not load or lacks OfxGetNumberOfPlugins or OfxGetPlugin.
OfxLibraryLoad :: proc(path: string) -> (library: OfxLibrary, ok: bool) {
    handle, loaded := dynlib.load_library(path)
    if !loaded { return {}, false }
    count, count_found := dynlib.symbol_address(handle, "OfxGetNumberOfPlugins")
    get, get_found := dynlib.symbol_address(handle, "OfxGetPlugin")
    if !count_found || !get_found {
        _ = dynlib.unload_library(handle)
        return {}, false
    }
    library = {handle = handle, getNumberOfPlugins = cast(OfxGetNumberOfPluginsProc)count, getPlugin = cast(OfxGetPluginProc)get}
    if set, set_found := dynlib.symbol_address(handle, "OfxSetHost"); set_found { library.setHost = cast(OfxSetHostProc)set }
    return library, true
}

OfxLibraryUnload :: proc(library: ^OfxLibrary) {
    if library.handle != nil { _ = dynlib.unload_library(library.handle) }
    library^ = {}
}

OfxLibraryCount :: proc(library: ^OfxLibrary) -> int {
    return int(library.getNumberOfPlugins())
}

OfxLibraryPlugin :: proc(library: ^OfxLibrary, nth: int) -> ^OfxPlugin {
    return library.getPlugin(c.int(nth))
}

// Give the host to a plug-in: the binary's OfxSetHost first when it has one, then the setHost of the plug-in itself.
OfxPluginSetHost :: proc(library: ^OfxLibrary, plugin: ^OfxPlugin, host: ^OfxHost) -> OfxStatus {
    status: OfxStatus = OFX_STAT_OK
    if library.setHost != nil { status = library.setHost(host) }
    if plugin.setHost != nil { plugin.setHost(host) }
    return status
}

// Send an action to a plug-in. A plug-in that has no entry answers a missing host feature.
// What the host does for a range of frames: begin sequence render, a render per frame, end sequence render. The end action is sent
// also when a render failed (the plug-in has state to give back), and the failure of the first render that failed is the result.
// `args` is the render arguments of the caller (render window ...): this sets the time of each frame. Returns the frames rendered.
OfxRenderSequence :: proc(plugin: ^OfxPlugin, effect: OfxImageEffectHandle, first, last, step: f64, args: ^OfxMockSet) -> (frames: int, status: OfxStatus) {
    sequence: OfxMockSet
    OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, first, 0)
    OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, last, 1)
    OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_FRAME_STEP, step)
    OfxMockSetInt(&sequence, OFX_PROP_IS_INTERACTIVE, 0)
    for v, i in ([2]f64{1, 1}) { OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_RENDER_SCALE, v, i) }
    status = OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_BEGIN_SEQUENCE_RENDER, rawptr(effect), OfxMockSetHandle(&sequence))
    if OfxFailed(status) { return }
    for time := first; time <= last && step > 0; time += step {
        OfxMockSetDouble(args, OFX_PROP_TIME, time)
        status = OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(args))
        if OfxFailed(status) { break }
        frames += 1
    }
    ended: OfxStatus = OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_END_SEQUENCE_RENDER, rawptr(effect), OfxMockSetHandle(&sequence))
    if !OfxFailed(status) { status = ended }
    return
}

OfxPluginAction :: proc(plugin: ^OfxPlugin, action: cstring, handle: rawptr = nil, in_args: OfxPropertySetHandle = nil, out_args: OfxPropertySetHandle = nil) -> OfxStatus {
    if plugin.mainEntry == nil { return OFX_STAT_ERR_MISSING_HOST_FEATURE }
    return plugin.mainEntry(action, handle, in_args, out_args)
}

// The path of the binary inside of a bundle folder `Name.ofx.bundle`: Contents/<platform>/Name.ofx.
// The name is the folder name without the `.bundle`. The caller owns the string.
OfxBundleBinaryPath :: proc(bundle: string, allocator := context.allocator) -> string {
    name: string = bundle
    if i := strings.last_index_any(bundle, "/\\"); i >= 0 { name = bundle[i + 1:] }
    name = strings.trim_suffix(name, ".bundle")
    platform: string
    when ODIN_OS == .Windows { platform = "Win64" } else when ODIN_OS == .Darwin { platform = "MacOS" } else { platform = "Linux-x86-64" }
    return fmt.aprintf("%s/Contents/%s/%s", bundle, platform, name, allocator = allocator)
}

// Development helper: build a plug-in package with the Odin compiler (`odin build <source> -build-mode:dll`) as the binary of the bundle
// folder `<bundle>` (made when missing), in the layout of the standard. Returns the binary path (owned by the caller) or "" with the compiler output in `log`.
OfxBuildPluginBundle :: proc(source: string, bundle: string, log: ^string = nil, allocator := context.allocator) -> (binary: string) {
    binary = OfxBundleBinaryPath(bundle, allocator)
    if i := strings.last_index_byte(binary, '/'); i >= 0 {
        if err := os.make_directory_all(binary[:i]); err != nil {
            delete(binary, allocator)
            return ""
        }
    }
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.temp_allocator)
    if err != nil || state.exit_code != 0 {
        if log != nil { log^ = strings.clone(string(error_output), allocator) }
        delete(binary, allocator)
        return ""
    }
    return binary
}

// Find the binaries of all bundles `*.ofx.bundle` under a folder (subfolders too, a bundle is not searched inside).
// Only bundles whose binary exists are listed. The caller owns the paths and the array: OfxBundlePathsDelete.
OfxFindBundles :: proc(root: string, allocator := context.allocator) -> (paths: [dynamic]string) {
    paths = make([dynamic]string, allocator)
    findBundles(root, &paths, 0, allocator)
    // the order of a directory listing is the file system's (alphabetical on Windows and macOS, not on Linux): a host that loads in this order must not depend on it
    slice.sort(paths[:])
    return
}

OfxBundlePathsDelete :: proc(paths: [dynamic]string) {
    for path in paths { delete(path, paths.allocator) }
    delete(paths)
}

@(private="file")
BUNDLE_SEARCH_DEPTH :: 4

@(private="file")
findBundles :: proc(folder: string, paths: ^[dynamic]string, depth: int, allocator: runtime.Allocator) {
    entries, err := os.read_directory_by_path(folder, -1, context.temp_allocator)
    if err != nil { return }
    for entry in entries {
        if entry.type != .Directory { continue }
        if strings.has_suffix(entry.name, ".ofx.bundle") {
            binary: string = OfxBundleBinaryPath(entry.fullpath, context.temp_allocator)
            if os.exists(binary) { append(paths, strings.clone(binary, allocator)) }
        } else if depth < BUNDLE_SEARCH_DEPTH {
            findBundles(entry.fullpath, paths, depth + 1, allocator)
        }
    }
}

// The folders a host searches for plug-ins: the ones in OFX_PLUGIN_PATH (separated by ; on Windows, : elsewhere), then the standard one
// of the platform. The caller owns the array and the strings: OfxBundlePathsDelete.
OfxPluginFolders :: proc(allocator := context.allocator) -> (folders: [dynamic]string) {
    folders = make([dynamic]string, allocator)
    separator: string = ";" when ODIN_OS == .Windows else ":"
    if value, found := os.lookup_env("OFX_PLUGIN_PATH", context.temp_allocator); found {
        for part in strings.split_iterator(&value, separator) {
            if len(part) > 0 { append(&folders, strings.clone(part, allocator)) }
        }
    }
    when ODIN_OS == .Windows {
        append(&folders, strings.clone(`C:\Program Files\Common Files\OFX\Plugins`, allocator))
    } else when ODIN_OS == .Darwin {
        append(&folders, strings.clone("/Library/OFX/Plugins", allocator))
    } else {
        append(&folders, strings.clone("/usr/OFX/Plugins", allocator))
    }
    return
}

@(test)
test_a_bundle_binary_path_follows_the_standard :: proc(t: ^testing.T) {
    path: string = OfxBundleBinaryPath("plugins/Invert.ofx.bundle")
    defer delete(path)
    when ODIN_OS == .Windows { testing.expect_value(t, path, "plugins/Invert.ofx.bundle/Contents/Win64/Invert.ofx") }
    testing.expect(t, strings.has_suffix(path, "/Invert.ofx"))
}

// The layout of Instance in example_invert (the plug-in hands it out through OfxPropInstanceData).
@(private="file")
TestInstance :: struct {
    in_use: bool,
    amount: f64,
    tint:   [3]f64,
    mode:   i32,
}

// Builds the example plug-in as a DLL, loads it with the loader and describes it to the mock host.
@(test)
test_a_host_loads_a_plugin_binary_and_describes_it :: proc(t: ^testing.T) {
    source: string = #directory + "example_invert"
    binary: string = fmt.tprintf("%sinvert_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }

    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    testing.expect_value(t, OfxLibraryCount(&library), 1)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    testing.expect(t, plugin != nil)
    if plugin == nil { return }
    testing.expect_value(t, string(plugin.pluginApi), "OfxImageEffectPluginAPI")
    testing.expect_value(t, string(plugin.pluginIdentifier), "org.odin_utilities.openfx.invert")
    testing.expect_value(t, plugin.pluginVersionMajor, 1)

    mock: OfxMockHost
    OfxMockHostInit(&mock)
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &mock.host), OFX_STAT_OK)
    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    effect_set: ^OfxMockSet = &mock.sets[1]

    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_PROP_LABEL), "Invert")
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING), "Odin utilities")
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_IMAGE_EFFECT_PROP_SUPPORTED_CONTEXTS), OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, 1), OFX_BIT_DEPTH_SHORT)
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, 2), OFX_BIT_DEPTH_FLOAT)
    testing.expect_value(t, OfxMockGetString(effect_set, OFX_IMAGE_EFFECT_PROP_SUPPORTED_PIXEL_DEPTHS, 3), OFX_BIT_DEPTH_HALF)

    in_args: OfxMockSet
    OfxMockSetString(&in_args, OFX_IMAGE_EFFECT_PROP_CONTEXT, OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), OfxMockSetHandle(&in_args)), OFX_STAT_OK)
    source_clip: ^OfxMockSet = OfxMockClip(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME)
    output_clip: ^OfxMockSet = OfxMockClip(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME)
    testing.expect(t, source_clip != nil && output_clip != nil)
    if source_clip != nil {
        testing.expect_value(t, OfxMockGetString(source_clip, OFX_IMAGE_EFFECT_PROP_SUPPORTED_COMPONENTS), OFX_IMAGE_COMPONENT_RGBA)
    }

    // Parameters: the defaults come back through the parameter suite, then a value the host changed.
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    data: ^OfxMockProp = OfxMockFind(effect_set, OFX_PROP_INSTANCE_DATA)
    testing.expect(t, data != nil)
    if data != nil {
        read: ^TestInstance = cast(^TestInstance)data.pointers[0]
        // The defaults were read by the plug-in with C vararg calls: on macOS arm64 these went through the assembly shims.
        testing.expect(t, mock.vararg_calls >= 3, "the plug-in read its parameters through the vararg suite")
        testing.expect_value(t, read.amount, 0.5)
        testing.expect_value(t, read.tint, [3]f64{1, 1, 1})
        testing.expect_value(t, read.mode, 1)
        testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 2.0))
        testing.expect(t, OfxMockParamSetDoubles(&mock, "tint", 0.1, 0.2, 0.3))
        testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
        testing.expect_value(t, read.amount, 2.0)
        testing.expect_value(t, read.tint, [3]f64{0.1, 0.2, 0.3})
    }

    // Render: float pixels, then bytes, through the images of the mock. The tint of the parameter test above is undone first.
    testing.expect(t, OfxMockParamSetDoubles(&mock, "tint", 1, 1, 1))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    FLOAT_PIXELS :: [8]f32{0, 0.25, 1, 0.5, 0.75, 0.5, 0, 1}      // two RGBA pixels
    source_pixels: [2][8]f32 = {FLOAT_PIXELS, FLOAT_PIXELS}
    output_pixels: [2][8]f32
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 0)
    for v, i in ([4]c.int{0, 0, 2, 1}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }     // only the first row
    testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 1.0))
    sets_before: int = mock.sets_used
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, mock.sets_used, sets_before)        // both images were released
    testing.expect_value(t, output_pixels[0], [8]f32{1, 0.75, 0, 0.5, 0.25, 0.5, 1, 1})
    testing.expect_value(t, output_pixels[1], [8]f32{})         // outside of the render window: untouched

    testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 0.5))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_pixels[0][0], 0.5)           // half way is grey

    mock.images_used = 0
    source_bytes: [4][4]u8 = {{0, 100, 255, 7}, {}, {}, {}}
    output_bytes: [4][4]u8
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))

    // Components: RGB pixels are three floats (no alpha to copy, none to write), alpha only has one channel that is copied, and the
    // two clips with different components are a format error.
    testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 1.0))
    mock.images_used = 0
    source_rgb: [2][2][3]f32 = {{{0, 0.25, 1}, {}}, {}}
    output_rgb: [2][2][3]f32
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_rgb, 2, 2, 24, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_RGB))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_rgb, 2, 2, 24, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_RGB))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_rgb[0][0], [3]f32{1, 0.75, 0})
    testing.expect_value(t, output_rgb[0][1], [3]f32{1, 1, 1})                         // the pixel next to it, the picture is packed tight
    // Fields: asked for the lower field the plug-in writes the rows 0 and 2 only, for the upper field the rows 1 and 3.
    mock.images_used = 0
    source_rows: [4][2][4]f32
    output_rows: [4][2][4]f32
    for y in 0 ..< 4 { source_rows[y] = {{0, 0, 0, 1}, {0, 0, 0, 1}} }
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_rows, 2, 4, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_rows, 2, 4, 32, OFX_BIT_DEPTH_FLOAT))
    field_args: OfxMockSet
    OfxMockSetDouble(&field_args, OFX_PROP_TIME, 0)
    for v, i in ([4]c.int{0, 0, 2, 4}) { OfxMockSetInt(&field_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    for field, wanted in ([3]cstring{OFX_IMAGE_FIELD_LOWER, OFX_IMAGE_FIELD_UPPER, OFX_IMAGE_FIELD_BOTH}) {
        output_rows = {}
        OfxMockSetString(&field_args, OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, field)
        testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&field_args)), OFX_STAT_OK)
        for y in 0 ..< 4 {
            written: bool = output_rows[y][0][0] == 1
            testing.expect_value(t, written, wanted == 2 || (y & 1) == wanted)
        }
    }
    mock.images_used = 0
    source_alpha: [2][2]u8 = {{10, 20}, {30, 40}}
    output_alpha: [2][2]u8
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_alpha, 2, 2, 2, OFX_BIT_DEPTH_BYTE, OFX_IMAGE_COMPONENT_ALPHA))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_alpha, 2, 2, 2, OFX_BIT_DEPTH_BYTE, OFX_IMAGE_COMPONENT_ALPHA))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_alpha[0], source_alpha[0])                         // the render window is the first row
    testing.expect_value(t, output_alpha[1], [2]u8{})
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_alpha, 2, 2, 2, OFX_BIT_DEPTH_BYTE, OFX_IMAGE_COMPONENT_ALPHA))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_rgb, 2, 2, 24, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_RGB))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_ERR_FORMAT)
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 1.0))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_bytes[0], [4]u8{255, 155, 0, 7})

    // 16 bit: the same inversion at the resolution of shorts, and a clip pair of two depths is a format error, not a wild read.
    mock.images_used = 0
    source_shorts: [4][4]u16 = {{0, 25000, 65535, 7}, {}, {}, {}}
    output_shorts: [4][4]u16
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_shorts, 2, 2, 16, OFX_BIT_DEPTH_SHORT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_shorts, 2, 2, 16, OFX_BIT_DEPTH_SHORT))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_shorts[0], [4]u16{65535, 40535, 0, 7})
    // half float: the same inversion, values beyond 1 stay as they are
    mock.images_used = 0
    source_halves: [4][4]f16 = {{0, 0.25, 2, 0.5}, {}, {}, {}}
    output_halves: [4][4]f16
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_halves, 2, 2, 16, OFX_BIT_DEPTH_HALF))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_halves, 2, 2, 16, OFX_BIT_DEPTH_HALF))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_halves[0], [4]f16{1, 0.75, -1, 0.5})
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_shorts, 2, 2, 16, OFX_BIT_DEPTH_SHORT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_ERR_FORMAT)
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_bytes, 2, 2, 8, OFX_BIT_DEPTH_BYTE))

    // The mode and the tint of the plug-in: "Off" copies, "Red only" inverts one channel, the tint multiplies.
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 0))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_pixels[0], [8]f32{0, 0.25, 1, 0.5, 0.75, 0.5, 0, 1})
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 2))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "tint", 0.5, 1, 1))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_pixels[0], [8]f32{0.5, 0.25, 1, 0.5, 0.125, 0.5, 0, 1})     // red: 0 -> 1 -> 0.5 and 0.75 -> 0.25 -> 0.125 (amount 1); green and blue as they are

    // An animated amount: keys 0 at time 0 and 1 at time 10, the render asks for time 2.5 and gets a quarter.
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 1))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "tint", 1, 1, 1))
    testing.expect(t, OfxMockParamKey(&mock, "amount", 0, 0))
    testing.expect(t, OfxMockParamKey(&mock, "amount", 10, 1))
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 2.5)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_pixels[0][0], 0.25)         // red 0: 0 + (1 - 0) * 0.25
    testing.expect_value(t, output_pixels[0][4], 0.75 + (1 - 1.5) * 0.25)
    OfxMockParamClearKeys(&mock, "amount")
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 0)

    // Messages and progress during a render: mode "Off" warns with a formatted text, every row reports progress, a cancel stops the render.
    // (The render window of the test is the first row only; time is 0 and the source and output images hold two rows of two pixels.)
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 0))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    for v, i in ([4]c.int{0, 0, 2, 2}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    messages_before, updates_before, ends_before: int = mock.messages, mock.progress_updates, mock.progress_ends
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, mock.messages, messages_before + 1)
    testing.expect_value(t, string(mock.message_type), "OfxMessageWarning")
    testing.expect_value(t, OfxMockMessage(&mock), "mode Off: the picture is only copied (2 rows)")
    testing.expect(t, mock.vararg_calls > 0)
    testing.expect_value(t, mock.progress_updates, updates_before + 2)
    testing.expect_value(t, mock.progress_ends, ends_before + 1)
    testing.expect(t, !mock.progress_active)
    testing.expect_value(t, mock.progress, 0.5)                                  // the last update was before the second row
    mock.cancel = true
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_FAILED)
    testing.expect_value(t, mock.progress_ends, ends_before + 2)                  // it still ended the progress
    // A cancelled sequence: the first render fails, the host still sends the end action and the plug-in says how far it got.
    frames, sequence_status := OfxRenderSequence(plugin, effect, 0, 4, 1, &render_args)
    testing.expect_value(t, frames, 0)
    testing.expect_value(t, sequence_status, OFX_STAT_FAILED)
    testing.expect_value(t, OfxMockMessage(&mock), "sequence ended after 0 renders")
    mock.cancel = false
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 1))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    for v, i in ([4]c.int{0, 0, 2, 1}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 2, 2, 32, OFX_BIT_DEPTH_FLOAT))

    // The same sequence uncancelled: three frames, the plug-in counted them from the begin action.
    frames, sequence_status = OfxRenderSequence(plugin, effect, 0, 2, 1, &render_args)
    testing.expect_value(t, frames, 3)
    testing.expect_value(t, sequence_status, OFX_STAT_OK)
    testing.expect_value(t, OfxMockMessage(&mock), "sequence ended after 3 renders")

    // The life of an instance: after destroy there is nothing to render with, and a new instance reads the parameters again, also the
    // ones that changed while there was none (mode Off warns, which proves it was read).
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESTROY_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_ERR_BAD_HANDLE)
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 0))
    messages_before = mock.messages
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, mock.messages, messages_before + 1)
    testing.expect_value(t, string(mock.message_type), "OfxMessageWarning")
    testing.expect(t, OfxMockParamSetInts(&mock, "mode", 1))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)

    // The overlay: the plug-in announced an interact while describing; it draws a bar and a knob at the amount and the pen scrubs the amount.
    testing.expect(t, OfxMockOverlayCreate(&mock))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "amount", 0.5))
    testing.expect_value(t, OfxMockOverlayDraw(&mock, 0), OFX_STAT_OK)
    testing.expect_value(t, mock.draw_count, 5)         // baseline, bar, knob and the timeline strip with its marker
    if mock.draw_count == 5 {
        testing.expect_value(t, mock.draws[1].points[0].x, 1)            // the bar of amount 0.5 over a picture 2 wide
        testing.expect_value(t, mock.draws[1].points[1].y, 2)
        testing.expect_value(t, mock.draws[2].primitive, OfxDrawPrimitive.Rectangle)
        testing.expect_value(t, mock.draws[1].colour, OfxRGBAColourF{1, 0.9, 0.1, 1})
        testing.expect_value(t, mock.draws[3].primitive, OfxDrawPrimitive.Rectangle)
        testing.expect_value(t, mock.draws[4].points[0].x, 0)            // the time of the mock is 0: the marker is at the left
    }
    redraws: int = mock.redraws
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_MOTION, 0.2, 0, 0), OFX_STAT_REPLY_DEFAULT)       // not dragging yet
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_DOWN, 1.5, 0, 0), OFX_STAT_OK)
    amount, _, _, _ := OfxMockParamDouble(&mock, "amount")
    testing.expect_value(t, amount, 0.75)
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_MOTION, 0.5, 0, 0), OFX_STAT_OK)
    amount, _, _, _ = OfxMockParamDouble(&mock, "amount")
    testing.expect_value(t, amount, 0.25)
    testing.expect_value(t, mock.redraws, redraws + 2)
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_UP, 0.5, 0, 0), OFX_STAT_OK)
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_MOTION, 2, 0, 0), OFX_STAT_REPLY_DEFAULT)
    amount, _, _, _ = OfxMockParamDouble(&mock, "amount")
    testing.expect_value(t, amount, 0.25)                                                          // after pen up the motion is ignored

    // The strip at the top: a pen that goes down there scrubs the timeline (bounds 0 to 10 over a picture 2 wide), not amount.
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_DOWN, 1.5, 1.9, 0), OFX_STAT_OK)
    testing.expect_value(t, mock.time, 7.5)
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_MOTION, 0.2, 0.1, 0), OFX_STAT_OK)    // the pen left the strip but the drag goes on
    testing.expect_value(t, mock.time, 1)
    amount, _, _, _ = OfxMockParamDouble(&mock, "amount")
    testing.expect_value(t, amount, 0.25)
    testing.expect_value(t, mock.goto_count, 2)
    testing.expect_value(t, OfxMockOverlayPen(&mock, OFX_INTERACT_ACTION_PEN_UP, 0.2, 0.1, 0), OFX_STAT_OK)
    testing.expect_value(t, OfxMockOverlayDraw(&mock, 0), OFX_STAT_OK)
    testing.expect_value(t, mock.draws[4].points[0].x, 0.2)                                         // the marker follows the time of the host
    mock.time = 0
    testing.expect_value(t, OfxMockOverlayDraw(&mock, 0), OFX_STAT_OK)
    testing.expect_value(t, mock.draws[1].points[0].x, 0.5)

    // The time domain: the plug-in says its first and last frame.
    domain_in, domain_out: OfxMockSet
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_GET_TIME_DOMAIN, rawptr(effect), OfxMockSetHandle(&domain_in), OfxMockSetHandle(&domain_out)), OFX_STAT_OK)
    first, first_found := OfxMockGetDouble(&domain_out, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 0)
    last, last_found := OfxMockGetDouble(&domain_out, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 1)
    testing.expect(t, first_found && last_found && first == 0 && last == 20)

    // The render pipeline questions of a host before a render: region of definition, regions of interest, frames needed.
    pipeline_in, pipeline_out: OfxMockSet
    OfxMockSetDouble(&pipeline_in, OFX_PROP_TIME, 3)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_GET_FRAMES_NEEDED, rawptr(effect), OfxMockSetHandle(&pipeline_in), OfxMockSetHandle(&pipeline_out)), OFX_STAT_OK)
    for i in 0 ..< 2 {
        v, found := OfxMockGetDouble(&pipeline_out, OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX + "Source", i)
        testing.expect(t, found && v == 3)
    }
    for v, i in ([4]f64{0, 0, 1, 1}) { OfxMockSetDouble(&pipeline_in, OFX_IMAGE_EFFECT_PROP_REGION_OF_INTEREST, v, i) }
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_GET_REGIONS_OF_INTEREST, rawptr(effect), OfxMockSetHandle(&pipeline_in), OfxMockSetHandle(&pipeline_out)), OFX_STAT_OK)
    for v, i in ([4]f64{0, 0, 1, 1}) {
        got, found := OfxMockGetDouble(&pipeline_out, OFX_IMAGE_CLIP_PROP_ROI_PREFIX + "Source", i)
        testing.expect(t, found && got == v)
    }
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_GET_REGION_OF_DEFINITION, rawptr(effect), OfxMockSetHandle(&pipeline_in), OfxMockSetHandle(&pipeline_out)), OFX_STAT_OK)
    for v, i in ([4]f64{0, 0, 2, 2}) {          // the source image of the test is 2 x 2
        got, found := OfxMockGetDouble(&pipeline_out, OFX_IMAGE_EFFECT_PROP_REGION_OF_DEFINITION, i)
        testing.expect(t, found && got == v)
    }

    // A host without an image for the clip: the plug-in reports the failure and gives back what it took.
    mock.images_used = 0
    testing.expect(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)) == OFX_STAT_FAILED)

    testing.expect_value(t, OfxPluginAction(plugin, "OfxActionUnknownToThePlugin"), OFX_STAT_REPLY_DEFAULT)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_UNLOAD), OFX_STAT_OK)
}

// The plug-in found by the scanner: a folder of bundles is searched and the binary of a bundle loads.
// Brightness smooths its animation with the integral of the host: gain keyed 0 at 0, 4 at 5, 0 at 10 peaks at 4; averaged over
// a window of 2 around the peak it is 3.6.
@(test)
test_a_plugin_averages_an_animation_with_the_integral_of_the_host :: proc(t: ^testing.T) {
    source: string = #directory + "example_brightness"
    binary: string = fmt.tprintf("%sbrightness_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }
    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    if plugin == nil { testing.fail_now(t) }
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &mock.host), OFX_STAT_OK)
    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, rawptr(effect)), OFX_STAT_OK)
    in_args: OfxMockSet
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), OfxMockSetHandle(&in_args)), OFX_STAT_OK)

    // A string parameter both ways: the plug-in reads "label" and writes it to "echo".
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    echo, echo_found := OfxMockParamText(&mock, "echo")
    testing.expect(t, echo_found && echo == "Odin")
    testing.expect(t, OfxMockParamSetText(&mock, "label", "Hello"))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    echo, echo_found = OfxMockParamText(&mock, "echo")
    testing.expect(t, echo_found && echo == "Hello")

    // The label "help" is a command: the plug-in asks for a dialog, the host answers with the dialog action and the user data it was given.
    OfxMockDialogReset()
    _, pending := OfxMockDialogTake()
    testing.expect(t, !pending)
    testing.expect(t, OfxMockParamSetText(&mock, "label", "help"))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    user_data, requested := OfxMockDialogTake()
    testing.expect(t, requested && user_data == rawptr(effect))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DIALOG, user_data), OFX_STAT_OK)
    testing.expect_value(t, string(mock.message_type), "OfxMessageMessage")
    testing.expect(t, strings.has_prefix(OfxMockMessage(&mock), "Brightness: gain multiplies"))
    testing.expect_value(t, OfxMockRedrawNotes(), 1)
    testing.expect(t, OfxMockParamSetText(&mock, "label", "Hello"))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, rawptr(effect)), OFX_STAT_OK)
    _, extra := OfxMockDialogTake()
    testing.expect(t, !extra)                                                  // other labels ask for nothing

    source_pixels: [1][4]f32 = {{1, 0.5, 0, 1}}
    output_pixels: [1][4]f32
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, 1, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 1, 1, 16, OFX_BIT_DEPTH_FLOAT))
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 5)
    for v, i in ([4]c.int{0, 0, 1, 1}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    testing.expect(t, OfxMockParamKey(&mock, "gain", 0, 0))
    testing.expect(t, OfxMockParamKey(&mock, "gain", 5, 4))
    testing.expect(t, OfxMockParamKey(&mock, "gain", 10, 0))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, output_pixels[0][0], 4)             // no smoothing: the value at the time (red 1 * 4)

    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, 1, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 1, 1, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "smooth", 2))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect(t, abs(output_pixels[0][0] - 3.6) < 1e-5)
    testing.expect(t, abs(output_pixels[0][1] - 1.8) < 1e-5)
}

// The NTSC plug-in: its parameters come from the table of controls, a render makes a flat picture noisy and moves its color, the same seed gives the same picture and another does not.
@(test)
test_the_ntsc_plugin_describes_its_controls_and_renders_a_repeatable_picture :: proc(t: ^testing.T) {
    source: string = #directory + "example_ntsc"
    binary: string = fmt.tprintf("%sntsc_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }
    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    if plugin == nil { testing.fail_now(t) }
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &mock.host), OFX_STAT_OK)
    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, rawptr(effect)), OFX_STAT_OK)
    in_args: OfxMockSet
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), OfxMockSetHandle(&in_args)), OFX_STAT_OK)
    seed, seed_found := OfxMockParamInt(&mock, "random_seed")
    testing.expect(t, seed_found && seed == 0, "the seed parameter is there")
    vhs, vhs_found := OfxMockParamInt(&mock, "vhs")
    testing.expect(t, vhs_found && vhs == 1, "a switch is a boolean that is on")
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)

    width, height :: 40, 16
    source_pixels: [height][width][4]f32
    for y in 0 ..< height { for x in 0 ..< width { source_pixels[y][x] = {0.6, 0.4, 0.3, 1} } }
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 2)
    for v, i in ([4]c.int{0, 0, width, height}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    render :: proc(t: ^testing.T, mock: ^OfxMockHost, plugin: ^OfxPlugin, effect: OfxImageEffectHandle, args: ^OfxMockSet, input: ^[height][width][4]f32) -> (output: [height][width][4]f32) {
        mock.images_used = 0
        testing.expect(t, OfxMockSetClipImage(mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(input), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect(t, OfxMockSetClipImage(mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&output), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(args)), OFX_STAT_OK)
        return
    }
    first := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    again := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    testing.expect(t, first == again, "the same seed and frame give the same picture")
    // the host offers 4 threads here: the plug-in works the rows in bands on them, other numbers of threads must give the same picture
    for cpus in ([?]c.uint{1, 2, 7, 16}) {
        OfxMockThreadsStats().cpus = cpus
        testing.expect(t, render(t, &mock, plugin, effect, &render_args, &source_pixels) == first, "the picture does not depend on the number of host threads")
    }
    OfxMockThreadsStats().cpus = 4
    changed: bool
    for y in 0 ..< height { for x in 0 ..< width {
        for k in 0 ..< 3 { value: f32 = first[y][x][k]; testing.expect(t, value == value && abs(value) < 100, "finite") ; if abs(value - source_pixels[y][x][k]) > 0.01 { changed = true } }
        testing.expect_value(t, first[y][x][3], f32(1))
    } }
    testing.expect(t, changed, "the effect changes the picture")
    // an interlaced camera also takes the frame before; a host with one still picture hands out the same pixels for it. Every image has to be given back all the same: a host has a limit
    // (the editor stopped rendering for good after a handful of renders of such a look).
    sets_before: int = mock.sets_used
    OfxMockParamSetInts(&mock, "camera", 1)
    for fields in ([2]c.int{2, 3}) {                                    // woven, blended
        OfxMockParamSetInts(&mock, "camera_fields", fields)
        for _ in 0 ..< 20 { _ = render(t, &mock, plugin, effect, &render_args, &source_pixels) }
    }
    testing.expect_value(t, mock.sets_used, sets_before)
    OfxMockParamSetInts(&mock, "camera", 0)
    OfxMockParamSetInts(&mock, "camera_fields", 0)
    // half float clips: the same picture as float clips of the same values, up to the precision of a half
    half_in: [height][width][4]f16
    half_out: [height][width][4]f16
    for y in 0 ..< height { for x in 0 ..< width { for k in 0 ..< 4 { half_in[y][x][k] = f16(source_pixels[y][x][k]) } } }
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(&half_in), width, height, width * 8, OFX_BIT_DEPTH_HALF))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&half_out), width, height, width * 8, OFX_BIT_DEPTH_HALF))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    worst: f32
    for y in 0 ..< height { for x in 0 ..< width { for k in 0 ..< 4 { worst = max(worst, abs(f32(half_out[y][x][k]) - first[y][x][k])) } } }
    testing.expectf(t, worst < 0.01, "the half float render is the float render within the precision of a half (largest difference %v)", worst)
    // an alpha only clip is a matte: it goes through the effect as a grey picture and comes back as its luma
    matte_in: [height][width]f32
    matte_out: [height][width]f32
    for y in 0 ..< height { for x in 0 ..< width { matte_in[y][x] = 0.2 + 0.6 * f32(x) / width } }
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(&matte_in), width, height, width * 4, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_ALPHA))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&matte_out), width, height, width * 4, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_ALPHA))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    matte_changed: bool
    for y in 0 ..< height { for x in 0 ..< width {
        testing.expect(t, matte_out[y][x] == matte_out[y][x] && abs(matte_out[y][x]) < 100, "the matte is finite")
        if abs(matte_out[y][x] - matte_in[y][x]) > 0.005 { matte_changed = true }
    } }
    testing.expect(t, matte_changed, "the effect changes a matte")
    // YUVA clips (U and V centred on 0 in floats): a grey picture stays grey, and the picture matches the RGB render of the same colours
    yuva_in: [height][width][4]f32
    yuva_out: [height][width][4]f32
    for y in 0 ..< height { for x in 0 ..< width {
        luma: f32 = 0.299 * 0.6 + 0.587 * 0.4 + 0.114 * 0.3
        yuva_in[y][x] = {luma, (0.3 - luma) / 1.772, (0.6 - luma) / 1.402, 1}
    } }
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(&yuva_in), width, height, width * 16, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_YUVA))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&yuva_out), width, height, width * 16, OFX_BIT_DEPTH_FLOAT, OFX_IMAGE_COMPONENT_YUVA))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    yuva_worst: f32
    for y in 0 ..< height { for x in 0 ..< width {
        luma, cb, cr: f32 = yuva_out[y][x][0], yuva_out[y][x][1], yuva_out[y][x][2]
        r, g, b: f32 = luma + 1.402 * cr, luma - 0.344136 * cb - 0.714136 * cr, luma + 1.772 * cb
        yuva_worst = max(yuva_worst, abs(r - first[y][x][0]), abs(g - first[y][x][1]), abs(b - first[y][x][2]))
        testing.expect_value(t, yuva_out[y][x][3], f32(1))
    } }
    testing.expectf(t, yuva_worst < 0.01, "a YUVA render is the RGB render of the same colours (largest difference %v)", yuva_worst)
    // the host asks for the lower field only: the other rows of the output stay as they were
    mock.images_used = 0
    field_out: [height][width][4]f32
    for y in 0 ..< height { for x in 0 ..< width { field_out[y][x] = {-7, -7, -7, -7} } }
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(&source_pixels), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&field_out), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
    OfxMockSetString(&render_args, OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, OFX_IMAGE_FIELD_LOWER)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    for y in 0 ..< height {
        // image row y is row y of the buffer: the lower field is the even rows
        testing.expect_value(t, field_out[y][3][0] == -7, y & 1 == 1)
    }
    OfxMockSetString(&render_args, OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, OFX_IMAGE_FIELD_NONE)
    // wide pixels change the horizontal filtering
    mock.images_used = 0
    wide_out: [height][width][4]f32
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(&source_pixels), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&wide_out), width, height, width * 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipPixelAspect(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, 2))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect(t, wide_out != first, "the pixel aspect ratio of the clip changes the picture")
    testing.expect(t, OfxMockParamSetInts(&mock, "random_seed", 5))
    other := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    testing.expect(t, other != first, "another seed gives another picture")
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESTROY_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_UNLOAD), OFX_STAT_OK)
}

// The Scanlines example: dark rows every `period` rows counted from the top, a softness that mixes the rows around, the same picture for any number of host threads.
@(test)
test_the_scanlines_plugin_darkens_rows_the_same_on_any_number_of_threads :: proc(t: ^testing.T) {
    source: string = #directory + "example_scanlines"
    binary: string = fmt.tprintf("%sscanlines_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }
    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    if plugin == nil { testing.fail_now(t) }
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &mock.host), OFX_STAT_OK)
    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, rawptr(effect)), OFX_STAT_OK)
    in_args: OfxMockSet
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), OfxMockSetHandle(&in_args)), OFX_STAT_OK)

    ROWS :: 8
    source_pixels: [ROWS][1][4]f32
    for r in 0 ..< ROWS { source_pixels[r][0] = {0.8, 0.8, 0.8, 1} }
    source_pixels[3][0] = {0, 0, 0, 1}                                        // a black row among the grey ones
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 0)
    for v, i in ([4]c.int{0, 0, 1, ROWS}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    render :: proc(t: ^testing.T, mock: ^OfxMockHost, plugin: ^OfxPlugin, effect: OfxImageEffectHandle, args: ^OfxMockSet, input: ^[ROWS][1][4]f32) -> (output: [ROWS][1][4]f32) {
        mock.images_used = 0
        testing.expect(t, OfxMockSetClipImage(mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, rawptr(input), 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect(t, OfxMockSetClipImage(mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, rawptr(&output), 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(args)), OFX_STAT_OK)
        return
    }
    // every second row counted from the top is dark: the top row of the picture is the last row of the buffer, so the buffer rows 6, 4, 2 and 0 are the dark ones (period 2, row 1 from the top first)
    testing.expect(t, OfxMockParamSetDoubles(&mock, "darkness", 0.5))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "softness", 0))
    testing.expect(t, OfxMockParamSetInts(&mock, "period", 2))
    plain := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    for r in 0 ..< ROWS {
        from_top: int = ROWS - 1 - r
        expected: f32 = source_pixels[r][0][0] * (0.5 if from_top % 2 == 1 else 1)
        testing.expectf(t, abs(plain[r][0][0] - expected) < 1e-6 && plain[r][0][3] == 1, "row %d: %v, expected %v", r, plain[r][0], expected)
    }
    // the bands go to the threads of the host: any number of them gives the same picture
    for cpus in ([?]c.uint{1, 2, 3, 8}) {
        OfxMockThreadsStats().cpus = cpus
        testing.expect(t, render(t, &mock, plugin, effect, &render_args, &source_pixels) == plain, "the picture does not depend on the number of host threads")
    }
    OfxMockThreadsStats().cpus = 4
    // another period: every fourth row from the top (rows 3 and 7 from the top, the buffer rows 4 and 0)
    testing.expect(t, OfxMockParamSetInts(&mock, "period", 4))
    fourth := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    for r in 0 ..< ROWS {
        from_top: int = ROWS - 1 - r
        expected: f32 = source_pixels[r][0][0] * (0.5 if from_top % 4 == 3 else 1)
        testing.expectf(t, abs(fourth[r][0][0] - expected) < 1e-6, "period 4, row %d: %v, expected %v", r, fourth[r][0][0], expected)
    }
    testing.expect(t, OfxMockParamSetInts(&mock, "period", 2))
    // softness 1 with no darkness: every row is the mean of the rows around it (the ends repeat themselves)
    testing.expect(t, OfxMockParamSetDoubles(&mock, "darkness", 0))
    testing.expect(t, OfxMockParamSetDoubles(&mock, "softness", 1))
    soft := render(t, &mock, plugin, effect, &render_args, &source_pixels)
    testing.expect(t, abs(soft[3][0][0] - 0.8) < 1e-6, "the black row is mixed with the grey rows around it")
    testing.expect(t, abs(soft[2][0][0] - 0.4) < 1e-6, "a grey row next to the black one gets half of it")
    testing.expect(t, abs(soft[0][0][0] - 0.8) < 1e-6, "the edge row repeats itself")
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_UNLOAD), OFX_STAT_OK)
}

// OFX_PLUGIN_PATH entries come first, in order, empty parts are skipped, and the standard folder of the platform is always last.
// Only this test touches the variable, tests of a package run side by side.
@(test)
test_plugin_folders_follow_the_environment_and_end_with_the_standard_one :: proc(t: ^testing.T) {
    separator: string = ";" when ODIN_OS == .Windows else ":"
    old, had := os.lookup_env("OFX_PLUGIN_PATH", context.allocator)
    defer {
        if had { _ = os.set_env("OFX_PLUGIN_PATH", old) } else { _ = os.unset_env("OFX_PLUGIN_PATH") }
        delete(old)
    }
    _ = os.set_env("OFX_PLUGIN_PATH", fmt.tprintf("one%s%stwo%s", separator, separator, separator))
    folders := OfxPluginFolders()
    defer OfxBundlePathsDelete(folders)
    testing.expect_value(t, len(folders), 3)
    if len(folders) == 3 {
        testing.expect_value(t, folders[0], "one")
        testing.expect_value(t, folders[1], "two")
        testing.expect(t, len(folders[2]) > 0)
    }

    _ = os.unset_env("OFX_PLUGIN_PATH")
    plain := OfxPluginFolders()
    defer OfxBundlePathsDelete(plain)
    testing.expect_value(t, len(plain), 1)
}

@(test)
test_the_scanner_finds_bundles_and_their_plugins_load :: proc(t: ^testing.T) {
    source: string = #directory + "example_invert"
    root: string = fmt.tprintf("%sscan_test", #directory)
    _ = os.remove_all(root)
    defer os.remove_all(root)
    bundle: string = fmt.tprintf("%s/vendor/Invert.ofx.bundle", root)
    binary: string = OfxBundleBinaryPath(bundle, context.temp_allocator)
    testing.expect(t, (os.exists(fmt.tprintf("%s/Contents", bundle)) || os.make_directory_all(fmt.tprintf("%s/Contents", bundle)) == nil))
    when ODIN_OS == .Windows { testing.expect(t, (os.exists(fmt.tprintf("%s/Contents/Win64", bundle)) || os.make_directory_all(fmt.tprintf("%s/Contents/Win64", bundle)) == nil)) }
    else when ODIN_OS == .Darwin { testing.expect(t, (os.exists(fmt.tprintf("%s/Contents/MacOS", bundle)) || os.make_directory_all(fmt.tprintf("%s/Contents/MacOS", bundle)) == nil)) }
    else { testing.expect(t, (os.exists(fmt.tprintf("%s/Contents/Linux-x86-64", bundle)) || os.make_directory_all(fmt.tprintf("%s/Contents/Linux-x86-64", bundle)) == nil)) }
    // A bundle without a binary, and a folder that is no bundle, are not listed.
    testing.expect(t, (os.exists(fmt.tprintf("%s/vendor/Empty.ofx.bundle/Contents", root)) || os.make_directory_all(fmt.tprintf("%s/vendor/Empty.ofx.bundle/Contents", root)) == nil))

    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }

    found: [dynamic]string = OfxFindBundles(root)
    defer OfxBundlePathsDelete(found)
    testing.expect_value(t, len(found), 1)
    if len(found) != 1 { return }
    testing.expect(t, strings.has_suffix(found[0], "Invert.ofx"))

    library, ok := OfxLibraryLoad(found[0])
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    testing.expect_value(t, OfxLibraryCount(&library), 1)

    folders: [dynamic]string = OfxPluginFolders()
    defer OfxBundlePathsDelete(folders)
    testing.expect(t, len(folders) >= 1)
    testing.expect(t, len(OfxFindBundles("does/not/exist", context.temp_allocator)) == 0)
}

// The demo is a host and a plug-in in one run: it builds the plug-in as a bundle, scans, loads, describes and renders.
@(test)
test_the_demo_host_builds_loads_and_renders_the_plugin :: proc(t: ^testing.T) {
    exe: string = fmt.tprintf("%sdemo_test%s", #directory, ".exe" when ODIN_OS == .Windows else ".bin")
    state, output, error_output, err := os.process_exec({command = {"odin", "run", fmt.tprintf("%sdemo_host", #directory), "-strict-style", "-vet", fmt.tprintf("-out:%s", exe)}}, context.allocator)
    defer delete(output)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "the demo failed: %s", string(error_output))
    text: string = string(output)
    testing.expect(t, strings.contains(text, "label     Invert"))
    testing.expect(t, strings.contains(text, "render    OK"))
    testing.expect(t, strings.contains(text, "red   out 1.00 0.86 0.71 0.57 0.43 0.29 0.14 0.00"))
}

// Brightness splits its render over the threads the host offers, with a job in memory of the host and a mutex: the result is the
// same for any number of threads, even more threads than rows, and everything is given back.
@(test)
test_a_plugin_splits_its_render_over_the_threads_of_the_host :: proc(t: ^testing.T) {
    source: string = #directory + "example_brightness"
    binary: string = fmt.tprintf("%sbrightness_threads_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }
    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    if plugin == nil { testing.fail_now(t) }

    OfxMockThreadsReset()
    stats: ^OfxMockThreadStats = OfxMockThreadsStats()
    mock: OfxMockHost
    OfxMockHostInit(&mock)
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &mock.host), OFX_STAT_OK)
    effect: OfxImageEffectHandle = OfxMockEffectHandle(&mock)
    in_args: OfxMockSet
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), OfxMockSetHandle(&in_args)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    testing.expect(t, OfxMockParamSetDoubles(&mock, "gain", 2))

    ROWS :: 6
    source_pixels: [ROWS][4]f32
    output_pixels: [ROWS][4]f32
    for y in 0 ..< ROWS { source_pixels[y] = {f32(y) * 0.1, 0.25, 0.5, 1} }
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 0)
    for v, i in ([4]c.int{0, 0, 1, ROWS}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    for cpus in ([3]c.uint{3, 1, 8}) {
        stats.cpus = cpus
        output_pixels = {}
        mock.images_used = 0
        testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
        locks: int = stats.mutex_locks
        testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
        testing.expect_value(t, stats.last_threads, cpus)
        testing.expect_value(t, stats.mutex_locks - locks, int(cpus))       // every thread reported its rows once
        testing.expect_value(t, stats.live, 0)                              // the job was freed
        testing.expect_value(t, stats.mutexes, 0)                           // and the mutex destroyed
        for y in 0 ..< ROWS {
            testing.expect_value(t, output_pixels[y][0], source_pixels[y][0] * 2)
            testing.expect_value(t, output_pixels[y][3], 1)
        }
    }
    testing.expect(t, stats.peak >= 100)                                    // the job came from the arena of the host

    // The tone curve is a parametric parameter: identity at first (checked above), then a bend at the middle set by the host.
    testing.expect(t, OfxMockCurveSet(&mock, "curve", 0, {{0, 0}, {0.5, 0.25}, {1, 1}}))
    output_pixels = {}
    mock.images_used = 0
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    for expected, y in ([ROWS]f32{0, 0.1, 0.2, 0.4, 0.7, 1.0}) {            // gain 2 gives 0, 0.2 ... 1.0 and the curve bends it
        testing.expect(t, abs(output_pixels[y][0] - expected) < 1e-5)
    }
    testing.expect_value(t, output_pixels[2][3], 1)                          // alpha is left alone

    // A new instance copies the label to echo again (it changed while there was none), and a sequence of the old instance does not go on.
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESTROY_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_ERR_BAD_HANDLE)
    testing.expect(t, OfxMockParamSetText(&mock, "label", "Reborn"))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, rawptr(effect)), OFX_STAT_OK)
    reborn, found := OfxMockParamText(&mock, "echo")
    testing.expect(t, found && reborn == "Reborn")
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)

    // A sequence render: the table of the curve is asked for once (257 values) when the sequence begins, not once a frame; the same
    // five frames outside of a sequence ask for it every time. The pictures are the same.
    first_frame: [ROWS]f32
    for y in 0 ..< ROWS { first_frame[y] = output_pixels[y][0] }
    reads: int = OfxMockCurveReads()
    for _ in 0 ..< 5 { testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK) }
    testing.expect_value(t, OfxMockCurveReads() - reads, 5 * 257)
    reads = OfxMockCurveReads()
    output_pixels = {}
    frames, sequence_status := OfxRenderSequence(plugin, effect, 0, 4, 1, &render_args)
    testing.expect_value(t, sequence_status, OFX_STAT_OK)
    testing.expect_value(t, frames, 5)
    testing.expect_value(t, OfxMockCurveReads() - reads, 257)
    for y in 0 ..< ROWS { testing.expect_value(t, output_pixels[y][0], first_frame[y]) }
    // After the end action the plug-in builds its own table again.
    reads = OfxMockCurveReads()
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, OfxMockCurveReads() - reads, 257)
    // A render that fails ends the sequence there, the end action still comes (a following render is not stuck in the sequence).
    mock.images_used = 0                                                    // no clips: the render cannot fetch an image
    frames, sequence_status = OfxRenderSequence(plugin, effect, 0, 4, 1, &render_args)
    testing.expect(t, OfxFailed(sequence_status))
    testing.expect_value(t, frames, 0)
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockSetClipImage(&mock, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
    testing.expect(t, OfxMockCurveSet(&mock, "curve", 0, {{0, 0}, {0.5, 0.5}, {1, 1}}))      // the curve changed meanwhile: a stale table would show
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    for y in 0 ..< ROWS { testing.expect(t, abs(output_pixels[y][0] - source_pixels[y][0] * 2) < 1e-5) }
}

// Two hosts (two effect instances) share one loaded plug-in: each keeps its own parameters, curve table, sequence and label, destroying
// one leaves the other running, and the pool of instances is fixed: one more than it holds fails instead of growing.
@(test)
test_two_instances_of_one_plugin_do_not_share_state :: proc(t: ^testing.T) {
    source: string = #directory + "example_brightness"
    binary: string = fmt.tprintf("%sbrightness_instances_test.%s", #directory, dynlib.LIBRARY_FILE_EXTENSION)
    state, _, error_output, err := os.process_exec({command = {"odin", "build", source, "-build-mode:dll", "-strict-style", "-vet", fmt.tprintf("-out:%s", binary)}}, context.allocator)
    defer delete(error_output)
    testing.expectf(t, err == nil && state.exit_code == 0, "building the plug-in failed: %s", string(error_output))
    if err != nil || state.exit_code != 0 { return }
    library, ok := OfxLibraryLoad(binary)
    testing.expect(t, ok)
    if !ok { return }
    defer OfxLibraryUnload(&library)
    plugin: ^OfxPlugin = OfxLibraryPlugin(&library, 0)
    if plugin == nil { testing.fail_now(t) }

    OfxMockThreadsReset()
    HOSTS :: 6
    hosts: [HOSTS]^OfxMockHost
    for i in 0 ..< HOSTS {
        hosts[i] = new(OfxMockHost)
        OfxMockHostInit(hosts[i])
    }
    defer { for host in hosts { free(host) } }
    testing.expect_value(t, OfxPluginSetHost(&library, plugin, &hosts[0].host), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_LOAD), OFX_STAT_OK)
    in_args: OfxMockSet
    effects: [HOSTS]rawptr
    for host, i in hosts {
        effects[i] = rawptr(OfxMockEffectHandle(host))
        testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESCRIBE, effects[i]), OFX_STAT_OK)
        testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, effects[i], OfxMockSetHandle(&in_args)), OFX_STAT_OK)
    }
    a, b := hosts[0], hosts[1]
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, effects[0]), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, effects[1]), OFX_STAT_OK)

    ROWS :: 3
    source_pixels: [ROWS][4]f32 = {{0.1, 0.2, 0.3, 1}, {0.2, 0.2, 0.3, 1}, {0.3, 0.2, 0.3, 1}}
    output_a, output_b: [ROWS][4]f32
    render_args: OfxMockSet
    OfxMockSetDouble(&render_args, OFX_PROP_TIME, 0)
    for v, i in ([4]c.int{0, 0, 1, ROWS}) { OfxMockSetInt(&render_args, OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    for host, i in ([2]^OfxMockHost{a, b}) {
        output: ^[ROWS][4]f32 = &output_a if i == 0 else &output_b
        testing.expect(t, OfxMockSetClipImage(host, OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source_pixels, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
        testing.expect(t, OfxMockSetClipImage(host, OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, output, 1, ROWS, 16, OFX_BIT_DEPTH_FLOAT))
    }
    testing.expect(t, OfxMockParamSetDoubles(a, "gain", 2))
    testing.expect(t, OfxMockParamSetDoubles(b, "gain", 0.5))
    testing.expect(t, OfxMockCurveSet(a, "curve", 0, {{0, 0}, {0.5, 0.1}, {1, 1}}))        // a bends the curve, b keeps the identity
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[0], OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[1], OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    for y in 0 ..< ROWS {
        testing.expect(t, abs(output_b[y][0] - source_pixels[y][0] * 0.5) < 1e-5)             // b: gain 0.5 and no bend
        testing.expect(t, output_a[y][0] < source_pixels[y][0] * 2 - 0.01 || y == 0)         // a: gain 2 and the bend darkens the middle
    }

    // a is in a sequence (its table is cached), b renders on its own: b must still read its own curve.
    sequence: OfxMockSet
    OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 0, 0)
    OfxMockSetDouble(&sequence, OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 2, 1)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_BEGIN_SEQUENCE_RENDER, effects[0], OfxMockSetHandle(&sequence)), OFX_STAT_OK)
    reads: int = OfxMockCurveReads()
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[0], OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, OfxMockCurveReads() - reads, 0)                                   // from the table of the sequence
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[1], OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    testing.expect_value(t, OfxMockCurveReads() - reads, 257)                                 // b is not in the sequence of a
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_END_SEQUENCE_RENDER, effects[0], OfxMockSetHandle(&sequence)), OFX_STAT_OK)

    // The label of each instance goes to its own echo.
    testing.expect(t, OfxMockParamSetText(a, "label", "Alpha"))
    testing.expect(t, OfxMockParamSetText(b, "label", "Beta"))
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, effects[0]), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_INSTANCE_CHANGED, effects[1]), OFX_STAT_OK)
    echo_a, found_a := OfxMockParamText(a, "echo")
    echo_b, found_b := OfxMockParamText(b, "echo")
    testing.expect(t, found_a && echo_a == "Alpha" && found_b && echo_b == "Beta")

    // Destroying a leaves b running; the freed place is taken by the next instance, and the pool (4) is fixed.
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESTROY_INSTANCE, effects[0]), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[0], OfxMockSetHandle(&render_args)), OFX_STAT_ERR_BAD_HANDLE)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_IMAGE_EFFECT_ACTION_RENDER, effects[1], OfxMockSetHandle(&render_args)), OFX_STAT_OK)
    for i in 2 ..< 5 { testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, effects[i]), OFX_STAT_OK) }   // b, and these: 4 in use
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, effects[5]), OFX_STAT_ERR_MEMORY)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_DESTROY_INSTANCE, effects[2]), OFX_STAT_OK)
    testing.expect_value(t, OfxPluginAction(plugin, OFX_ACTION_CREATE_INSTANCE, effects[5]), OFX_STAT_OK)                          // a place came free
}
