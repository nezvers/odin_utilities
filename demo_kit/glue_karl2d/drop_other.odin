#+build !windows
package demo_kit_karl2d

import kit ".."

// Karl2D reports no dropped files outside of Windows: the backend says so (`drop_supported` stays false)
dropInstall :: proc(backend: ^kit.Backend) -> bool {
    return false
}
