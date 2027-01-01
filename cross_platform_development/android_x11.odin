#+build !js
// Windows on the phone: Termux:X11 (an Android app that shows an X server) and the glibc X libraries the programs of `grun` need. What is not obvious:
// - The server (`termux-x11`) is a Termux package of the x11-repo, the app is a separate APK; both have to be the same release.
// - A program run by `grun` is a glibc program, so its X client libraries and its OpenGL come from the glibc packages (`libx11-glibc`, `mesa-glibc`), not from the plain ones.
// - Without a person looking at the phone the check can only prove that a glibc X client connects to the server and that OpenGL answers with a renderer; that the
//   picture is on the screen is for a screenshot, which is the person's decision.
// - OpenGL is Mesa's llvmpipe (software, OpenGL 4.5 with the glibc packages): the Mali has no driver here. The glibc Mesa loads LLVM, which asks for `libxml2.so.2` while
//   the glibc repository ships `libxml2.so.16`; without a link the driver fails to load and nothing says why (glxinfo: "couldn't find RGB GLX visual or fbconfig",
//   eglinfo: "eglInitialize failed"). Found with `strace -f -e trace=openat` under `grun`. A stale socket file of a dead server also looks like a running one.
package cross_dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

X11_APK_URL :: "https://github.com/termux/termux-x11/releases/download/v1.03.05/termux-x11-default-release.apk"
X11_APK_SHA256 :: "be02d2ce3ff06707a5c46f9918db7de9a373b0e8bd6f0c90e8da0778476a56d5"
X11_APK_FILE :: "termux-x11-v1.03.05.apk"
X11_PACKAGE :: "com.termux.x11"

// The Termux packages: the server, and the glibc side for programs that `grun` runs (a client library, a message box to test with, OpenGL and its test programs).
X11_SERVER_PACKAGES :: "termux-x11-nightly"
X11_GLIBC_PACKAGES :: "libx11-glibc xorg-xmessage-glibc mesa-glibc mesa-demos-glibc libxcursor-glibc libxkbcommon-glibc alsa-lib-glibc"   // the last three: libraries Karl2D opens itself

// Installs the app (once) and the packages, in Termux over ssh. "" on success.
AndroidX11Install :: proc(link: Termux_Link, device: Android_Device, say: proc(line: string)) -> string {
    packages, _ := AndroidRun(link.adb, link.serial, "shell", "pm", "list", "packages", X11_PACKAGE)
    if !strings.contains(packages, fmt.tprintf("package:%s", X11_PACKAGE)) {
        say("installing Termux:X11")
        if problem := AndroidInstallFile(link.adb, device, link.dir, "termux", X11_APK_FILE, X11_APK_URL, X11_APK_SHA256); problem != "" { return problem }
    }
    say("installing the X server and the glibc X libraries in Termux (the phone needs internet)")
    if text, ok := TermuxRun(link, X11InstallScript(), 20 * time.Minute); !ok { return fmt.tprintf("the packages did not install:\n%s", text) }
    return ""
}

// One script: the repositories first (the server is in x11-repo, the glibc packages in glibc-repo), then the packages; `set -e` so a missing package stops it.
X11InstallScript :: proc() -> string {
    return fmt.tprintf("set -e; pkg install -y x11-repo glibc-repo >/dev/null; pkg install -y %s %s >/dev/null; L=\"$PREFIX/glibc/lib\"; [ -e \"$L/libxml2.so.2\" ] || ln -s \"$(cd \"$L\" && ls libxml2.so.[0-9]* | head -n 1)\" \"$L/libxml2.so.2\"; command -v termux-x11", X11_SERVER_PACKAGES, X11_GLIBC_PACKAGES)
}

