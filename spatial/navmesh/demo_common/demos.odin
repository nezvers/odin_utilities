package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless.

import kit "../../../demo_kit"

// The async demo needs threads, which the browser has not
when ODIN_OS == .JS {
    demos: []kit.Demo = {demo_bake, demo_agents, demo_editor, demo_tiles, demo_flat, demo_obstacles}
} else {
    demos: []kit.Demo = {demo_bake, demo_agents, demo_editor, demo_tiles, demo_flat, demo_obstacles, demo_async}
}
