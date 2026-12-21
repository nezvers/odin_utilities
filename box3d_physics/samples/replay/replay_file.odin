#+build !js
package box3d_sample_replay

import "core:os"

// The bytes of REPLAY_FILE, nil when it cannot be read. The caller frees them.
read_recording :: proc() -> []u8 {
    data, err := os.read_entire_file(REPLAY_FILE, context.allocator)
    if err != nil {
        return nil
    }
    return data
}
