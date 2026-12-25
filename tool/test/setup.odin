// `--setup`: what a machine without the compiled vendor libraries has to build before it can test the given packages, so that a run of a few
// packages on GitHub does not build libraries nothing of them uses (.github/workflows/all_packages.yml). It follows the imports of the
// packages and of their own tools (`<package>/tool/...`, which their tests may build), not of their demos. A test that builds a package from elsewhere is not
// seen: it then fails loudly at the missing library.
package main

import "core:strings"
import "core:testing"

// "stb miniaudio box2d box3d lld" (any of them), or "none". No `dirs`: every package. box3d is the C library of box3d_physics (its
// `tool/build_lib`, git ignored on every system: without it every package that imports the bindings stops at their #panic).
setupNeeds :: proc(packages: map[string]^Package, dirs: []string) -> string {
    seen: map[string]bool
    stb, miniaudio, box2d, box3d, lld: bool
    waiting: [dynamic]string
    for dir in packages {
        if len(dirs) == 0 {
            append(&waiting, dir)
            continue
        }
        for wanted in dirs {
            if dir == wanted || strings.has_prefix(dir, strings.concatenate({wanted, "/tool/"}, context.temp_allocator)) {
                append(&waiting, dir)
            }
        }
    }
    for len(waiting) > 0 {
        dir: string = pop(&waiting)
        if dir in seen { continue }
        seen[dir] = true
        if dir == "karl2d" || strings.has_prefix(dir, "karl2d/") {
            // not part of the repository, so its imports are not scanned
            stb, miniaudio, box2d = true, true, true
            continue
        }
        // wasm-ld: the tests of these link programs for the web
        lld ||= strings.has_prefix(dir, "web_build") || strings.has_prefix(dir, "browser_extension")
        // its web object needs wasm-ld, and the web guard of tool/test builds the bindings for js_wasm32
        if dir == BOX3D_BINDINGS { box3d, lld = true, true }
        found: ^Package = packages[dir] or_else nil
        if found == nil { continue }
        for library in found.vendor {
            stb ||= strings.has_prefix(library, "vendor:stb")
            miniaudio ||= library == "vendor:miniaudio"
            box2d ||= library == "vendor:box2d"
        }
        for imported in found.imports { append(&waiting, imported) }
    }
    words: [dynamic]string
    if stb { append(&words, "stb") }
    if miniaudio { append(&words, "miniaudio") }
    if box2d { append(&words, "box2d") }
    if box3d { append(&words, "box3d") }
    if lld { append(&words, "lld") }
    if len(words) == 0 { return "none" }
    return strings.join(words[:], " ")
}

BOX3D_BINDINGS :: "box3d_physics/box3d"

@(test)
SetupNeedsTest :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    packages: map[string]^Package
    add :: proc(packages: ^map[string]^Package, dir: string, vendor: []string = nil, imports: []string = nil) {
        found: ^Package = new(Package)
        found.dir = dir
        for library in vendor { append(&found.vendor, library) }
        for imported in imports { append(&found.imports, imported) }
        packages[dir] = found
    }
    add(&packages, "net")
    add(&packages, "chat", imports = {"net"})
    add(&packages, "chat/tool/view", imports = {"draw"})
    add(&packages, "net/demo", imports = {"physics"})
    add(&packages, "draw", vendor = {"vendor:stb/truetype", "vendor:raylib"})
    add(&packages, "physics", vendor = {"vendor:box2d"})
    add(&packages, "game", imports = {"karl2d"})
    add(&packages, "web_build")
    add(&packages, "site", imports = {"web_build"})
    add(&packages, "sound", vendor = {"vendor:miniaudio"})
    add(&packages, BOX3D_BINDINGS)
    add(&packages, "box3d_physics/samples/stacking", imports = {BOX3D_BINDINGS})
    testing.expect_value(t, setupNeeds(packages, {"net"}), "none")                   // its demo is not built by its tests
    testing.expect_value(t, setupNeeds(packages, {"chat"}), "stb")                  // through its tool
    testing.expect_value(t, setupNeeds(packages, {"net", "physics", "sound"}), "miniaudio box2d")
    testing.expect_value(t, setupNeeds(packages, {"game"}), "stb miniaudio box2d")
    testing.expect_value(t, setupNeeds(packages, {"site"}), "lld")
    testing.expect_value(t, setupNeeds(packages, {"box3d_physics/samples/stacking"}), "box3d lld")
    testing.expect_value(t, setupNeeds(packages, {}), "stb miniaudio box2d box3d lld")
}
