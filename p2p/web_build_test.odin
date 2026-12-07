#+build !js
package p2p

import "core:os"
import "core:testing"

// A page can only use what compiles for the web: this fails as soon as something that needs sockets, threads or `core:os` slips into a shared file.
@(test)
LibraryBuildsForTheWebTest :: proc(t: ^testing.T) {
    state, _, errors, run_error := os.process_exec({command = {"odin", "check", #directory + "demo_web/game", "-target:js_wasm32", "-no-entry-point", "-strict-style", "-vet"}}, context.allocator)
    defer delete(errors)
    testing.expect(t, run_error == nil, "odin could not be run")
    testing.expect(t, state.exit_code == 0, string(errors))     // not state.success: it is always true on Windows
}
