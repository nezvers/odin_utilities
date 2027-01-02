#+build !js
// Termux on the phone, driven from this computer. What is not obvious:
// - Termux is not debuggable, so `adb shell run-as` and `am startservice` cannot run commands in it. The one way in without touching the phone is its keyboard: `adb shell input text`
//   types a line into the terminal that `am start` opened (the screen has to be awake). That line installs openssh, puts our key into authorized_keys and starts sshd; from then on every
//   command goes through ssh over `adb forward` (port 8022 is Termux's sshd), no typing.
// - The user name of Termux's sshd is the app's Android user (`u0_a<uid - 10000>`), not a name we choose.
// - Termux's first run unpacks its bootstrap and takes a minute; text typed before it ends is lost, so the line is typed again until sshd answers.
// - The packages of the bootstrap snapshot are older than the repository's (openssh wanted a newer libcrypto), hence `pkg upgrade` first.
// - Programs of the phone are Linux ARM64 programs run by glibc-runner (`grun`), built with `LinuxBuild`.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

TERMUX_SSH_PORT :: 8022

// What a person types to go on: key and host key files of this computer for the phone, in the tools folder
Termux_Link :: struct {
    adb:    string,
    serial: string,
    dir:    string,     // the tools folder (ToolsDir)
    user:   string,     // u0_aNNN
}

TermuxKeyPath :: proc(dir: string) -> string {
    return fmt.tprintf("%s/android/id_ed25519", dir)
}

TermuxHostsPath :: proc(dir: string) -> string {
    return fmt.tprintf("%s/android/known_hosts", dir)
}

// The folder the keys were kept in before the tools went to the compilers folder (2027-01-01): the per user cache. The phone trusts the key pair made there, so a run that looks for
// it in the new place finds nothing and ssh answers "Permission denied" (shown as "Termux does not answer").
TermuxOldKeyFolder :: proc() -> string {
    base, error := os.user_cache_dir(context.temp_allocator)
    if error != nil { return "" }
    return fmt.tprintf("%s/odin_utilities/cross_dev/android", base)
}

// Brings the key pair and the known hosts of the old place (`old_folder`) to `dir` when `dir` has no key yet. true when something was copied.
TermuxKeyMigrate :: proc(dir, old_folder: string) -> bool {
    if old_folder == "" || os.exists(TermuxKeyPath(dir)) || !os.exists(fmt.tprintf("%s/id_ed25519", old_folder)) { return false }
    folder: string = fmt.tprintf("%s/android", dir)
    if !os.exists(folder) && os.make_directory_all(folder) != nil && !os.exists(folder) { return false }
    copied: bool
    for name in ([]string{"id_ed25519", "id_ed25519.pub", "known_hosts"}) {
        data, error := os.read_entire_file(fmt.tprintf("%s/%s", old_folder, name), context.temp_allocator)
        if error != nil { continue }
        if os.write_entire_file(fmt.tprintf("%s/%s", folder, name), data) == nil { copied = true }
    }
    return copied
}

// `u0_a<n>` from the text of `dumpsys package com.termux` ("userId=10289"), "" when it is not there
TermuxUserName :: proc(dumpsys: string) -> string {
    at: int = strings.index(dumpsys, "userId=")
    if at < 0 { return "" }
    number: int
    digits: int
    for char in dumpsys[at + len("userId="):] {
        if char < '0' || char > '9' { break }
        number = number * 10 + int(char - '0')
        digits += 1
    }
    if digits == 0 || number < 10000 { return "" }
    return fmt.tprintf("u0_a%d", number - 10000)
}

// The text for `input text`: a space is %s; what the phone's shell or `input` treat in their own way is refused (a quote cannot be written inside the single quotes we use)
TermuxInputText :: proc(text: string) -> (typed: string, ok: bool) {
    if strings.contains_any(text, "'\n\r%") { return "", false }
    replaced, _ := strings.replace_all(text, " ", "%s", context.temp_allocator)
    return replaced, true
}

// The one line that makes Termux ready: upgrade, openssh and the glibc runner, our key, host keys, sshd. `&&` stops at the first failure and `||` leaves a hint on the screen.
TermuxSetupLine :: proc(public_key: string) -> string {
    return fmt.tprintf("pkg upgrade -y -o Dpkg::Options::=--force-confold && pkg install -y openssl openssh glibc-repo && pkg install -y glibc-runner git curl && mkdir -p ~/.ssh && echo %s > ~/.ssh/authorized_keys && ssh-keygen -A && sshd", public_key)
}

