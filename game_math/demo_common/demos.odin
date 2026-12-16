package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_jump_height, demo_inertia_spring, demo_spring_damper, demo_chain, demo_viewport, demo_fractal}
