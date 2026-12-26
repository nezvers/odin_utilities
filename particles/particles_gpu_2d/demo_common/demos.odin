package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d install their GPU drawer and start them,
// demo_common_test.odin plays their scripts headless (no drawer there: the particles live, nothing is drawn).

import kit "../../../demo_kit"

// Filled by buildScript (demo_dust.odin): the script is chosen at start (desktop or browser)
demos: [1]kit.Demo
