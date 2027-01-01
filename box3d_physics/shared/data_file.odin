#+build !js
package box3d_shared

import "core:os"
import "core:path/slashpath"
import "core:strings"

// used on Android only
_ :: slashpath
_ :: strings

// Reads a file of the sample data (box3d_physics/data) with the allocator of the caller. The web build has no file system, see data_file_js.odin.
ReadDataFile :: proc(path: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    // in an APK the data folder is packed at its path from the checkout's root (`/android_asset/box3d_physics/data/...`, phone_files.txt of the demo), not at the absolute path it was built with
    when ODIN_PLATFORM_SUBTARGET == .Android {
        root: string = slashpath.clean(#directory + "../../", context.temp_allocator)
        clean: string = slashpath.clean(path, context.temp_allocator)
        if strings.has_prefix(clean, root) && len(clean) > len(root) + 1 {
            packed, packed_err := os.read_entire_file(strings.concatenate({"/android_asset", clean[len(root):]}, context.temp_allocator), allocator)
            if packed_err == nil { return packed, true }
        }
    }
    bytes, err := os.read_entire_file(path, allocator)
    if err != nil {
        return nil, false
    }
    return bytes, true
}
