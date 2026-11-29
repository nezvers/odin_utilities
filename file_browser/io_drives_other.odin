#+build !windows
#+build !js
package file_browser

// One root: the dropdown shows "/" so the dialog looks the same everywhere.
@(private)
osDrives :: proc(user: rawptr, out: ^Drives) {
    DrivesAdd(out, "/")
}