// Types one line into the terminal of Termux and presses Enter. The screen is woken first (a locked screen swallows the keys).
TermuxType :: proc(adb, serial, line: string) -> string {
    typed, ok := TermuxInputText(line)
    if !ok { return "the line has a character that cannot be typed" }
    AndroidRun(adb, serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP")
    if text, done := AndroidRun(adb, serial, "shell", fmt.tprintf("input text '%s'", typed)); !done { return text }
    if text, done := AndroidRun(adb, serial, "shell", "input", "keyevent", "66"); !done { return text }
    return ""
}

// The ssh and scp options of one phone: key, own host key file, no questions, port. `-4`: adb forwards on 127.0.0.1 only, and Windows ssh takes `localhost` as ::1 first and stops at the
// refusal ("banner exchange: Connection to UNKNOWN port -1") instead of trying the next address.
TermuxOptions :: proc(link: Termux_Link, scp: bool) -> []string {
    options: [dynamic]string
    options.allocator = context.temp_allocator
    append(&options,
        "-i", TermuxKeyPath(link.dir), "-o", fmt.tprintf("UserKnownHostsFile=%s", TermuxHostsPath(link.dir)), "-o", "StrictHostKeyChecking=accept-new",
        "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-4", "-P" if scp else "-p", fmt.tprintf("%d", TERMUX_SSH_PORT),
    )
    return options[:]
}

// A command in Termux over ssh. The output is what the command printed; `ok` is its exit code 0.
TermuxRun :: proc(link: Termux_Link, command: string, timeout := 300 * time.Second) -> (output: string, ok: bool) {
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "ssh")
    append(&arguments, ..TermuxOptions(link, false))
    append(&arguments, fmt.tprintf("%s@localhost", link.user), command)
    ran: Ran = Run(arguments[:], {timeout = timeout}, context.temp_allocator)
    return strings.trim_space(ran.text), ran.code == 0
}

// Copies a file of this computer into the home of Termux (or a path under it)
TermuxPut :: proc(link: Termux_Link, local, remote: string) -> (output: string, ok: bool) {
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "scp", "-q")
    append(&arguments, ..TermuxOptions(link, true))
    append(&arguments, local, fmt.tprintf("%s@localhost:%s", link.user, remote))
    ran: Ran = Run(arguments[:], {timeout = 600 * time.Second}, context.temp_allocator)
    return strings.trim_space(ran.text), ran.code == 0
}

// A file of Termux copied here (scp the other way round).
TermuxGet :: proc(link: Termux_Link, remote, local: string) -> (output: string, ok: bool) {
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "scp", "-q")
    append(&arguments, ..TermuxOptions(link, true))
    append(&arguments, fmt.tprintf("%s@localhost:%s", link.user, remote), local)
    ran: Ran = Run(arguments[:], {timeout = 600 * time.Second}, context.temp_allocator)
    return strings.trim_space(ran.text), ran.code == 0
}

