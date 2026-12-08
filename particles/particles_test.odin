#+build !js
package particles

import "core:testing"

// --- Tests ---

@(test)
test_particle_frames_over_lifetime :: proc(t: ^testing.T) {
    frames: [4]vec2 = {{0, 0}, {8, 0}, {16, 0}, {24, 0}}
    particle: Particle = {tex_pos = frames[:], frame_time = 1, active = true}              // lives for one second

    UpdateFrames(&particle, 0.1)
    testing.expect_value(t, particle.image_index, 0)
    UpdateFrames(&particle, 0.2)
    testing.expect_value(t, particle.image_index, 1)
    UpdateFrames(&particle, 0.6)
    testing.expect_value(t, particle.image_index, 3)
    testing.expect_value(t, particle.active, true)

    UpdateFrames(&particle, 0.2)                                                           // past the end of the life
    testing.expect_value(t, particle.active, false)
    testing.expect(t, particle.time < 1, "the time wraps back")
}

@(test)
test_particle_shorter_lifetime :: proc(t: ^testing.T) {
    frames: [2]vec2 = {{0, 0}, {8, 0}}
    particle: Particle = {tex_pos = frames[:], frame_time = 4, active = true}              // a quarter of a second
    UpdateFrames(&particle, 0.1)
    testing.expect_value(t, particle.image_index, 0)
    UpdateFrames(&particle, 0.1)
    testing.expect_value(t, particle.image_index, 1)
    UpdateFrames(&particle, 0.1)
    testing.expect_value(t, particle.active, false)
}
