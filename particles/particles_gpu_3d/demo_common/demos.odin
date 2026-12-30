package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d install their GPU drawer and start them,
// demo_common_test.odin plays their scripts headless (no drawer there: the particles live, nothing is drawn).

import kit "../../../demo_kit"

// `-define:PARTICLES_MEASURE=true`: the measurement of a frame at high counts instead (demo_measure.odin)
PARTICLES_MEASURE :: #config(PARTICLES_MEASURE, false)

// `-define:PARTICLES_SMOKE_MEASURE=true`: the effects with sixteen fires, timed with the smoke in the half resolution pass and at full size
// (demo_effects.odin, `smoke_measure_script`; with `-define:DEMO_VSYNC=false`)
PARTICLES_SMOKE_MEASURE :: #config(PARTICLES_SMOKE_MEASURE, false)

when PARTICLES_MEASURE {
    demos: []kit.Demo = {demo_measure}
} else when PARTICLES_SMOKE_MEASURE {
    demos: []kit.Demo = {demo_smoke_measure}
} else {
    demos: []kit.Demo = {demo_effects, demo_scene}
}
