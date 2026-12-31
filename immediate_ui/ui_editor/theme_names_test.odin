#+build !js
#+private file
package ui_editor

import "core:strings"
import "core:testing"

THEMES :: #load("example/theme.odin", string)
SETTINGS :: #load("example/settings.odin", string)

Files :: struct {
    project: Project,
    themes, settings: ^Document,
    history: [2]History,
}

filesMake :: proc(settings: string = SETTINGS) -> ^Files {
    files: ^Files = new(Files)
    files.themes = ProjectAdd(&files.project, "theme.odin", THEMES)
    files.settings = ProjectAdd(&files.project, "settings.odin", settings)
    return files
}

filesFree :: proc(files: ^Files) {
    for &history in files.history { HistoryFree(&history) }
    ProjectFree(&files.project)
    free(files)
}

@(test)
test_a_theme_is_renamed_where_it_is_named :: proc(t: ^testing.T) {
    files: ^Files = filesMake()
    defer filesFree(files)
    _, _, held := ThemeHeldBy(&files.project, nil, files.themes, "MixerTheme", false)
    testing.expect(t, !held)
    testing.expect_value(t, ThemeRename(files.themes, &files.history[0], "MixerTheme", "DeskTheme"), StructureError.NONE)
    testing.expect_value(t, ThemeRename(files.settings, &files.history[1], "MixerTheme", "DeskTheme"), StructureError.NONE)
    testing.expect(t, strings.contains(files.themes.source, "//ui:theme\nDeskTheme :: proc(") || strings.contains(files.themes.source, "//ui:theme\r\nDeskTheme :: proc("))
    testing.expect(t, strings.contains(files.settings.source, "UiThemed(ctx, DeskTheme)"))
    count: int
    for problem in ProblemsFind(&files.project) { if problem.kind == .THEME_MISSING { count += 1 } }
    testing.expect_value(t, count, 0)
    // the default goes with its theme
    testing.expect_value(t, ThemeRename(files.themes, &files.history[0], "MainTheme", "DayTheme"), StructureError.NONE)
    testing.expect_value(t, ThemeDefaultName(&files.project), "DayTheme")
    for Undo(files.themes, &files.history[0]) {}
    Undo(files.settings, &files.history[1])
    testing.expect(t, files.themes.source == THEMES && files.settings.source == SETTINGS)
}

@(test)
test_a_deleted_theme_takes_its_sections_and_the_import_with_it :: proc(t: ^testing.T) {
    files: ^Files = filesMake()
    defer filesFree(files)
    sections, error := ThemeDelete(files.settings, &files.history[1], "MixerTheme")
    testing.expect(t, sections == 1 && error == .NONE)
    testing.expect(t, !strings.contains(files.settings.source, "ui_default") && strings.contains(files.settings.source, "\"master\""), files.settings.source)
    sections, error = ThemeDelete(files.themes, &files.history[0], "MixerTheme")
    testing.expect(t, sections == 0 && error == .NONE)
    plain, _ := strings.replace_all(files.themes.source, "\r\n", "\n", context.temp_allocator)
    testing.expect(t, strings.contains(plain, "    theme.max_radius = 8\n}\n\n// The program calls it"), plain)
    testing.expect(t, strings.contains(plain, "import ui_default"))
    testing.expect(t, Undo(files.settings, &files.history[1]) && Undo(files.themes, &files.history[0]))
    testing.expect(t, files.themes.source == THEMES && files.settings.source == SETTINGS)
}

@(test)
test_a_theme_that_other_code_names_is_held :: proc(t: ^testing.T) {
    files: ^Files = filesMake()
    defer filesFree(files)
    held :: proc(files: ^Files, program: []ProgramFile, deleting: bool) -> int {
        _, line, found := ThemeHeldBy(&files.project, program, files.themes, "MixerTheme", deleting)
        return line if found else 0
    }
    testing.expect_value(t, held(files, nil, true), 0)
    // a comment, a text and a field of that name are no uses; of another package it is behind the name of this one
    testing.expect_value(t, held(files, {{"main.odin", "package main\n// MixerTheme\na := \"MixerTheme\"\nb := s.MixerTheme\n"}}, true), 0)
    testing.expect_value(t, held(files, {{"main.odin", "package main\n\na := MixerTheme\n"}}, true), 3)
    testing.expect_value(t, held(files, {{"main.odin", "package main\n\na := MixerTheme\n"}}, false), 3)
    testing.expect_value(t, held(files, {{"other/main.odin", "package other\nMixerTheme :: 1\nb := themes.MixerTheme\n"}}, true), 3)
    // code of a file that is open: a new name goes there too, but it cannot do without the theme
    open: ^Files = filesMake("package p\n//ui:layout\nL :: proc(c: ^ui.Context, s: ^S) {\n}\nwhich :: proc() -> Theme { return MixerTheme }\n")
    defer filesFree(open)
    testing.expect_value(t, held(open, nil, false), 0)
    testing.expect_value(t, held(open, nil, true), 5)
}
