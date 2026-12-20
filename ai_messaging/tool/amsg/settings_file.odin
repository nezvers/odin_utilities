package main

import "core:os"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import serial "../../../binary_serialization"
import ai "../.."

// What the settings page remembers between runs (with the password of the group, readable by this user only), kept with `serial`: a checksummed file with one versioned chunk, so a
// damaged or newer file is dropped instead of half read. The file is used when the program starts with no arguments (with arguments the command
// line is the whole truth); it is written whenever the page is applied.

SETTINGS_TAG :: serial.Tag(0x54534D41)                   // "AMST"
SETTINGS_FILE :: "settings.bin"
SETTINGS_PORTABLE :: "amsg.portable"                     // an empty file beside the program: keep everything in a folder next to it
SETTINGS_OVERRIDE :: "AMSG_CONFIG_DIR"

// A path of two parts (a forward slash works on every system, Windows too); temp memory.
Join :: proc(folder: string, name: string) -> string {
    return fmt.tprintf("%s/%s", folder, name)
}

GROUPS_KEPT :: 8                                         // the groups remembered for completion, newest first

Stored :: struct {
    name, group: string,
    role: u8,
    lan, stun, relay, accept, rejoin, verbose: bool,
    freenet: bool,                                       // bit 64 of the flags byte (older files have it 0)
    groups: [GROUPS_KEPT]string,                         // version 2 of the chunk
    group_count: int,
    agent_choice: u8,                                    // version 3: the model menu of the agent page (0 default, 1..3 Claude Code models, 4 custom)
    agent_command, agent_model: string,                  // of the custom agent
    password: string,                                    // version 4: of `group`
    // version 5: the page "Agents and control" as it was left (`grants`: it was saved at all, else the defaults of the program stay)
    grants: bool,
    control, lend, share, member: string,
    embed_allow, embed_scope, listen: u8,
    agent_all, others_start, prompts_off: bool,          // prompts_off: "Others can send prompts to my agent" is on unless this says otherwise
}

// The folder of the settings, the permissions rules and the history of typed lines: the first that applies of
//  1. `AMSG_CONFIG_DIR` (a package, a container, a test),
//  2. a file `amsg.portable` beside the program: the folder `amsg_settings` there (a program on a stick or in a folder of its own),
//  3. the one the system gives programs: %LocalAppData%\amsg on Windows (Odin's `os.user_config_dir`), ~/Library/Application Support/amsg on macOS, $XDG_CONFIG_HOME/amsg or
//     ~/.config/amsg on Linux and the other Unix systems (Flatpak and Snap point XDG_CONFIG_HOME into their own folder, so they are right too).
// Strings are in `allocator`; "" when there is no place.
SettingsFolder :: proc(allocator := context.temp_allocator) -> string {
    program, program_error := os.get_executable_path(context.temp_allocator)
    portable_dir: string
    if program_error == nil {
        beside: string = program[:max(strings.last_index_byte(program, '/'), strings.last_index_byte(program, '\\'), 0)]
        if os.exists(Join(beside, SETTINGS_PORTABLE)) {
            portable_dir = beside
        }
    }
    config_dir, error := os.user_config_dir(context.temp_allocator)
    return SettingsFolderPick(os.get_env(SETTINGS_OVERRIDE, context.temp_allocator), portable_dir, config_dir if error == nil else "", allocator)
}

// The rule of `SettingsFolder` on its inputs (so it can be tested): the override, the folder of the program when it is portable, the system's folder.
SettingsFolderPick :: proc(override: string, portable_dir: string, config_dir: string, allocator := context.temp_allocator) -> string {
    switch {
    case override != "":
        return strings.clone(override, allocator)
    case portable_dir != "":
        return strings.clone(Join(portable_dir, "amsg_settings"), allocator)
    case config_dir != "":
        return strings.clone(Join(config_dir, "amsg"), allocator)
    }
    return ""
}

StoredBytes :: proc(stored: Stored, buffer: []byte) -> []byte {
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    serial.ChunkBegin(&writer, SETTINGS_TAG, 5)
    serial.WriteString(&writer, stored.name)
    serial.WriteString(&writer, stored.group)
    serial.WriteU8(&writer, stored.role)
    flags: u8
    for value, bit in ([?]bool{stored.lan, stored.stun, stored.relay, stored.accept, stored.rejoin, stored.verbose, stored.freenet}) {
        if value {
            flags |= 1 << u8(bit)
        }
    }
    serial.WriteU8(&writer, flags)
    serial.WriteU8(&writer, u8(min(stored.group_count, GROUPS_KEPT)))
    for i in 0 ..< min(stored.group_count, GROUPS_KEPT) {
        serial.WriteString(&writer, stored.groups[i])
    }
    serial.WriteU8(&writer, stored.agent_choice)
    serial.WriteString(&writer, stored.agent_command)
    serial.WriteString(&writer, stored.agent_model)
    serial.WriteString(&writer, stored.password)
    grant_flags: u8
    for value, bit in ([?]bool{stored.grants, stored.agent_all, stored.others_start, stored.prompts_off}) {
        if value {
            grant_flags |= 1 << u8(bit)
        }
    }
    serial.WriteU8(&writer, grant_flags)
    serial.WriteString(&writer, stored.control)
    serial.WriteString(&writer, stored.lend)
    serial.WriteString(&writer, stored.share)
    serial.WriteString(&writer, stored.member)
    serial.WriteU8(&writer, stored.embed_allow)
    serial.WriteU8(&writer, stored.embed_scope)
    serial.WriteU8(&writer, stored.listen)
    serial.ChunkEnd(&writer)
    return serial.FileEnd(&writer)
}

