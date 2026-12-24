package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_splats}

// The style of the controls can save and load its files (a store the demo never opens); random play may take it
RANDOM_ALLOWS :: "immediate_ui/default_style"
