#+build js
package demo_common

// A page has no /proc and no system calls to look at its own computer: only the made up device is there.

import kit "../../demo_kit"

demos: []kit.Demo = {demo_simulated}
