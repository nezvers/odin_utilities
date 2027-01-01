package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless. A page has no /proc and no system calls to look at its own computer: only the made up device is there.

import kit "../../demo_kit"

when ODIN_OS == .JS {
    demos: []kit.Demo = {demo_simulated}
} else {
    demos: []kit.Demo = {demo_simulated, demo_computer}
}
