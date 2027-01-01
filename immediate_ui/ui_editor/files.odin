package ui_editor

// The disk: opening the folder of a project, saving, the settings of the person, and the build command

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

RECENT_MOST :: 8
FILE_MOST :: 4 << 20            // a bigger source is generated data: it is left out
FILES_MOST :: 4000

// What the person chose, in the configuration folder of the system
Settings :: struct {
    recent: [dynamic]string,        // folders, the last one first
    light: bool,
    build_after_save: bool,
    projects: [dynamic]ProjectSettings,
    path: string `json:"-"`,        // of the file; "" keeps nothing (tests)
}

ProjectSettings :: struct {
    folder: string,
    build: string,
}

SettingsFree :: proc(settings: ^Settings) {
    for path in settings.recent { delete(path) }
    delete(settings.recent)
    for project in settings.projects {
        delete(project.folder)
        delete(project.build)
    }
    delete(settings.projects)
    delete(settings.path)
    settings^ = {}
}

// Reads the settings and keeps them there from now on
SettingsLoad :: proc(editor: ^Editor) {
    folder, error := os.user_config_dir(context.temp_allocator)
    if error != nil { return }
    folder = fmt.tprintf("%s/odin_ui_editor", folder)
    path: string = fmt.tprintf("%s/settings.json", folder)
    if data, read_error := os.read_entire_file(path, context.temp_allocator); read_error == nil {
        read: Settings
        if json.unmarshal(data, &read) == nil {
            SettingsFree(&editor.settings)
            editor.settings = read
        }
    } else if !os.exists(folder) && os.make_directory_all(folder) != nil {
        return
    }
    delete(editor.settings.path)
    editor.settings.path = strings.clone(path)
}

SettingsSave :: proc(editor: ^Editor) {
    if editor.settings.path == "" { return }
    data, error := json.marshal(editor.settings, {pretty = true}, context.temp_allocator)
    if error != nil || os.write_entire_file(editor.settings.path, data) != nil { say(editor, "The settings could not be saved", bad = true) }
}

@(private)
projectSettings :: proc(editor: ^Editor) -> ^ProjectSettings {
    for &project in editor.settings.projects {
        if project.folder == editor.folder { return &project }
    }
    return nil
}

@(private)
projectBuild :: proc(editor: ^Editor) -> string {
    project: ^ProjectSettings = projectSettings(editor)
    return project.build if project != nil else ""
}

@(private)
projectBuildSet :: proc(editor: ^Editor, command: string) {
    project: ^ProjectSettings = projectSettings(editor)
    if project == nil {
        append(&editor.settings.projects, ProjectSettings{folder = strings.clone(editor.folder)})
        project = &editor.settings.projects[len(editor.settings.projects) - 1]
    }
    build: string = strings.clone(command)
    delete(project.build)
    project.build = build
}

// Opens the Odin files of a folder and of the folders in it
EditorOpenFolder :: proc(editor: ^Editor, folder: string) -> bool {
    if !os.is_dir(folder) {
        say(editor, "%s is not there any more", folder, bad = true)
        return false
    }
    path: string = strings.clone(folder, context.temp_allocator)
    EditorClose(editor)
    editor.folder = strings.clone(path)
    count: int
    folderRead(editor, path, &count, 0)
    EditorOpened(editor)
    layouts: int
    for document in editor.project.documents { layouts += len(document.layouts) }
    say(editor, "%s in %s", counted(layouts, "layout"), counted(len(editor.project.documents), "file"))
    for recent, i in editor.settings.recent {
        if recent != path { continue }
        delete(recent)
        ordered_remove(&editor.settings.recent, i)
        break
    }
    inject_at(&editor.settings.recent, 0, strings.clone(path))
    for len(editor.settings.recent) > RECENT_MOST { delete(pop(&editor.settings.recent)) }
    SettingsSave(editor)
    return layouts > 0
}

// By name without regard to case, the order Windows lists a folder in. Linux lists it in the order of the disk: the files and layouts stood in another order on every machine.
@(private)
entriesSort :: proc(entries: []os.File_Info) {
    slice.sort_by(entries, proc(a: os.File_Info, b: os.File_Info) -> bool {
        upper :: proc(letter: u8) -> u8 { return letter - 32 if letter >= 'a' && letter <= 'z' else letter }
        for i in 0 ..< min(len(a.name), len(b.name)) {
            x, y: u8 = upper(a.name[i]), upper(b.name[i])
            if x != y { return x < y }
        }
        // names that differ only in case (two files on Linux) keep one order too
        return len(a.name) < len(b.name) if len(a.name) != len(b.name) else a.name < b.name
    })
}

