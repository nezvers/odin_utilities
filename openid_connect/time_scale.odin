#+build windows, linux, darwin, freebsd, openbsd, netbsd
package oidc

import "base:runtime"
import wait_for "../timed_wait"
import "core:testing"
import "core:time"

// A device that is slower than the one the timeouts were chosen on: ODIN_SLOW=3 makes them three times as long. Read once, when the program starts.
@(init)
time_scale_init :: proc "contextless" () {
    context = runtime.default_context()
    TimeScale = wait_for.Scale()
}

// ============================================================ tests

// The timeouts of the requests follow ODIN_SLOW (a slower device needs more time for the same thing)
@(test)
test_the_timeout_of_a_request_follows_the_time_scale :: proc(t: ^testing.T) {
    testing.expect_value(t, TimeScale, wait_for.Scale())                      // the program picked up the environment variable
    testing.expect_value(t, timeoutScaled(15 * time.Second, 1), 15 * time.Second)
    testing.expect_value(t, timeoutScaled(15 * time.Second, 4), 60 * time.Second)
    testing.expect_value(t, timeoutScaled(15 * time.Second, 0.5), 15 * time.Second)
    testing.expect_value(t, requestTimeout(), timeoutScaled(HTTP_TIMEOUT, wait_for.Scale()))
}
