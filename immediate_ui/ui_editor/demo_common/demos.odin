#+build !js
package demo_common

// The editor as a program over the demo kit, with the scripts that use it as a person does. demo_raylib and demo_karl2d start it on their framework, demo_common_test.odin plays the
// scripts headless.

import kit "../../../demo_kit"
import ui_kit "../../kit"

demos: []kit.Demo = {demo_editor}

// Whatever the input is, no frame may have a problem (storage that runs out, two widgets with one id, ...)
@(private = "file")
rules: []kit.Step = {kit.Never(ui_kit.PROBLEM_EVENT, "no frame has a problem (ui.UiProblems)")}

@(init)
demoRules :: proc "contextless" () {
    for &demo in demos { demo.rules = rules }
}
