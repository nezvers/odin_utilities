#+build !js
package demo_kit

// The settings of the tests that open windows: `test_settings.default.txt` (committed, good anywhere) and `test_settings.txt` (git ignored, the settings of this machine, a key there wins).
// A line is `key: value`, text after # is a comment. The older local file `monitor.txt` (the first line is the display) still counts as the monitor when nothing else names one.

import "core:os"
import "core:strings"
import "core:testing"

TEST_SETTINGS_LOCAL :: "test_settings.txt"
TEST_SETTINGS_DEFAULT :: "test_settings.default.txt"

// The value of `key`, "" when no file says it. `folder` is the demo_kit folder (default: the one of this source).
TestSetting :: proc(key: string, folder: string = #directory) -> string {
    for name in ([2]string{TEST_SETTINGS_LOCAL, TEST_SETTINGS_DEFAULT}) {
        data, err := os.read_entire_file(strings.concatenate({folder, "/", name}, context.temp_allocator), context.temp_allocator)
        if err != nil { continue }
        if value, found := testSettingIn(string(data), key); found && value != "" { return value }
    }
    if key == "monitor" {
        if data, err := os.read_entire_file(strings.concatenate({folder, "/monitor.txt"}, context.temp_allocator), context.temp_allocator); err == nil {
            line: string = string(data)
            if end: int = strings.index_byte(line, '\n'); end >= 0 { line = line[:end] }
            return strings.trim_space(line)
        }
    }
    return ""
}

// A boolean setting: true for true, yes, on and 1; `fallback` when nothing is set
TestSettingOn :: proc(key: string, fallback: bool, folder: string = #directory) -> bool {
    value: string = strings.to_lower(TestSetting(key, folder), context.temp_allocator)
    switch value {
    case "": return fallback
    case "true", "yes", "on", "1": return true
    }
    return false
}

testSettingIn :: proc(text: string, key: string) -> (value: string, found: bool) {
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        content: string = line
        if hash: int = strings.index_byte(content, '#'); hash >= 0 { content = content[:hash] }
        colon: int = strings.index_byte(content, ':')
        if colon < 0 || strings.trim_space(content[:colon]) != key { continue }
        return strings.trim_space(content[colon + 1:]), true
    }
    return "", false
}

@(test)
test_a_setting_is_read_from_text :: proc(t: ^testing.T) {
    text :: "# comment\nmonitor: BenQ # the desk\nwake_screen:\nother: 1\n"
    value, found := testSettingIn(text, "monitor")
    testing.expect(t, found && value == "BenQ", "the value stops at the comment")
    value, found = testSettingIn(text, "wake_screen")
    testing.expect(t, found && value == "", "an empty value is found as empty")
    _, found = testSettingIn(text, "missing")
    testing.expect(t, !found, "a missing key is not found")
}
