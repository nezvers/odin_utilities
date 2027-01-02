#+build !js
// The unit tests of any package on an Android phone, as procs a test runner can call. This library names no package of its own: which packages to try and what to do with
// the answers is the caller's (tool/test --android). What the procs here do is the state of the phone and the computer: adb present, the phone listed and ready, the ssh link
// to Termux open, the test programs built for ARM64, copied, run and removed again.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

ANDROID_TESTS_FOLDER :: "odin_tests"     // in the home folder of Termux

Android_Test :: struct {
    built:   bool,      // the program for the phone was made
    passed:  bool,
    summary: string,    // "Finished 26 tests in ..." or why it did not finish
    output:  string,    // the last lines the program printed, or the build errors
    timing:  string,    // where the time went: "build 12.3 s, copy 1.1 s, run 0.4 s" ("kept" for a build that was not made again)
}

// The folder of a downloadable tool: found, else fetched (pinned version, checked hash). "" folder and the reason when that cannot be done.
ToolEnsure :: proc(tool: Tool, dir: string) -> (folder, problem: string) {
    if found := Find(tool, dir); found.ok { return found.folder, "" }
    download, ok := DownloadFor(tool)
    if !ok { return "", fmt.tprintf("%s has no download for this system: %s", tool.name, tool.page) }
    if problem = Fetch(tool, download, dir); problem != "" { return "", problem }
    folder = FolderUnder(fmt.tprintf("%s/%s/%s", dir, tool.id, tool.pinned), tool.programs)
    if folder == "" || !Remember(dir, tool.id, folder) { return "", "unpacked, but the programs were not found in it" }
    return folder, ""
}

// The phone made ready for runs: adb here (fetched when missing), a phone listed and ready, the port forward to Termux's sshd open and ssh answering. Nothing is typed on the
// phone: when Termux or its sshd is not there the answer says which command sets it up (`android termux-setup`), because that needs the person at the phone.
AndroidLink :: proc(tools: []Tool, dir: string, serial := "") -> (link: Termux_Link, device: Android_Device, problem: string) {
    adb_folder: string
    for tool in tools {
        if tool.id != "adb" { continue }
        adb_folder, problem = ToolEnsure(tool, dir)
        if problem != "" { return }
    }
    if adb_folder == "" { return {}, {}, "this system has no adb download" }
    adb: string = fmt.tprintf("%s/adb", adb_folder)
    when ODIN_OS == .Windows { adb = fmt.tprintf("%s.exe", adb) }
    device, problem = AndroidPick(AndroidList(adb), serial)
    if problem != "" { return }
    if device.state != .READY { return {}, device, AndroidAdvice(device.state) }
    if problem = TermuxForward(adb, device.serial); problem != "" { return }
    TermuxKeyMigrate(dir, TermuxOldKeyFolder())
    dumpsys, _ := AndroidRun(adb, device.serial, "shell", "dumpsys", "package", "com.termux")
    user: string = TermuxUserName(dumpsys)
    if user == "" { return {}, device, "Termux is not on the phone: odin run tool/cross_dev -- android termux-setup" }
    link = {adb = adb, serial = device.serial, dir = dir, user = user}
    if _, ok := TermuxRun(link, "echo ready", 20 * time.Second); !ok {
        return {}, device, "Termux does not answer over ssh: open it on the phone, or odin run tool/cross_dev -- android termux-setup"
    }
    TermuxRun(link, fmt.tprintf("mkdir -p %s", ANDROID_TESTS_FOLDER))
    return link, device, ""
}

// The phone without Termux: adb and a ready phone only. What is native (an APK of a Karl2D demo, a page in Firefox) needs no more; `AndroidLink` is this plus Termux's ssh.
AndroidLinkAdb :: proc(tools: []Tool, dir: string, serial := "") -> (link: Termux_Link, device: Android_Device, problem: string) {
    adb_folder: string
    for tool in tools {
        if tool.id != "adb" { continue }
        adb_folder, problem = ToolEnsure(tool, dir)
        if problem != "" { return }
    }
    if adb_folder == "" { return {}, {}, "this system has no adb download" }
    adb: string = fmt.tprintf("%s/adb", adb_folder)
    when ODIN_OS == .Windows { adb = fmt.tprintf("%s.exe", adb) }
    device, problem = AndroidPick(AndroidList(adb), serial)
    if problem != "" { return }
    if device.state != .READY { return {}, device, AndroidAdvice(device.state) }
    return {adb = adb, serial = device.serial, dir = dir}, device, ""
}

