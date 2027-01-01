// Whether Windows asked the person about the firewall because of a program that a tool started. A test program that listens on all interfaces makes Windows ask once per program
// path, and a test has a new path every run: the person gets a window each time, on top of their work. Windows writes its blocking rules at the moment it asks (seen 2027-01-01
// with the question still open), not when it is answered, so a tool can tell right after the run and fail.
package firewall_asked

import "core:strings"
import "core:testing"
import pc "../../../process_capture"

RULES_KEY :: `HKLM\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules`

// The programs with a firewall rule whose path holds `part` (written with backslashes), each once, in the temp allocator. Nothing on other systems. Takes about 60 ms.
Programs :: proc(part: string) -> []string {
    if ODIN_OS != .Windows { return nil }
    _, stdout, _, err := pc.Exec({command = {"reg", "query", RULES_KEY, "/f", part, "/d"}}, context.temp_allocator)
    if err != nil { return nil }
    return programsParse(string(stdout), part)
}

// Those of `after` that are not in `before` (an old rule stays for ever, and a process id in a path comes back one day)
New :: proc(before: []string, after: []string) -> []string {
    found: [dynamic]string
    found.allocator = context.temp_allocator
    for program in after { if !holds(before, program) { append(&found, program) } }
    return found[:]
}

@(private)
holds :: proc(list: []string, text: string) -> bool {
    for entry in list { if strings.equal_fold(entry, text) { return true } }
    return false
}

@(private)
programsParse :: proc(text: string, part: string) -> []string {
    found: [dynamic]string
    found.allocator = context.temp_allocator
    wanted: string = strings.to_lower(part, context.temp_allocator)
    for line in strings.split_lines(text, context.temp_allocator) {
        at: int = strings.index(line, "|App=")
        if at < 0 { continue }
        program: string = line[at + len("|App="):]
        if end := strings.index_byte(program, '|'); end >= 0 { program = program[:end] }
        if strings.contains(strings.to_lower(program, context.temp_allocator), wanted) && !holds(found[:], program) { append(&found, program) }
    }
    return found[:]
}

@(test)
test_the_programs_windows_asked_about_are_read_from_its_rules :: proc(t: ^testing.T) {
    RULES :: `
HKEY_LOCAL_MACHINE\SYSTEM\X\FirewallRules
    TCP Query User{C0B1}C:\temp\run_7\a_test.exe    REG_SZ    v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|App=C:\temp\run_7\a_test.exe|Name=a_test.exe|
    UDP Query User{3B20}C:\temp\run_7\a_test.exe    REG_SZ    v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=17|App=C:\temp\RUN_7\a_test.exe|Name=a_test.exe|
    {77}    REG_SZ    v2.10|Action=Allow|App=C:\other.exe|Desc=run_7|

End of search: 3 match(es) found.
`
    programs: []string = programsParse(RULES, `run_7\`)
    testing.expect_value(t, len(programs), 1)
    testing.expect_value(t, programs[0], `C:\temp\run_7\a_test.exe`)
    testing.expect_value(t, len(New({`c:\temp\run_7\a_test.exe`}, programs)), 0)
    testing.expect_value(t, len(New(nil, programs)), 1)
    testing.expect_value(t, len(Programs("no_program_has_this_name_5d1c")), 0)
}
