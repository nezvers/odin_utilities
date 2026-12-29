#+build !js
// Makes a folder and every folder above it that is missing, also where `os.make_directory_all` fails. The standard one opens `/` and every folder below it before it makes the next
// one, and an Android app may not open `/data`: it answers Permission_Denied for a folder that is there or could be made. Here a level is made when it is not there, one at a time.
package dirs

import "core:os"
import "core:testing"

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

@(test)
DirsMakeTest :: proc(t: ^testing.T) {
    temp, temp_error := os.temp_dir(context.temp_allocator)
    testing.expect_value(t, temp_error, nil)
    root: string = os.join_path({temp, "odin_utilities_make_directories_test"}, context.temp_allocator) or_else ""
    os.remove_all(root)
    defer os.remove_all(root)
    deep: string = os.join_path({root, "a", "b", "c"}, context.temp_allocator) or_else ""
    testing.expect_value(t, DirsMake(deep), nil)
    testing.expect(t, os.is_dir(deep), "every level was made")
    testing.expect_value(t, DirsMake(deep), nil)            // there already
    testing.expect_value(t, DirsMake(root), nil)
    file: string = os.join_path({root, "file.txt"}, context.temp_allocator) or_else ""
    when ODIN_OS != .Windows {
        private: string = os.join_path({root, "p", "q"}, context.temp_allocator) or_else ""
        testing.expect_value(t, DirsMake(private, {.Read_User, .Write_User, .Execute_User}), nil)
        info, info_error := os.stat(private, context.temp_allocator)
        testing.expect_value(t, info_error, nil)
        testing.expect(t, info.mode & {.Read_Group, .Write_Group, .Read_Other, .Write_Other} == {}, "no access for group and others")
    }
    testing.expect_value(t, os.write_entire_file(file, "x"), nil)
    testing.expect(t, DirsMake(os.join_path({file, "below"}, context.temp_allocator) or_else "") != nil, "a file is no folder to make one in")
}