// Builds the tests of one package for Linux ARM64, copies them to the phone, runs them with grun (time limit in seconds, the last 40 lines are kept) and removes the program again.
// The compiler runs on a copy of Odin's root that has the ARM64 libraries (AndroidOdinRoot: stb, Box2D, Box3D), and the static libraries the package's sources need are linked
// (NativeArchives, searched in that copy's vendor folder and the library folders of the checkout), so packages with vendor or C code are tried too.
// `files`: paths of the checkout the tests read (AndroidPutFiles). They are sent first and the tests run in the checkout's place on the phone (`inside`: in the folder of the package, as
// tool/test runs a package that loads its files by relative paths), with a link `<drive>:` there so that a path made from `#directory` (an absolute path of this computer, `O:/...`) is found too.
// `names`: only these tests run ("package.test_name", the runner's ODIN_TEST_NAMES); `build_only`: the tests are built for the phone and linked, not copied or run (the package builds
// for the phone, which is all a package without a check of its own says about a device).
AndroidTestPackage :: proc(link: Termux_Link, package_: string, seconds := 600, files: []string = nil, inside := false, names: []string = nil, build_only := false) -> Android_Test {
    tmp, _ := os.temp_dir(context.temp_allocator)
    root, root_problem := AndroidOdinRoot(link.dir, LinuxArmRoot(link.dir))
    if root_problem != "" { return {output = root_problem, summary = "no Odin root for ARM64"} }
    cwd, _ := os.get_working_directory(context.temp_allocator)
    started: time.Tick = time.tick_now()
    flags: [dynamic]string
    flags.allocator = context.temp_allocator
    append(&flags, "-strict-style", "-vet")
    if len(names) > 0 { append(&flags, fmt.tprintf("-define:ODIN_TEST_NAMES=%s", strings.join(names, ",", context.temp_allocator))) }
    path, text := LinuxBuild({package_ = package_, arch = .ARM64, arm_root = LinuxArmRoot(link.dir), tests = true, odin_flags = flags[:], odin_root = root, cache = true,
        archive_roots = {fmt.tprintf("%s/vendor", root), cwd}, out_dir = fmt.tprintf("%s/cross_dev_linux/%s_phone", tmp, ProjectName(package_))})
    if path == "" { return {output = text, summary = "does not build"} }
    built_at: time.Tick = time.tick_now()
    if build_only { return {built = true, passed = true, summary = "builds for the phone", timing = fmt.tprintf("build %.1f s", time.duration_seconds(time.tick_diff(started, built_at)))} }
    remote: string = fmt.tprintf("%s/%s_test", ANDROID_TESTS_FOLDER, ProjectName(package_))
    if copied, ok := TermuxPut(link, path, remote); !ok { return {built = true, summary = "copy failed", output = copied} }
    command: string = fmt.tprintf("chmod +x %s && timeout %d grun ./%s 2>&1 | tail -n 40; rm -f %s", remote, seconds, remote, remote)
    if len(files) > 0 {
        if problem := AndroidPutFiles(link, ProjectName(package_), files); problem != "" { return {built = true, summary = "its files were not copied", output = problem} }
        command = fmt.tprintf("chmod +x %s && %s && timeout %d grun \"$HOME/%s\" 2>&1 | tail -n 40; cd \"$HOME\"; rm -f %s", remote, AndroidFilesPlace(package_ if inside else ""), seconds, remote, remote)
    }
    copied_at: time.Tick = time.tick_now()
    output, ok := TermuxRun(link, command, time.Duration(seconds + 60) * time.Second)
    summary: string = TestSummary(output)
    timing: string = fmt.tprintf("build %.1f s, copy and files %.1f s, run %.1f s", time.duration_seconds(time.tick_diff(started, built_at)), time.duration_seconds(time.tick_diff(built_at, copied_at)), time.duration_seconds(time.tick_since(copied_at)))
    return {built = true, passed = ok && strings.contains(summary, "successful"), summary = summary if summary != "" else "did not finish", output = output, timing = timing}
}

// A program of the repository built for the phone and left in Termux's temporary folder as `<name>`: a script that starts `<name>.bin` with grun, so a test that starts it by path
// (a stand-in for another program) finds a program that runs. The caller says which: this library names none. "" when it is there, else what went wrong.
AndroidPutProgram :: proc(link: Termux_Link, package_, name: string) -> string {
    tmp, _ := os.temp_dir(context.temp_allocator)
    path, text := LinuxBuild({package_ = package_, arch = .ARM64, arm_root = LinuxArmRoot(link.dir), odin_flags = {"-strict-style", "-vet"},
        out_dir = fmt.tprintf("%s/cross_dev_linux/%s_phone_program", tmp, ProjectName(package_))})
    if path == "" { return fmt.tprintf("%s does not build: %s", package_, text) }
    folder, ok := TermuxRun(link, "echo $TMPDIR")
    folder = strings.trim_space(folder)
    if !ok || folder == "" { return "the temporary folder of Termux is not known" }
    if copied, put := TermuxPut(link, path, fmt.tprintf("%s/%s.bin", folder, name)); !put { return fmt.tprintf("copy failed: %s", copied) }
    script: string = fmt.tprintf("printf '#!/data/data/com.termux/files/usr/bin/sh\\nexec grun %s/%s.bin \"$@\"\\n' > %s/%s && chmod +x %s/%s.bin %s/%s", folder, name, folder, name, folder, name, folder, name)
    if output, ran := TermuxRun(link, script); !ran { return fmt.tprintf("cannot write the start script: %s", output) }
    return ""
}

// Shell code that goes to where AndroidPutFiles put the checkout (and into `inside` of it, "" for its root) and makes the drive name of this computer a link to the files, so a path
// like `O:/Projects/.../assets/x` that a program holds as a relative one is found from there too. On a POSIX computer there is no drive: only the change of folder.
AndroidFilesPlace :: proc(inside: string) -> string {
    root, _ := os.get_working_directory(context.temp_allocator)
    root, _ = strings.replace_all(root, "\\", "/", context.temp_allocator)
    place: string = fmt.tprintf("$TMPDIR/demo_files/%s%s%s", root, "/" if inside != "" else "", inside)
    drive: string = root[:strings.index_byte(root, '/')] if strings.index_byte(root, '/') > 0 else ""
    if drive == "" { return fmt.tprintf("cd \"%s\"", place) }
    return fmt.tprintf("cd \"%s\" && ln -sfn \"$TMPDIR/demo_files/%s\" \"%s/%s\"", place, drive, place, drive)
}

@(test)
test_files_place :: proc(t: ^testing.T) {
    place := AndroidFilesPlace("")
    testing.expect(t, strings.has_prefix(place, "cd \"$TMPDIR/demo_files/"))
    testing.expect(t, strings.contains(AndroidFilesPlace("gltf_models"), "gltf_models\""))
}