// Starts the server (when it is not running), waits for its socket, connects a glibc client and asks OpenGL for its renderer. The report is for people; "" as the problem means
// the client connected.
AndroidX11Check :: proc(link: Termux_Link, say: proc(line: string)) -> (report: string, problem: string) {
    AndroidX11Show(link)
    if text, ok := TermuxRun(link, X11StartScript(), 60 * time.Second); !ok { return "", fmt.tprintf("the X server did not start:\n%s", text) }
    say("the X server answers; connecting a glibc client")
    text, ok := TermuxRun(link, X11ClientScript(), 60 * time.Second)
    if !ok || !strings.contains(text, "CLIENT_OK") { return text, fmt.tprintf("a glibc client could not use the display:\n%s", text) }
    if !strings.contains(text, "GL_OK") { return text, fmt.tprintf("the display works but OpenGL does not:\n%s", text) }
    return text, ""
}

// Starts `termux-x11 :0` in the background and waits up to 20 s for its socket in the temporary folder.
X11StartScript :: proc() -> string {
    return `S="$TMPDIR/.X11-unix/X0"
# the socket file stays behind when the server dies, so ask a client instead of looking for the file
if ! grun "$PREFIX/glibc/bin/xmessage" -timeout 1 -display :0 up >/dev/null 2>&1; then
    rm -f "$S"
    nohup termux-x11 :0 >"$TMPDIR/termux-x11.log" 2>&1 &
    for i in $(seq 1 40); do [ -S "$S" ] && break; sleep 0.5; done
    sleep 2
fi
[ -S "$S" ] || { cat "$TMPDIR/termux-x11.log"; exit 1; }
echo SERVER_OK`
}

// A glibc X client through `grun`: xmessage opens a window and ends by its own timeout (exit 0 only when it connected); then glxinfo asks for the OpenGL renderer
// (software, because the Mali has no Mesa driver here) and `GL_OK` says it answered.
X11ClientScript :: proc() -> string {
    return `G="$PREFIX/glibc/bin"
export DISPLAY=:0 XDG_RUNTIME_DIR="$TMPDIR"
grun "$G/xmessage" -timeout 2 -display :0 check >/dev/null 2>"$TMPDIR/x11-client.err" || { cat "$TMPDIR/x11-client.err"; exit 1; }
echo CLIENT_OK
GL="$(LIBGL_ALWAYS_SOFTWARE=1 grun "$G/glxinfo" -B 2>&1 | grep -i "Device:\|Max core\|Error" | head -n 3)"
echo "OpenGL: $GL"
case "$GL" in *Device:*) echo GL_OK;; esac`
}

// A demo of the repository (a window program of raylib) built for ARM64, run in Termux:X11 for `seconds` and removed again. A demo that is still running when the time ends worked
// (exit code 124 of `timeout`); one that ends sooner says why in `output`. With `script` the demo is built with DEMO_TEST: it plays its script with simulated input in the window
// and ends by itself, exit code 0 = every check passed, 1 = one failed (the time is then only the limit).
// What the link needs: Odin's raylib for ARM64 is a static library that `-build-mode:obj` does not link, so it is added; `-lm` goes after it (the link line has it before, and the
// math calls of raylib then stay unresolved); the ARM64 sysroot has no libX11 or libGL, so the two libraries are copied from the phone once and linked against (with the symbols
// ignored instead, calls of `glClear` or `XInternAtom` became jumps to address 0: SIGILL in every demo that calls OpenGL 1.1 functions itself). OpenGL is the software one.
Phone_Demo :: struct {
    built:  bool,
    ran:    bool,       // still running when the time ended (a script run: the script played to its end, exit code 0)
    kept:   bool,       // `ran` without a new play: nothing the demo uses changed since it passed on this phone (`again` plays it anyway)
    output: string,     // what it printed (the last 30 lines), or the build errors
}

PHONE_LIBS :: []string{"libGL.so.1", "libX11.so.6"}

// The libraries to link a window program against, copied from the phone into a folder here (once). Returns the folder.
AndroidLinkLibs :: proc(link: Termux_Link) -> (folder, problem: string) {
    tmp, _ := os.temp_dir(context.temp_allocator)
    folder = fmt.tprintf("%s/cross_dev_linux/phone_libs", tmp)
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "", "cannot make the folder for the phone's libraries" }
    prefix, ok := TermuxRun(link, "echo $PREFIX")
    prefix = strings.trim_space(prefix)
    if !ok || prefix == "" { return "", "the Termux folder is not known" }
    for name in PHONE_LIBS {
        local := fmt.tprintf("%s/%s", folder, name)
        if os.exists(local) { continue }
        if text, got := TermuxGet(link, fmt.tprintf("%s/glibc/lib/%s", prefix, name), local); !got { return "", fmt.tprintf("%s was not copied from the phone: %s", name, text) }
    }
    return folder, ""
}