// The settings in `data` (its strings point into it), false for a file that is damaged, newer or of another kind.
StoredFrom :: proc(data: []byte) -> (stored: Stored, ok: bool) {
    file, _, opened := serial.FileOpen(data)
    if !opened {
        return
    }
    version, payload, found := serial.ChunkFind(file, SETTINGS_TAG)
    if !found || version < 1 || version > 5 {
        return
    }
    stored.name = serial.ReadString(&payload)
    stored.group = serial.ReadString(&payload)
    stored.role = serial.ReadU8(&payload)
    flags: u8 = serial.ReadU8(&payload)
    stored.lan, stored.stun, stored.relay = flags & 1 != 0, flags & 2 != 0, flags & 4 != 0
    stored.accept, stored.rejoin, stored.verbose = flags & 8 != 0, flags & 16 != 0, flags & 32 != 0
    stored.freenet = flags & 64 != 0
    if version >= 2 {
        stored.group_count = min(int(serial.ReadU8(&payload)), GROUPS_KEPT)
        for i in 0 ..< stored.group_count {
            stored.groups[i] = serial.ReadString(&payload)
        }
    }
    if version >= 3 {
        stored.agent_choice = min(serial.ReadU8(&payload), 4)
        stored.agent_command = serial.ReadString(&payload)
        stored.agent_model = serial.ReadString(&payload)
    }
    if version >= 4 {
        stored.password = serial.ReadString(&payload)
    }
    if version >= 5 {
        grant_flags: u8 = serial.ReadU8(&payload)
        stored.grants, stored.agent_all, stored.others_start, stored.prompts_off = grant_flags & 1 != 0, grant_flags & 2 != 0, grant_flags & 4 != 0, grant_flags & 8 != 0
        stored.control = serial.ReadString(&payload)
        stored.lend = serial.ReadString(&payload)
        stored.share = serial.ReadString(&payload)
        stored.member = serial.ReadString(&payload)
        stored.embed_allow = min(serial.ReadU8(&payload), u8(max(ai.EmbedAllow)))
        stored.embed_scope = min(serial.ReadU8(&payload), u8(max(ai.EmbedScope)))
        stored.listen = min(serial.ReadU8(&payload), u8(max(ai.ListenMode)))
    }
    return stored, serial.ReaderOk(&payload) && stored.role <= 2
}

// Reads the file of `SettingsFolder`; strings are copied into `allocator`.
StoredLoad :: proc(allocator := context.allocator) -> (stored: Stored, ok: bool) {
    folder: string = SettingsFolder()
    if folder == "" {
        return
    }
    data, error := os.read_entire_file(Join(folder, SETTINGS_FILE), context.temp_allocator)
    if error != nil {
        return
    }
    stored, ok = StoredFrom(data)
    stored.name = strings.clone(stored.name, allocator)
    stored.group = strings.clone(stored.group, allocator)
    stored.agent_command = strings.clone(stored.agent_command, allocator)
    stored.agent_model = strings.clone(stored.agent_model, allocator)
    stored.password = strings.clone(stored.password, allocator)
    stored.control = strings.clone(stored.control, allocator)
    stored.lend = strings.clone(stored.lend, allocator)
    stored.share = strings.clone(stored.share, allocator)
    stored.member = strings.clone(stored.member, allocator)
    for i in 0 ..< stored.group_count {
        stored.groups[i] = strings.clone(stored.groups[i], allocator)
    }
    return
}

// Writes it whole beside the old one and moves it over, so a crash leaves the old file or the new one.
StoredSave :: proc(stored: Stored) -> bool {
    folder: string = SettingsFolder()
    if folder == "" {
        return false
    }
    if !os.exists(folder) && os.make_directory_all(folder) != nil {
        return false
    }
    buffer: [8192]byte
    bytes: []byte = StoredBytes(stored, buffer[:])
    if bytes == nil {
        return false
    }
    path: string = Join(folder, SETTINGS_FILE)
    part: string = strings.concatenate({path, ".part"}, context.temp_allocator)
    if os.write_entire_file(part, bytes, {.Read_User, .Write_User}) != nil {   // it holds a password
        return false
    }
    return os.rename(part, path) == nil
}

// What of a password goes into the file: one that came from the environment was put there to stay off the disk.
StoredPassword :: proc(password: string) -> string {
    return "" if password == os.get_env("AMSG_PASSWORD", context.temp_allocator) else password
}

