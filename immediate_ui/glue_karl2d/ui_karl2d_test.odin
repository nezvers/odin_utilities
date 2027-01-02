#+build !js
package ui_karl2d

import "core:testing"

@(test)
test_an_edge_on_the_center_of_a_pixel_is_moved_off_it :: proc(t: ^testing.T) {
    testing.expect_value(t, offCenter(10), 10)
    testing.expect_value(t, offCenter(10.25), 10.25)
    testing.expect_value(t, offCenter(10.5), 10.46875)
    testing.expect_value(t, offCenter(10.51), 10.53125)
    testing.expect_value(t, offCenter(-3.5), -3.53125)
}
