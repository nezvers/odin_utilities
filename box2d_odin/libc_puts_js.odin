#+build js
// Box2D's web object calls C's `puts` (clang turns a plain printf into it) and Odin's `vendor:libc-shim`, which vendor:box2d brings along, does not
// have it: without this the page stops while loading with `LinkError ... "env" "puts"`. Found by loading the demo in a browser (2026-12-08); a build
// alone does not show it. Remove when the shim has it (the link will then report the symbol twice).
package box2d_odin

import "base:runtime"
import "core:fmt"

@(require, export, link_name = "puts")
puts :: proc "c" (text: cstring) -> i32 {
    context = runtime.default_context()
    fmt.println(text)
    return 0
}
