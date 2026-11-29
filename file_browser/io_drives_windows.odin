#+build windows
package file_browser

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
    GetLogicalDrives :: proc() -> u32 ---
}

// The logical drives that exist (a bit per letter): no stat of each letter, so a drive without a disk does not make the dialog wait.
@(private)
osDrives :: proc(user: rawptr, out: ^Drives) {
    mask: u32 = GetLogicalDrives()
    for letter in 0 ..< 26 {
        if mask & (1 << u32(letter)) == 0 { continue }
        name: [3]u8 = {u8('A' + letter), ':', '\\'}
        DrivesAdd(out, string(name[:]))
    }
}