DemoLinkFlags :: proc(raylib, libs: string, archives: []string) -> []string {
    flags: [dynamic]string
    flags.allocator = context.temp_allocator
    if raylib != "" { append(&flags, LinuxPath(raylib)) }      // a Karl2D demo has none: Karl2D loads X11 and GL itself
    for archive in archives { append(&flags, LinuxPath(archive)) }
    append(&flags, "-lm", fmt.tprintf("-L%s", LinuxPath(libs)), "-Wl,--no-as-needed", "-l:libGL.so.1", "-l:libX11.so.6", "-Wl,--allow-shlib-undefined",
        // raylib carries its own copy of stb_rect_pack, and the stb archives of a package that imports it have another: the same code twice
        "-Wl,--allow-multiple-definition")
    return flags[:]
}

// `defines`: more `-define:NAME=value` for the build (a demo whose script has a shorter variant for a slow display).
// `again`: play a script even when the program and its files are those of the last pass on this phone (else the pass is taken as it is and `kept` says so).
AndroidRunDemo :: proc(link: Termux_Link, package_: string, seconds := 15, script := false, defines: []string = nil, again := false) -> Phone_Demo {
    tmp, _ := os.temp_dir(context.temp_allocator)
    libs, problem := AndroidLinkLibs(link)
    if problem != "" { return {output = problem} }
    root, root_problem := AndroidOdinRoot(link.dir, LinuxArmRoot(link.dir), proc(line: string) { fmt.println(line) })
    if root_problem != "" { return {output = root_problem} }
    raylib: string = "" if strings.has_suffix(package_, "demo_karl2d") else fmt.tprintf("%s/vendor/raylib/linux-arm64/libraylib.a", root)
    out_dir: string = fmt.tprintf("%s/cross_dev_linux/%s_phone_demo", tmp, ProjectName(package_))
    cwd, _ := os.get_working_directory(context.temp_allocator)
    odin_flags: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&odin_flags, "-strict-style", "-vet")
    if script { append(&odin_flags, "-define:DEMO_TEST=true") }
    for define in defines { append(&odin_flags, fmt.tprintf("-define:%s", define)) }
    build: Linux_Build = {package_ = package_, arch = .ARM64, arm_root = LinuxArmRoot(link.dir), odin_root = root, odin_flags = odin_flags[:],
        link_flags = DemoLinkFlags(raylib, libs, nil), archive_roots = {fmt.tprintf("%s/vendor", root), cwd}, out_dir = out_dir, cache = true}
    path, text := LinuxBuild(build)
    if path == "" {
        hint: string = "\nthe libraries of this repository for ARM64 are made by: odin run tool/cross_dev -- android native-libs" if strings.contains(text, "Could not find the compiled") else ""
        return {output = strings.concatenate({text, hint}, context.temp_allocator)}
    }
    // a script that passed with this program, these files, on this phone, played this way: only `script` runs are taken as passes (a timed run says whether it still ran)
    pass_key: string
    if script {
        folders: [2]string = {"assets", demoLibraryFolder(package_)}
        pass_key = DemoPassKey(build, FilesFingerprint(strings.trim_right(strings.replace_all(cwd, "\\", "/", context.temp_allocator) or_else cwd, "/"), folders[:]), link.serial, fmt.tprintf("%d", seconds))
        if !again && DemoPassRead(build, pass_key) { return {built = true, ran = true, kept = true, output = "unchanged since it passed on this phone"} }
    }
    AndroidX11Show(link)
    if started, ok := TermuxRun(link, X11StartScript(), 60 * time.Second); !ok { return {built = true, output = fmt.tprintf("the X server did not start:\n%s", started)} }
    if files_problem := AndroidPutDemoFiles(link, package_); files_problem != "" { return {built = true, output = files_problem} }
    remote: string = "$TMPDIR/phone_demo.bin"
    if copied, ok := TermuxPut(link, path, "phone_demo.bin"); !ok { return {built = true, output = fmt.tprintf("copy failed: %s", copied)} }
    command: string = fmt.tprintf(`mv phone_demo.bin %s && chmod +x %s && cd "$TMPDIR/demo_files" && export DISPLAY=:0 XDG_RUNTIME_DIR="$TMPDIR" LIBGL_ALWAYS_SOFTWARE=1; timeout %d grun %s >"$TMPDIR/phone_demo.log" 2>&1; rc=$?; grep -E "failed on|check failed|panic|Assertion" "$TMPDIR/phone_demo.log" | grep -v " 0 failed" | head -n 20; tail -n 30 "$TMPDIR/phone_demo.log"; echo "EXIT=$rc"; rm -f %s "$TMPDIR/phone_demo.log"`,
        remote, remote, seconds, remote, remote)
    output, _ := TermuxRun(link, command, time.Duration(seconds + 90) * time.Second)
    passed: bool = strings.contains(output, "EXIT=0" if script else "EXIT=124")
    if script { DemoPassWrite(build, pass_key, passed) }
    return {built = true, ran = passed, output = output}
}