@(private)
folderRead :: proc(editor: ^Editor, folder: string, count: ^int, depth: int) {
    if depth > 12 { return }
    entries, error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if error != nil { return }
    entriesSort(entries)
    for entry in entries {
        path: string = fmt.tprintf("%s/%s", folder, entry.name)
        #partial switch entry.type {
        case .Directory:
            // hidden folders: .git and the like
            if !strings.has_prefix(entry.name, ".") { folderRead(editor, path, count, depth + 1) }
        case .Regular:
            if !strings.has_suffix(entry.name, ".odin") || entry.size > FILE_MOST || count^ >= FILES_MOST { continue }
            data, read_error := os.read_entire_file(path, context.allocator)
            if read_error != nil { continue }
            EditorAdd(editor, path, string(data))
            delete(data)
            count^ += 1
        }
    }
}

// Reads the folder again. What was not saved is lost; the menu says so.
EditorReload :: proc(editor: ^Editor) {
    if editor.folder == "" { return }
    shown: string = strings.clone(editor.interpreter.layout, context.temp_allocator)
    if EditorOpenFolder(editor, strings.clone(editor.folder, context.temp_allocator)) { EditorShow(editor, shown) }
}

// Writes the changed files. Asks first when the program would break, or when a file is not what it was when it was opened.
EditorSave :: proc(editor: ^Editor) -> bool {
    if editor.no_disk { return false }
    // what is seen is saved: also the changes of a theme that wait for Apply
    if themeChanged(editor) && !themeWrite(editor) { return false }
    if !EditorIsDirty(editor) {
        say(editor, "Everything is saved")
        return true
    }
    anyway, over: bool = editor.save_anyway, editor.save_over
    editor.save_anyway, editor.save_over = false, false
    if editor.folder == "" {
        say(editor, "This project has no folder", bad = true)
        return false
    }
    if editor.changed { changedRead(editor) }
    if !anyway && programBroken(editor) > 0 {
        editor.dialog = .SAVE_BROKEN
        return false
    }
    for document, i in editor.project.documents {
        if document.source == editor.files[i].saved || over { continue }
        data, error := os.read_entire_file(document.path, context.temp_allocator)
        if error == nil && string(data) != editor.files[i].saved {
            editor.dialog = .SAVE_CONFLICT
            return false
        }
    }
    count: int
    for document, i in editor.project.documents {
        if document.source == editor.files[i].saved { continue }
        if os.write_entire_file(document.path, transmute([]u8)document.source) != nil {
            say(editor, "%s could not be written", document.path, bad = true)
            return false
        }
        delete(editor.files[i].saved)
        editor.files[i].saved = strings.clone(document.source)
        count += 1
    }
    // what the program loses is counted from here on only for new changes, unless it still loses something
    if programBroken(editor) == 0 && !EditorIsDirty(editor) { ContractTake(&editor.contract, &editor.project) }
    say(editor, "Saved %s", counted(count, "file"))
    if editor.settings.build_after_save && projectBuild(editor) != "" { BuildStart(editor) }
    return true
}

// ------------------------------------------------------------------------------------------------------------------------
// The build of the program

Build :: struct {
    running: bool,
    process: os.Process,
    log: string,                // the file its output goes to
    file: ^os.File,
    lines: [dynamic]string,     // what it said, the errors first
}

BuildFree :: proc(build: ^Build) {
    if build.running {
        _ = os.process_kill(build.process)
        os.close(build.file)
        os.remove(build.log)
    }
    for line in build.lines { delete(line) }
    delete(build.lines)
    delete(build.log)
    build^ = {}
}

// Starts the build command of the project; its output is shown under the problems when it is done
BuildStart :: proc(editor: ^Editor) {
    build: ^Build = &editor.build
    command: []string = strings.fields(projectBuild(editor), context.temp_allocator)
    if build.running || len(command) == 0 { return }
    BuildFree(build)
    folder, _ := os.temp_dir(context.temp_allocator)
    build.log = fmt.aprintf("%s/odin_ui_editor_build_%d.txt", folder, os.get_pid())
    file, open_error := os.open(build.log, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if open_error != nil {
        say(editor, "The build could not start", bad = true)
        return
    }
    process, error := os.process_start({command = command, working_dir = editor.folder, stdout = file, stderr = file})
    if error != nil {
        os.close(file)
        os.remove(build.log)
        say(editor, "%s could not be started", command[0], bad = true)
        return
    }
    build.process, build.file, build.running = process, file, true
    say(editor, "Building...")
}

@(private)
BuildPoll :: proc(editor: ^Editor) {
    build: ^Build = &editor.build
    if !build.running { return }
    state, error := os.process_wait(build.process, 0)
    if error == os.General_Error.Timeout || (error == nil && !state.exited) { return }
    build.running = false
    os.close(build.file)
    data, _ := os.read_entire_file(build.log, context.temp_allocator)
    os.remove(build.log)
    text: string = string(data)
    for pass in 0 ..< 2 {
        rest: string = text
        for line in strings.split_lines_iterator(&rest) {
            if strings.trim_space(line) == "" || strings.contains(line, "Error:") != (pass == 0) || len(build.lines) >= 200 { continue }
            append(&build.lines, strings.clone(line))
        }
    }
    if state.exit_code == 0 { say(editor, "The program is built") } else {
        say(editor, "The build failed", bad = true)
        editor.problems_open = true
    }
}
