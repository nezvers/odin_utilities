#+build !js
package ui_karl2d

import "core:testing"
import "../../karl2d"

@(test)
test_an_edge_on_the_center_of_a_pixel_is_moved_off_it :: proc(t: ^testing.T) {
    testing.expect_value(t, offCenter(10), 10)
    testing.expect_value(t, offCenter(10.25), 10.25)
    testing.expect_value(t, offCenter(10.5), 10.46875)
    testing.expect_value(t, offCenter(10.51), 10.53125)
    testing.expect_value(t, offCenter(-3.5), -3.53125)
}

// A program with previews that come and go does not run out of numbers
@(test)
test_the_number_of_a_texture_is_used_again_after_it_was_given_back :: proc(t: ^testing.T) {
    handle :: proc(i: int) -> karl2d.Texture {
        texture: karl2d.Texture
        texture.idx = type_of(texture.idx)(i + 1)
        return texture
    }
    for i in 0 ..< TEXTURE_SLOTS { testing.expect_value(t, TextureRegister(handle(i)), u32(i + 1)) }
    testing.expect_value(t, TextureRegister(handle(100)), 0)
    testing.expect_value(t, TextureRegister(handle(4)), 5)
    TextureUnregister(5)
    TextureUnregister(0)
    TextureUnregister(1000)
    testing.expect_value(t, TextureRegister(handle(9)), 10)          // one that is there keeps its own number
    testing.expect_value(t, TextureRegister(handle(100)), 5)
    for i in 0 ..< TEXTURE_SLOTS { TextureUnregister(u32(i + 1)) }
}
