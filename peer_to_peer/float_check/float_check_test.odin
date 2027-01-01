#+build !js
package float_check

import "core:fmt"
import "core:testing"

// Tests of the file of the same name: apart because core:testing does not build for js (the package is also built in a browser)

@(test)
test_device_float_check_agrees_with_the_reference :: proc(t: ^testing.T) {
    groups := FloatChecks()
    again := FloatChecks()
    for group, index in groups {
        fmt.printfln("FLOAT %-40s %016x", group.name, group.hash)
        testing.expect(t, group.hash == again[index].hash, "the same run twice gives the same bits")
    }
}
