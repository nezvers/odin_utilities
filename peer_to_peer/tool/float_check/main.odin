// Prints the float hashes of this build (see ../../float_check): run it on each machine and build setting, equal lines mean equal bits.
//   odin run peer_to_peer/tool/float_check [-o:speed -microarch:native]
package main

import "core:fmt"
import fc "../../float_check"

main :: proc() {
    for group in fc.FloatChecks() {
        fmt.printfln("FLOAT %-40s %016x", group.name, group.hash)
    }
}
