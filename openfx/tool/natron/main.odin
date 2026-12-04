// Renders the NTSC plug-in in a real host, Natron, and checks the pictures: the effect changes the picture, the same seed gives the same picture, another seed another one, the picture follows the frame number, and a switch, a choice and a number set by the host change it.
// `odin run tool/natron` from the openfx folder. It builds the plug-in into `bundles_natron/Ntsc.ofx.bundle`, runs NatronRenderer with OFX_PLUGIN_PATH on that folder and
// reads the PNG files back. Without Natron it says so and ends with 3 (set NATRON_RENDERER to the path of NatronRenderer to use another install).
package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:slice"
import "core:strings"
import ofx "../.."

SCRIPT :: `import NatronEngine
app = app1
out = r"%s"
wheel = app.createNode("net.sf.openfx.ColorWheel")
def write(name, source, frame=1):
    w = app.createNode("fr.inria.openfx.WriteOIIO")
    w.getParam("filename").setValue(out + "/" + name + ".png")
    w.connectInput(0, source)
    app.render(w, frame, frame)
def ntsc(seed, **values):
    n = app.createNode("org.odin_utilities.openfx.ntsc")
    n.connectInput(0, wheel)
    n.getParam("random_seed").setValue(seed)
    for name in values:
        n.getParam(name).setValue(values[name])
    return n
write("plain", wheel)
write("seed0", ntsc(0))
write("seed0_again", ntsc(0))
write("seed3", ntsc(3))
moving = ntsc(0)
for frame in (1, 2, 3):
    write("frame" + str(frame), moving, frame)
write("no_vhs", ntsc(0, vhs=False))
write("demodulation", ntsc(0, chroma_demodulation=4))
write("edge_wave", ntsc(0, vhs_edge_wave_intensity=10.0))
quit()
`