// The folder that holds `demo_raylib` or `demo_karl2d` of a package (`tilemap` for `tilemap/demo_raylib`), the second folder AndroidPutDemoFiles sends
demoLibraryFolder :: proc(package_: string) -> string {
    root, _ := os.get_working_directory(context.temp_allocator)
    root, _ = strings.replace_all(root, "\\", "/", context.temp_allocator)
    absolute, _ := filepath.abs(package_, context.temp_allocator)
    absolute, _ = strings.replace_all(absolute, "\\", "/", context.temp_allocator)
    relative: string = strings.trim_prefix(strings.trim_prefix(absolute, root), "/")
    parts := strings.split(relative, "/", context.temp_allocator)
    return strings.join(parts[:max(len(parts) - 1, 0)], "/", context.temp_allocator)
}

// The files a demo reads. Its paths are made at build time from `#directory` (the absolute path of the checkout it was built in), so the files go to the phone under that same path,
// taken as a relative one, below `$TMPDIR/demo_files`, which is where the demo runs: `assets/` and the library folder of the package (without pictures of captures and built programs).
AndroidPutDemoFiles :: proc(link: Termux_Link, package_: string) -> string {
    root, error := os.get_working_directory(context.temp_allocator)
    if error != nil { return "the working folder is not known" }
    root, _ = strings.replace_all(root, "\\", "/", context.temp_allocator)
    absolute, _ := filepath.abs(package_, context.temp_allocator)
    absolute, _ = strings.replace_all(absolute, "\\", "/", context.temp_allocator)
    if !strings.has_prefix(absolute, root) { return fmt.tprintf("%s is not inside the working folder", package_) }
    relative: string = strings.trim_prefix(absolute[len(root):], "/")
    parts := strings.split(relative, "/", context.temp_allocator)
    if len(parts) < 2 { return fmt.tprintf("%s is not a folder of a library", package_) }
    library: string = strings.join(parts[:len(parts) - 1], "/", context.temp_allocator)     // the folder that holds demo_raylib
    return AndroidPutFiles(link, ProjectName(package_), {"assets", library})
}

