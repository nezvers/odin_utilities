#+build !js
// Windows on the phone: Termux:X11 (an Android app that shows an X server) and the glibc X libraries the programs of `grun` need. What is not obvious:
// - The server (`termux-x11`) is a Termux package of the x11-repo, the app is a separate APK; both have to be the same release.
// - A program run by `grun` is a glibc program, so its X client libraries and its OpenGL come from the glibc packages (`libx11-glibc`, `mesa-glibc`), not from the plain ones.
// - Without a person looking at the phone the check can only prove that a glibc X client connects to the server and what OpenGL renderer it is told about; that the
//   picture is on the screen is for a screenshot, which is the person's decision.
package cross_dev

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

X11_APK_URL :: "https://github.com/termux/termux-x11/releases/download/v1.03.05/termux-x11-default-release.apk"
X11_APK_SHA256 :: "be02d2ce3ff06707a5c46f9918db7de9a373b0e8bd6f0c90e8da0778476a56d5"
X11_APK_FILE :: "termux-x11-v1.03.05.apk"
X11_PACKAGE :: "com.termux.x11"

// The Termux packages: the server, and the glibc side for programs that `grun` runs (a client library, a message box to test with, OpenGL and its test programs).
X11_SERVER_PACKAGES :: "termux-x11-nightly"
X11_GLIBC_PACKAGES :: "libx11-glibc xorg-xmessage-glibc mesa-glibc mesa-demos-glibc"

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
    return fmt.tprintf("set -e; pkg install -y x11-repo glibc-repo >/dev/null; pkg install -y %s %s >/dev/null; command -v termux-x11", X11_SERVER_PACKAGES, X11_GLIBC_PACKAGES)
}

// Starts the server (when it is not running), waits for its socket, connects a glibc client and asks OpenGL for its renderer. The report is for people; "" as the problem means
// the client connected.
AndroidX11Check :: proc(link: Termux_Link, say: proc(line: string)) -> (report: string, problem: string) {
    AndroidX11Show(link)
    if text, ok := TermuxRun(link, X11StartScript(), 60 * time.Second); !ok { return "", fmt.tprintf("the X server did not start:\n%s", text) }
    say("the X server answers; connecting a glibc client")
    text, ok := TermuxRun(link, X11ClientScript(), 60 * time.Second)
    if !ok || !strings.contains(text, "CLIENT_OK") { return text, fmt.tprintf("a glibc client could not use the display:\n%s", text) }
    return text, ""
}

// Starts `termux-x11 :0` in the background and waits up to 20 s for its socket in the temporary folder.
X11StartScript :: proc() -> string {
    return `S="$TMPDIR/.X11-unix/X0"
if [ ! -S "$S" ]; then
    nohup termux-x11 :0 >"$TMPDIR/termux-x11.log" 2>&1 &
    for i in $(seq 1 40); do [ -S "$S" ] && break; sleep 0.5; done
fi
[ -S "$S" ] || { cat "$TMPDIR/termux-x11.log"; exit 1; }
echo SERVER_OK`
}

// A glibc X client through `grun`: xmessage opens a window and ends by its own timeout (exit 0 only when it connected). The OpenGL lines are information: the server of
// Termux:X11 has shown no GLX visual so far ("couldn't find RGB GLX visual or fbconfig"), so what a raylib window would need is not there yet.
X11ClientScript :: proc() -> string {
    return `G="$PREFIX/glibc/bin"
export DISPLAY=:0 XDG_RUNTIME_DIR="$TMPDIR"
grun "$G/xmessage" -timeout 2 -display :0 check >/dev/null 2>"$TMPDIR/x11-client.err" || { cat "$TMPDIR/x11-client.err"; exit 1; }
echo CLIENT_OK
echo "OpenGL: $(grun "$G/glxinfo" -B 2>&1 | grep -i "renderer string\|Error" | head -n 1)"`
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
    testing.expect_value(t, len(X11_APK_SHA256), 64)
}
