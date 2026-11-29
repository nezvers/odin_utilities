package demo_common

// The demos of this library, written once against the demo kit: demo_raylib and demo_karl2d only start them on their framework,
// demo_common_test.odin plays their scripts headless.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_sfx}

// The volume of the damage effect: the web page shows it to the click-through that drags its slider
DamageVolume :: proc() -> f32 {
    return damage_volume()
}