// Files and folders of the checkout (paths relative to its root) copied to the phone, below `$TMPDIR/demo_files/<absolute path of the checkout>`: the places a program built here
// looks at through `#directory`, which is an absolute path of this computer (taken as a relative one when the program runs in `$TMPDIR/demo_files`). `label` names the archive.
AndroidPutFiles :: proc(link: Termux_Link, label: string, paths: []string) -> string {
    root, error := os.get_working_directory(context.temp_allocator)
    if error != nil { return "the working folder is not known" }
    root, _ = strings.replace_all(root, "\\", "/", context.temp_allocator)
    tmp, _ := os.temp_dir(context.temp_allocator)
    archive: string = fmt.tprintf("%s/cross_dev_linux/%s_demo_files.tgz", tmp, label)
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "tar", "-czf", archive, "-C", root, "--exclude=captures", "--exclude=*.exe", "--exclude=*.pdb", "--exclude=.git", "--exclude=demo.bin")
    // a file tar cannot open (the worktrees link shared folders, links of Git Bash are not links here) is named in its message: the run is made again without it
    for _ in 0 ..< 6 {
        run_command: [dynamic]string
        run_command.allocator = context.temp_allocator
        append(&run_command, ..command[:])
        append(&run_command, ..paths)
        packed: Ran = Run(run_command[:], {timeout = 300 * time.Second}, context.temp_allocator)
        if packed.code == 0 { break }
        added: bool
        rest: string = packed.text
        for line in strings.split_lines_iterator(&rest) {
            if !strings.has_prefix(line, "tar: ") || !strings.contains(line, ": Cannot open") { continue }
            name: string = line[len("tar: "):]
            name = name[:strings.index(name, ": Cannot open")]
            // the folder is the link, so the folder goes (excluding file by file does not stop tar from visiting the others)
            if slash := strings.last_index_byte(name, '/'); slash > 0 { name = name[:slash] }
            append(&command, fmt.tprintf("--exclude=%s", name))
            added = true
        }
        if !added { return fmt.tprintf("the files of the demo were not packed (%s): %s", strings.join(run_command[:], " ", context.temp_allocator), packed.text) }
    }
    if !os.exists(archive) { return "the files of the demo were not packed" }
    if copied, ok := TermuxPut(link, archive, "demo_files.tgz"); !ok { return fmt.tprintf("the files of the demo were not copied: %s", copied) }
    root_on_phone: string = fmt.tprintf("$TMPDIR/demo_files/%s", root)
    text, ok := TermuxRun(link, fmt.tprintf(`chmod -R u+rwX "$TMPDIR/demo_files" 2>/dev/null; rm -rf "$TMPDIR/demo_files" && mkdir -p "%s" && tar -xzf demo_files.tgz --mode=u+rwX -C "%s" 2>/dev/null; rm -f demo_files.tgz; test -d "%s"`, root_on_phone, root_on_phone, root_on_phone), 120 * time.Second)
    if !ok { return fmt.tprintf("the files of the demo were not unpacked: %s", text) }
    return ""
}

// Wakes the phone and brings the app to the front (the screen saver or the lock screen would cover it): what the server needs to have a display at all.
AndroidX11Show :: proc(link: Termux_Link) {
    AndroidRun(link.adb, link.serial, "shell", "input", "keyevent", "224")
    AndroidRun(link.adb, link.serial, "shell", "input", "tap", "540", "960")
    AndroidRun(link.adb, link.serial, "shell", "am", "start", "-W", "-n", fmt.tprintf("%s/%s.MainActivity", X11_PACKAGE, X11_PACKAGE))
}

@(test)
test_x11_scripts :: proc(t: ^testing.T) {
    testing.expect(t, strings.contains(X11InstallScript(), "termux-x11-nightly"))
    testing.expect(t, strings.contains(X11InstallScript(), "libx11-glibc"))
    testing.expect(t, strings.has_prefix(X11InstallScript(), "set -e"))
    testing.expect(t, strings.contains(X11StartScript(), "termux-x11 :0"))
    testing.expect(t, strings.contains(X11ClientScript(), "CLIENT_OK") && strings.contains(X11ClientScript(), "|| {"))
    testing.expect(t, strings.contains(X11ClientScript(), "GL_OK") && strings.contains(X11ClientScript(), "LIBGL_ALWAYS_SOFTWARE=1"))
    testing.expect(t, strings.contains(X11InstallScript(), "libxml2.so.2"))
    testing.expect(t, strings.contains(X11StartScript(), "rm -f"))
    flags := DemoLinkFlags("/o/vendor/libraylib.a", "/tmp/libs", {"/o/vendor/stb/lib/stb_image.a"})
    testing.expect(t, len(flags) == 9 && flags[2] == "-lm" && strings.contains(flags[3], "-L/tmp/libs"))
    testing.expect_value(t, len(X11_APK_SHA256), 64)
}
