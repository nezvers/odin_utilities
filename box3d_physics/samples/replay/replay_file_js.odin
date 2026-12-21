#+build js
package box3d_sample_replay

// The browser has no file system: a recording is embedded when BOX3D_REPLAY_FILE names one at build time, else there is none.
// A copy, so that the caller frees it like the native one.
read_recording :: proc() -> []u8 {
    when REPLAY_FILE != "" {
        embedded: string = #load(REPLAY_FILE)
        data: []u8 = make([]u8, len(embedded))
        copy(data, transmute([]u8)embedded)
        return data
    } else {
        return nil
    }
}
