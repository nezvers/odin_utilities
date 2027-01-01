#+build js
package demo_common

// A page has no folder of styles: the demos keep their own theme (the native build reads `current.style`, demo_style.odin)

import ui_default "../default_style"
import kit "../../demo_kit"

demoStyleBegin :: proc(painter: ^ui_default.Painter, kit_ctx: ^kit.Context) {}
