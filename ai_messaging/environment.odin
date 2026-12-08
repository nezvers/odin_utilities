#+build !js
// What a Claude Code started in the folder would know about this computer, for an agent that runs elsewhere and works here (embed.odin): the
// system, the date, git, what lies in the folder and the CLAUDE.md / AGENTS.md files of the folder and the folders above it. It goes to the
// lender with the request, so those files are sent without a question, as they would be sent to Claude by a local one.
package ai_messaging

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/info"
import "core:testing"
import "core:time"

ENVIRONMENT_MAX :: 10000                 // of all of it: the request is one message of EMBED_MAX
ENVIRONMENT_FILE_MAX :: 4000             // of one instruction file
ENVIRONMENT_NAMES :: 60                  // entries of the folder
ENVIRONMENT_PARENTS :: 6                 // folders above that are looked at

// `folder` is absolute (temp allocator).
EmbedEnvironment :: proc(folder: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    version, known := info.os_version(context.temp_allocator)
    year, month, day := time.date(time.now())
    fmt.sbprintf(&out, "Working folder: %s\nSystem: %s\nDate (UTC): %d-%02d-%02d\n", folder, version.full if known else fmt.tprint(ODIN_OS), year, int(month), day)

    // git: the folder or one above it has .git; its HEAD names the branch
    at: string = folder
    repository: string
    for _ in 0 ..= ENVIRONMENT_PARENTS {
        head, error := os.read_entire_file(fmt.tprintf("%s/.git/HEAD", at), context.temp_allocator)
        if error == nil {
            line: string = strings.trim_space(string(head))
            repository = fmt.tprintf("yes. Current git branch: %s", strings.trim_prefix(line, "ref: refs/heads/") if strings.has_prefix(line, "ref: ") else "none (detached HEAD)")
            break
        }
        at = ParentFolder(at)
        if at == "" {
            break
        }
    }
    fmt.sbprintf(&out, "Git repository: %s\n", repository if repository != "" else "no")

    if infos, error := os.read_directory_by_path(folder, 0, context.temp_allocator); error == nil {
        slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
        strings.write_string(&out, "In the folder:")
        for entry, i in infos {
            if i == ENVIRONMENT_NAMES {
                fmt.sbprintf(&out, " ... (%d more)", len(infos) - i)
                break
            }
            fmt.sbprintf(&out, " %s%s", entry.name, "/" if entry.type == .Directory else "")
        }
        strings.write_byte(&out, '\n')
    }

    // the nearest folder first, so that it is what stays when there is no room for all
    at = folder
    for _ in 0 ..= ENVIRONMENT_PARENTS {
        for name in ([2]string{"CLAUDE.md", "AGENTS.md"}) {
            path: string = fmt.tprintf("%s/%s", at, name)
            file, error := os.lstat(path, context.temp_allocator)
            if error != nil || file.type != .Regular {          // not a link: it may point anywhere
                continue
            }
            data, read_error := os.read_entire_file(path, context.temp_allocator)
            if read_error != nil {
                continue
            }
            text: string = strings.trim_space(string(data))
            if strings.has_prefix(text, "@") && !strings.contains_rune(text, '\n') {
                continue                                        // only names another file, which is read by its own name
            }
            room: int = min(ENVIRONMENT_FILE_MAX, ENVIRONMENT_MAX - strings.builder_len(out) - len(path) - 100)
            if room < 200 {
                fmt.sbprintf(&out, "\n(%s is not included: read it)\n", path)
                continue
            }
            cut: int = min(len(text), room)
            for cut > 0 && cut < len(text) && text[cut] & 0xC0 == 0x80 {
                cut -= 1
            }
            fmt.sbprintf(&out, "\nContents of %s:\n%s\n%s", path, text[:cut], "(cut: read the file for the rest)\n" if cut < len(text) else "")
        }
        at = ParentFolder(at)
        if at == "" {
            break
        }
    }
    text: string = strings.to_string(out)
    return text[:min(len(text), ENVIRONMENT_MAX)]
}

// "" above the top.
@(private = "file")
ParentFolder :: proc(path: string) -> string {
    trimmed: string = strings.trim_right(path, "/\\")
    slash: int = max(strings.last_index_byte(trimmed, '/'), strings.last_index_byte(trimmed, '\\'))
    return trimmed[:slash] if slash > 0 else ""
}

@(test)
EmbedEnvironmentTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("environment")
    defer os.remove_all(folder)
    defer delete(folder)
    work: string = fmt.tprintf("%s/work", folder)
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/CLAUDE.md", folder), "rules of the parent", false), "wrote"))
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/CLAUDE.md", work), "@AGENTS.md\n", false), "wrote"))
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/AGENTS.md", work), strings.repeat("own rules ", 900, context.temp_allocator), false), "wrote"))
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/.git/HEAD", work), "ref: refs/heads/feature\n", false), "wrote"))
    said: string = EmbedEnvironment(work)
    testing.expect(t, strings.contains(said, "Git repository: yes. Current git branch: feature\n"), said)
    testing.expect(t, strings.contains(said, "In the folder: .git/ AGENTS.md CLAUDE.md\n"), said)
    testing.expect(t, strings.contains(said, "own rules") && strings.contains(said, "(cut: read the file for the rest)"))
    testing.expect(t, strings.contains(said, "rules of the parent") && !strings.contains(said, "@AGENTS.md"))
    testing.expect(t, len(said) <= ENVIRONMENT_MAX)
}
