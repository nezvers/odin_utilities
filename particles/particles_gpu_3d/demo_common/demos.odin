package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d install their GPU drawer and start them,
// demo_common_test.odin plays their scripts headless (no drawer there: the particles live, nothing is drawn).

import kit "../../../demo_kit"

// `-define:PARTICLES_MEASURE=true`: the measurement of a frame at high counts instead (demo_measure.odin)
PARTICLES_MEASURE :: #config(PARTICLES_MEASURE, false)

when PARTICLES_MEASURE {
    demos: []kit.Demo = {demo_measure}
} else {
    demos: []kit.Demo = {demo_effects}
}
