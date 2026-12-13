package demo_common

// The demos of this library, written once against the demo kit (odin_utilities/demo_kit): shapes, text and input through `kit.Context`.
// demo_raylib and demo_karl2d only start them on their framework, demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_viewer, demo_compare, demo_status}

// For demo_kit/tool/random: the file calls of this package are harmless here: its style package can keep styles in a folder; no demo here makes such a store
RANDOM_ALLOWS :: "immediate_ui/default_style"
