package demo_common

import kit "../../demo_kit"

// the measure plays the Scene demo alone
when R_MEASURE {
    demos: []kit.Demo = {demo_scene}
} else {
    demos: []kit.Demo = {demo_renderers, demo_scene}
}