main :: proc() {
    root: string = strings.trim_suffix(#directory, "/tool/natron/")
    renderer: string = findRenderer()
    if renderer == "" {
        fmt.println("skipped: NatronRenderer was not found (install Natron or set NATRON_RENDERER)")
        os.exit(3)          // the code tool/test reads as "no such program on this machine": not a failure
    }
    bundles: string = fmt.tprintf("%s/bundles_natron", root)
    out: string = fmt.tprintf("%s/natron_out", root)
    log: string
    binary: string = ofx.OfxBuildPluginBundle(fmt.tprintf("%s/example_ntsc", root), fmt.tprintf("%s/Ntsc.ofx.bundle", bundles), &log)
    if binary == "" {
        fmt.eprintfln("building the plug-in failed: %s", log)
        os.exit(1)
    }
    for name in ([?]string{"plain", "seed0", "seed0_again", "seed3", "frame1", "frame2", "frame3", "no_vhs", "demodulation", "edge_wave"}) { _ = os.remove(fmt.tprintf("%s/%s.png", out, name)) }       // a picture of an earlier run must not pass
    if !os.exists(out) { _ = os.make_directory_all(out) }
    script_path: string = fmt.tprintf("%s/natron_script.py", out)
    if err := os.write_entire_file(script_path, transmute([]u8)fmt.tprintf(SCRIPT, out)); err != nil {
        fmt.eprintfln("cannot write %s", script_path)
        os.exit(1)
    }
    _ = os.set_env("OFX_PLUGIN_PATH", windowsPath(bundles))
    state, stdout, stderr, err := os.process_exec({command = {renderer, "-t", script_path}}, context.allocator)
    // Natron 2.5.0 for Windows crashes while it shuts down (also with no plug-in of ours loaded, even after os._exit), so the exit code says nothing: the pictures do
    if err != nil {
        fmt.eprintfln("NatronRenderer could not be started: %v", err)
        os.exit(1)
    }
    defer { delete(stdout); delete(stderr) }
    if state.exit_code != 0 { fmt.printfln("(NatronRenderer ended with exit code %d, its crash at shutdown is known)", state.exit_code) }

    plain, seed0, again, seed3 := load(out, "plain"), load(out, "seed0"), load(out, "seed0_again"), load(out, "seed3")
    frame1, frame2, frame3 := load(out, "frame1"), load(out, "frame2"), load(out, "frame3")
    no_vhs, demodulation, edge_wave := load(out, "no_vhs"), load(out, "demodulation"), load(out, "edge_wave")
    ok: bool = plain != nil && seed0 != nil && again != nil && seed3 != nil && frame1 != nil && frame2 != nil && frame3 != nil && no_vhs != nil && demodulation != nil && edge_wave != nil
    if !ok {
        fmt.eprintfln("Natron did not write all the pictures:\n%s", string(stdout))
        os.exit(1)
    }
    checks: int
    fail: bool
    check :: proc(condition: bool, text: string, checks: ^int, fail: ^bool) {
        checks^ += 1
        fmt.printfln("%s  %s", "ok  " if condition else "FAIL", text)
        if !condition { fail^ = true }
    }
    check(len(plain) == len(seed0) && len(seed0) > 0, "same size as the source", &checks, &fail)
    check(!slice.equal(plain, seed0), "the effect changes the picture", &checks, &fail)
    check(slice.equal(seed0, again), "the same seed gives the same picture", &checks, &fail)
    check(!slice.equal(seed0, seed3), "another seed gives another picture", &checks, &fail)
    check(slice.equal(seed0, frame1), "frame 1 of a sequence is the picture of that frame alone", &checks, &fail)
    check(!slice.equal(frame1, frame2) && !slice.equal(frame2, frame3), "the noise follows the frame number", &checks, &fail)
    // a value the host writes into a parameter reaches the plug-in: a switch, a choice and a number each change the picture
    check(!slice.equal(seed0, no_vhs), "a switch (vhs off) changes the picture", &checks, &fail)
    check(!slice.equal(seed0, demodulation), "a choice (another demodulation filter) changes the picture", &checks, &fail)
    check(!slice.equal(seed0, edge_wave), "a number (edge wave intensity) changes the picture", &checks, &fail)
    delete(no_vhs); delete(demodulation); delete(edge_wave)
    delete(frame1); delete(frame2); delete(frame3)
    delete(plain); delete(seed0); delete(again); delete(seed3)
    if fail { os.exit(1) }
    fmt.printfln("all %d checks passed in Natron", checks)
}

windowsPath :: proc(path: string) -> string {
    when ODIN_OS == .Windows { result, _ := strings.replace_all(path, "/", "\\", context.temp_allocator); return result }
    return path
}

findRenderer :: proc() -> string {
    if path, found := os.lookup_env("NATRON_RENDERER", context.temp_allocator); found && os.exists(path) { return path }
    when ODIN_OS == .Windows {
        candidates: [2]string
        if local, found := os.lookup_env("LOCALAPPDATA", context.temp_allocator); found { candidates[0] = fmt.tprintf("%s/Programs/Natron/bin/NatronRenderer.exe", local) }
        candidates[1] = "C:/Program Files/Natron/bin/NatronRenderer.exe"
        for candidate in candidates { if candidate != "" && os.exists(candidate) { return candidate } }
        return ""
    } else {
        for candidate in ([?]string{"/usr/bin/NatronRenderer", "/opt/Natron2/bin/NatronRenderer", "/Applications/Natron.app/Contents/MacOS/NatronRenderer"}) {
            if os.exists(candidate) { return candidate }
        }
        return ""
    }
}

// The pixels of a PNG written by Natron (nil when it is missing or cannot be read)
load :: proc(folder, name: string) -> []u8 {
    path: string = fmt.tprintf("%s/%s.png", folder, name)
    picture, err := png.load_from_file(path, {.alpha_add_if_missing})
    if err != nil || picture == nil {
        fmt.eprintfln("cannot read %s (%v)", path, err)
        return nil
    }
    defer image.destroy(picture)
    return slice.clone(picture.pixels[:])
}
