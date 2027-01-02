// The page scripts of the browser stage: the input scripts of a library's demos played in its web page (`demo_kit/tool/web -- <library> --scripts`).
// Loading a page proves a start only; the rendering page once failed a check of its script (a parity check after the model drop, which a page
// cannot do) and nothing noticed until the scripts were played by hand (2026-12-26).
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// What every page is built and played with: a change here can break any page, and playing all of them takes half an hour, so a few that
// reach different parts are played (2D drawing and the ui widgets, the 3D layer with mouse look, sound)
PAGE_MACHINERY :: [?]string{"demo_kit", "web_build", "web_file_server", "browser_automation"}
PAGE_SAMPLE :: [?]string{"tilemap", "first_person_controller", "sound_effects"}

// The libraries whose page scripts a run plays: every page with --all; else the page of each library that has a changed package in its folder
// (not the libraries that import it: their own desktop scripts and random play run for them), and PAGE_SAMPLE when the page machinery changed
pageScriptLibraries :: proc(changed: []string, all: bool) -> []string {
    pages: []string = webPages()
    if all { return pages }
    chosen: [dynamic]string
    for dir in changed {
        for library in pages {
            if (dir == library || strings.has_prefix(dir, library) && strings.has_prefix(dir[len(library):], "/")) && !slice.contains(chosen[:], library) {
                append(&chosen, library)
            }
        }
        for machinery in PAGE_MACHINERY {
            if dir != machinery && !(strings.has_prefix(dir, machinery) && strings.has_prefix(dir[len(machinery):], "/")) { continue }
            for library in PAGE_SAMPLE {
                if !slice.contains(chosen[:], library) { append(&chosen, library) }
            }
        }
    }
    slice.sort(chosen[:])
    return chosen[:]
}

// The libraries that have a demo page, as `demo_kit/tool/web -- --list` says: a demo_common on the web list whose demos.odin is not desktop only
webPages :: proc() -> []string {
    data, err := os.read_entire_file(WEB_LIST, context.allocator)
    if err != nil { return nil }
    found: [dynamic]string
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        directory: string = strings.trim_space(line)
        if !strings.has_suffix(directory, "/demo_common") { continue }
        demos, demos_err := os.read_entire_file(fmt.tprintf("%s/demos.odin", directory), context.temp_allocator)
        if demos_err == nil && !strings.has_prefix(string(demos), "#+build !js") { append(&found, strings.trim_suffix(directory, "/demo_common")) }
    }
    return found[:]
}

// One check per page, so that a failed line names its page
runPageScripts :: proc(run_all: ^BrowserRun) {
    for library in pageScriptLibraries(run_all.changed, run_all.all) {
        if !os.exists(library) { fmt.printfln("skip browser scripts %s: %s is not checked out", library, library); continue }
        if !runBrowserCheck(fmt.tprintf("scripts %s", library), {"odin", "run", "demo_kit/tool/web", "--", library, "--scripts"}, "") { run_all.failures += 1 }
    }
}

@(test)
test_page_scripts_follow_the_changed_libraries :: proc(t: ^testing.T) {
    // the lists live as long as the run of the tool; here they go with the test
    context.allocator = context.temp_allocator
    defer free_all(context.temp_allocator)
    pages: []string = webPages()
    if !slice.contains(pages, "tilemap") || !slice.contains(pages, "spatial/navmesh") {
        fmt.println("SKIPPED: run from odin_utilities, the web list is read from there")
        return
    }
    expect_pages :: proc(t: ^testing.T, changed: []string, want: []string) {
        got: []string = pageScriptLibraries(changed, false)
        testing.expectf(t, slice.equal(got, want), "%v gave %v, want %v", changed, got, want)
    }
    expect_pages(t, {"box3d_physics/glue_karl2d", "box3d_physics"}, {"box3d_physics"})
    expect_pages(t, {"spatial/navmesh/demo_common"}, {"spatial/navmesh"})
    // a name that only starts like a library is another folder
    expect_pages(t, {"tilemap_extra"}, {})
    expect_pages(t, {"demo_kit/glue_karl2d"}, {"first_person_controller", "sound_effects", "tilemap"})
    expect_pages(t, {"immediate_ui"}, {"immediate_ui"})      // its demos build for the web since the touch work
    testing.expect(t, len(pageScriptLibraries(nil, true)) == len(pages))
}
