// Makes a folder and every folder above it that is missing, also where `os.make_directory_all` fails. The standard one opens `/` and every folder below it before it makes the next
// one, and an Android app may not open `/data`: it answers Permission_Denied for a folder that is there or could be made. Here a level is made when it is not there, one at a time.
package dirs

import "core:os"

// `path` and every missing folder above it, each made with `perm` (the system default folder mode when not given; a folder that was there keeps its own). nil when the folder is there afterwards (also when it was before). Both `/` and `\` separate levels.
DirsMake :: proc(path: string, perm := os.Permissions_Default_Directory) -> os.Error {
    if os.exists(path) { return nil }
    for i := 1; i <= len(path); i += 1 {
        if i < len(path) && path[i] != '/' && path[i] != '\\' { continue }
        level: string = path[:i]
        if os.exists(level) { continue }
        if made := os.make_directory(level, perm); made != nil && made != .Exist { return made }
    }
    return nil if os.exists(path) else .Not_Exist
}
