package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_splats, demo_scene}

// `-define:SPLATS_MEASURE=true`: the splat demo's script swapped for one that times the draw on the graphics card (render + GPU between
// two syncs) at the whole garden and compares it with the CPU reference (demo_splats.odin, `measure_script`; with
// `-define:DEMO_TEST=true -define:DEMO_VSYNC=false`)
SPLATS_MEASURE :: #config(SPLATS_MEASURE, false)

// The style of the controls can save and load its files (a store the demo never opens); random play may take it
RANDOM_ALLOWS :: "immediate_ui/default_style"
