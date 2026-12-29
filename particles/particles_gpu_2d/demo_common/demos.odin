package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d install their GPU drawer and start them,
// demo_common_test.odin plays their scripts headless (no drawer there: the particles live, nothing is drawn).

import kit "../../../demo_kit"

// `-define:PARTICLES_GLINT_MEASURE=true`: the dust demo's script swapped for one that times 8 000 still glints drawn trimmed and over
// their whole frames (demo_dust.odin, `glint_measure_script`; with `-define:DEMO_TEST=true -define:DEMO_VSYNC=false`)
PARTICLES_GLINT_MEASURE :: #config(PARTICLES_GLINT_MEASURE, false)

// Filled by buildScript (demo_dust.odin): the script is chosen at start (desktop or browser)
demos: [1]kit.Demo
