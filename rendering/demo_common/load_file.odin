#+build !js
package demo_common

import "base:runtime"
import "core:os"
import "core:path/slashpath"
import "core:strings"

// used on Android only
_ :: slashpath
_ :: strings

// The bytes of a file of the operating system. In an APK the files of the checkout a demo names in `phone_files.txt` are packed at their path from the
// checkout's root (`/android_asset/...`), not at the absolute path the demo was built with.
readFile :: proc(path: string, allocator: runtime.Allocator) -> (bytes: []u8, ok: bool) {
    when ODIN_PLATFORM_SUBTARGET == .Android {
        root: string = slashpath.clean(#directory + "../../", context.temp_allocator)
        clean: string = slashpath.clean(path, context.temp_allocator)
        if strings.has_prefix(clean, root) && len(clean) > len(root) + 1 {
            packed, packed_err := os.read_entire_file(strings.concatenate({"/android_asset", clean[len(root):]}, context.temp_allocator), allocator)
            if packed_err == nil { return packed, true }
        }
    }
    data, err := os.read_entire_file(path, allocator)
    return data, err == nil
}