// The group and its password, typed while running; everything else in the file stays.
StoredRememberPassword :: proc(group: string, password: string) -> bool {
    if group == "" || StoredPassword(password) == "" {
        return false
    }
    stored, found := StoredLoad(context.temp_allocator)
    if !found {
        stored = {lan = true}
    }
    stored.group, stored.password = group, password
    return StoredSave(stored)
}

// Adds a group to the front of the remembered ones and leaves everything else in the file as it is (no file yet: the usual defaults, the network on).
StoredRememberGroup :: proc(group: string) -> bool {
    if group == "" {
        return false
    }
    stored, found := StoredLoad(context.temp_allocator)
    if !found {
        stored = {lan = true}
    }
    list: [GROUPS_KEPT]string
    count: int = 1
    list[0] = group
    for i in 0 ..< stored.group_count {
        if count < GROUPS_KEPT && stored.groups[i] != group {
            list[count] = stored.groups[i]
            count += 1
        }
    }
    stored.groups, stored.group_count = list, count
    return StoredSave(stored)
}

@(test)
SettingsFolderTest :: proc(t: ^testing.T) {
    testing.expect_value(t, SettingsFolderPick("/pkg/cfg", "/prog", "/home/u/.config"), "/pkg/cfg")
    testing.expect_value(t, SettingsFolderPick("", "/prog", "/home/u/.config"), Join("/prog", "amsg_settings"))
    testing.expect_value(t, SettingsFolderPick("", "", "/home/u/.config"), Join("/home/u/.config", "amsg"))
    testing.expect_value(t, SettingsFolderPick("", "", ""), "")
}

@(test)
StoredTest :: proc(t: ^testing.T) {
    buffer: [1024]byte
    bytes: []byte = StoredBytes({agent_choice = 4, agent_command = "my-agent", agent_model = "m-1", name = "alice", group = "team", role = 1, lan = true, relay = true, verbose = true, groups = {"team", "lab", "", "", "", "", "", ""}, group_count = 2,
        grants = true, control = "bob", lend = "carol", share = "dave", member = "erin", embed_allow = 2, embed_scope = 1, listen = 1, agent_all = true, prompts_off = true}, buffer[:])
    testing.expect(t, bytes != nil)
    stored, ok := StoredFrom(bytes)
    testing.expect(t, ok)
    testing.expect_value(t, stored.name, "alice")
    testing.expect_value(t, stored.group, "team")
    testing.expect_value(t, stored.role, 1)
    testing.expect(t, stored.lan && stored.relay && stored.verbose && !stored.stun && !stored.accept && !stored.rejoin)
    testing.expect_value(t, stored.group_count, 2)
    testing.expect_value(t, stored.groups[1], "lab")
    testing.expect(t, stored.agent_choice == 4 && stored.agent_command == "my-agent" && stored.agent_model == "m-1")
    testing.expect(t, stored.grants && stored.control == "bob" && stored.lend == "carol" && stored.share == "dave" && stored.member == "erin")
    testing.expect(t, stored.embed_allow == 2 && stored.embed_scope == 1 && stored.listen == 1 && stored.agent_all && !stored.others_start && stored.prompts_off)
    // a changed byte, and a file that is cut
    damaged: [1024]byte
    copy(damaged[:], bytes)
    damaged[len(bytes) - 2] ~= 0xff
    _, ok = StoredFrom(damaged[:len(bytes)])
    testing.expect(t, !ok)
    _, ok = StoredFrom(bytes[:len(bytes) - 3])
    testing.expect(t, !ok)
}

@(test)
StoredFileTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)                          // the environment is one for every test thread: the screen test sets it too
    folder: string = Join(os.temp_dir(context.temp_allocator) or_else ".", "amsg_settings_test")
    os.remove_all(folder)
    defer os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)
    defer os.unset_env(SETTINGS_OVERRIDE)
    testing.expect(t, StoredSave({name = "bob", group = "lab", role = 2, accept = true}))
    stored, ok := StoredLoad(context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, stored.name, "bob")
    testing.expect_value(t, stored.group, "lab")
    testing.expect(t, stored.accept && !stored.lan)
    // a group joined later is added to the list and nothing else changes
    testing.expect(t, StoredRememberGroup("lab"))
    testing.expect(t, StoredRememberGroup("camp"))
    testing.expect(t, StoredRememberGroup("lab"))
    stored, ok = StoredLoad(context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, stored.name, "bob")
    testing.expect_value(t, stored.group, "lab")
    testing.expect_value(t, stored.role, 2)
    testing.expect(t, stored.accept && !stored.lan)
    testing.expect_value(t, stored.group_count, 2)
    testing.expect_value(t, stored.groups[0], "lab")
    testing.expect_value(t, stored.groups[1], "camp")
    // a typed password is kept with its group
    testing.expect(t, StoredRememberPassword("camp", "a long password"))
    stored, ok = StoredLoad(context.temp_allocator)
    testing.expect(t, ok && stored.group == "camp" && stored.password == "a long password" && stored.name == "bob")
    testing.expect(t, !StoredRememberPassword("", "other"))
    testing.expect(t, !os.exists(Join(folder, "settings.bin.part")))
}