// The key pair of this computer for phones: made once with ssh-keygen (no passphrase: it opens a test phone on a cable only)
TermuxKeyEnsure :: proc(dir: string) -> (public_key: string, problem: string) {
    key: string = TermuxKeyPath(dir)
    folder: string = fmt.tprintf("%s/android", dir)
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "", "the key folder could not be made" }
    if !os.exists(key) {
        ran: Ran = Run({"ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "cross_dev-android", "-f", key})
        if ran.code != 0 { return "", fmt.tprintf("ssh-keygen failed (is OpenSSH installed on this computer?): %s", ran.text) }
    }
    bytes, error := os.read_entire_file(fmt.tprintf("%s.pub", key), context.temp_allocator)
    if error != nil { return "", "the public key cannot be read" }
    fields: []string = strings.fields(string(bytes), context.temp_allocator)
    if len(fields) < 2 { return "", "the public key file is not a key" }
    return fmt.tprintf("%s %s", fields[0], fields[1]), ""
}

// Opens the port forward from this computer to Termux's sshd (adb keeps it until the server stops; a repeat is harmless)
TermuxForward :: proc(adb, serial: string) -> string {
    text, ok := AndroidRun(adb, serial, "forward", fmt.tprintf("tcp:%d", TERMUX_SSH_PORT), fmt.tprintf("tcp:%d", TERMUX_SSH_PORT))
    return "" if ok else text
}

// Everything: Termux installed, opened, set up through its keyboard, sshd reachable. Safe to run again (it returns at once when ssh answers). `say` gets a line for each stage.
// "" on success, else what to do.
TermuxSetup :: proc(adb: string, device: Android_Device, dir: string, say: proc(line: string)) -> (link: Termux_Link, problem: string) {
    link = {adb = adb, serial = device.serial, dir = dir}
    public_key: string
    public_key, problem = TermuxKeyEnsure(dir)
    if problem != "" { return }
    if problem = TermuxForward(adb, device.serial); problem != "" { return }
    dumpsys, _ := AndroidRun(adb, device.serial, "shell", "dumpsys", "package", "com.termux")
    link.user = TermuxUserName(dumpsys)
    if link.user == "" {
        say("installing Termux")
        if problem = AndroidTermuxInstall(adb, device, dir); problem != "" { return }
        dumpsys, _ = AndroidRun(adb, device.serial, "shell", "dumpsys", "package", "com.termux")
        link.user = TermuxUserName(dumpsys)
        if link.user == "" { return link, "Termux was installed but its user could not be read" }
    }
    if _, ok := TermuxRun(link, "echo ready", 20 * time.Second); ok { return }
    // Termux made new host keys when it was reset or reinstalled; the only way to it is a port forward of the USB cable, so the old key is simply forgotten
    os.remove(TermuxHostsPath(dir))
    if _, ok := TermuxRun(link, "echo ready", 20 * time.Second); ok { return }
    say("opening Termux and typing the setup line (keep the phone unlocked, the screen on)")
    AndroidRun(adb, device.serial, "shell", "am", "start", "-n", "com.termux/.app.TermuxActivity")
    deadline: time.Time = time.time_add(time.now(), 20 * time.Minute)
    for attempt := 0; time.diff(time.now(), deadline) > 0; attempt += 1 {
        // the first run unpacks the bootstrap for a minute; later runs only need the packages
        time.sleep(60 * time.Second if attempt == 0 else 45 * time.Second)
        if _, ok := TermuxRun(link, "echo ready", 20 * time.Second); ok { return }
        if attempt % 4 == 0 {
            // typed only now and then: a running upgrade must not get a second line on top of it
            if problem = TermuxType(adb, device.serial, TermuxSetupLine(public_key)); problem != "" { return }
            say("typed the setup line, waiting for sshd")
        }
    }
    return link, "sshd did not answer in 20 minutes: look at the Termux screen of the phone (storage, network, a question waiting)"
}

// Termux:Boot starts what is in ~/.termux/boot when the phone has started (after the first unlock: Android keeps app data encrypted until then). It is a separate app, from the
// same release channel and signed the same way as Termux, and has to be opened once before Android lets it receive the boot message.
TERMUX_BOOT_URL :: "https://github.com/termux/termux-boot/releases/download/v0.8.1/termux-boot-app_v0.8.1+github.debug.apk"
TERMUX_BOOT_SHA256 :: "97e6d336f05b59f7cb25e8efa7173e0a6e665f3022b75c6d55a69b6399ecacc8"
TERMUX_BOOT_FILE :: "termux-boot-v0.8.1.apk"

// The boot script: a wake lock so the phone's CPU keeps running with the screen off, sshd for this tool, then the program the device runs (a start script of the person's
// choosing under ~/.local/share/amsg is started when it is there). One line per job; a failing line must not stop the next.
TermuxBootScript :: proc() -> string {
    // Termux:Boot starts it with an empty environment (no PATH: `sshd` was not found at the first try), so the variables of a Termux shell are set here
    return `#!/data/data/com.termux/files/usr/bin/sh
export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export PATH="$PREFIX/bin"
export TMPDIR="$PREFIX/tmp"
state="$HOME/.local/state/amsg"
mkdir -p "$state"
exec >> "$state/boot.log" 2>&1
date
set -x
termux-wake-lock
sshd
if [ -f "$HOME/.local/share/amsg/amsg_start.sh" ]; then
    sh "$HOME/.local/share/amsg/amsg_start.sh" >> "$state/start.log" 2>&1 &
    sleep 3
fi
`
}

// Installs Termux:Boot (once), opens it once, and puts the boot script in place. "" on success.
TermuxBootSetup :: proc(link: Termux_Link, device: Android_Device, say: proc(line: string)) -> string {
    packages, _ := AndroidRun(link.adb, link.serial, "shell", "pm", "list", "packages", "com.termux.boot")
    if !strings.contains(packages, "package:com.termux.boot") {
        say("installing Termux:Boot")
        if problem := AndroidInstallFile(link.adb, device, link.dir, "termux", TERMUX_BOOT_FILE, TERMUX_BOOT_URL, TERMUX_BOOT_SHA256); problem != "" { return problem }
    }
    // Android 11 refuses to start Termux's service from a boot message of an app that battery saving may stop: both apps are taken out of it, may run in the background and
    // draw over other apps (what Termux:Boot's own page asks the person to tick), all things the shell of adb may set
    for package_ in ([?]string{"com.termux", "com.termux.boot"}) {
        AndroidRun(link.adb, link.serial, "shell", "dumpsys", "deviceidle", "whitelist", fmt.tprintf("+%s", package_))
        for operation in ([?]string{"RUN_IN_BACKGROUND", "RUN_ANY_IN_BACKGROUND", "SYSTEM_ALERT_WINDOW"}) {
            AndroidRun(link.adb, link.serial, "shell", "cmd", "appops", "set", package_, operation, "allow")
        }
    }
    // opened once: before that Android keeps the app in its stopped state and sends it no boot message
    AndroidRun(link.adb, link.serial, "shell", "am", "start", "-n", "com.termux.boot/.BootActivity")
    path: string = fmt.tprintf("%s/android/boot_script.sh", link.dir)
    script: string = TermuxBootScript()
    if os.write_entire_file(path, transmute([]u8)script) != nil { return "the boot script cannot be written" }
    if text, ok := TermuxRun(link, "mkdir -p ~/.termux/boot"); !ok { return text }
    if text, ok := TermuxPut(link, path, ".termux/boot/start_amsg.sh"); !ok { return text }
    if text, ok := TermuxRun(link, "chmod +x ~/.termux/boot/start_amsg.sh"); !ok { return text }
    return ""
}

@(test)
test_termux_pieces :: proc(t: ^testing.T) {
    testing.expect_value(t, TermuxUserName("  userId=10289\n  other"), "u0_a289")
    testing.expect_value(t, TermuxUserName("nothing"), "")
    testing.expect_value(t, TermuxUserName("userId=abc"), "")
    typed, ok := TermuxInputText("echo a > f")
    testing.expect(t, ok)
    testing.expect_value(t, typed, "echo%sa%s>%sf")
    _, refused := TermuxInputText("echo 'x'")
    testing.expect(t, !refused)
    line: string = TermuxSetupLine("ssh-ed25519 AAAA")
    testing.expect(t, strings.contains(line, "echo ssh-ed25519 AAAA > ~/.ssh/authorized_keys"))
    testing.expect(t, strings.has_suffix(line, "&& sshd"))
    _, typable := TermuxInputText(line)
    testing.expect(t, typable)
    boot: string = TermuxBootScript()
    testing.expect(t, strings.has_prefix(boot, "#!") && strings.contains(boot, "termux-wake-lock") && strings.contains(boot, "sshd"))
    link: Termux_Link = {dir = "d"}
    testing.expect_value(t, strings.join(TermuxOptions(link, true), " ", context.temp_allocator), "-i d/android/id_ed25519 -o UserKnownHostsFile=d/android/known_hosts -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=10 -4 -P 8022")
}

@(test)
test_a_key_of_the_old_place_is_brought_to_the_new_one :: proc(t: ^testing.T) {
    root: string = fmt.tprintf("%s/cross_dev_key_migrate_%d", temp_dir(), os.get_pid())
    defer os.remove_all(root)
    old: string = fmt.tprintf("%s/old", root)
    fresh: string = fmt.tprintf("%s/new", root)
    testing.expect(t, os.make_directory_all(old) == nil || os.exists(old))
    testing.expect(t, os.make_directory_all(fresh) == nil || os.exists(fresh))
    testing.expect(t, !TermuxKeyMigrate(fresh, old), "nothing to bring when the old place has no key")
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/id_ed25519", old), "secret") == nil)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/known_hosts", old), "host") == nil)
    testing.expect(t, TermuxKeyMigrate(fresh, old))
    data, error := os.read_entire_file(TermuxKeyPath(fresh), context.temp_allocator)
    testing.expect(t, error == nil && string(data) == "secret")
    testing.expect(t, os.exists(TermuxHostsPath(fresh)))
    testing.expect(t, os.write_entire_file(TermuxKeyPath(fresh), "mine") == nil)
    testing.expect(t, !TermuxKeyMigrate(fresh, old), "a key that is there stays")
}
