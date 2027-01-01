#+build !js
package dirs

import "core:os"
import "core:testing"

@(test)
test_device_folders_are_made_one_level_at_a_time :: proc(t: ^testing.T) {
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
