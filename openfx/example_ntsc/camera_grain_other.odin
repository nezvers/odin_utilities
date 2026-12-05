#+build !amd64
package ntsc

// No wide kernel on this target: `grainNoise` makes every sample with the scalar loop
grainNoiseWide :: proc(state: u64, out: []f32) -> int {
    return 0
}
