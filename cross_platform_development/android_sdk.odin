#+build !js
// The toolchain that builds an Android program (an APK) of Karl2D: Java (a JDK), the Android SDK with its NDK, and a debug key to sign with. Everything lives in the folder for compilers
// of this computer (`CompilersDir`: `O:/compilers`, `C:/compilers`, `~/compilers`, or CROSS_DEV_COMPILERS), next to the other compilers: `<compilers>/java/...`,
// `<compilers>/android/sdk`, `<compilers>/android/debug.keystore`. What is there is used as it is (an older SDK or NDK is fine, Karl2D's `build_android` takes the newest NDK it finds);
// what is missing is downloaded by `AndroidToolchainSetup` (`cross_dev android toolchain --setup`), with the checksum of every archive checked. The licence of the Android SDK is
// accepted by the person (`--accept-licenses`), never by this program on its own.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// The packages of the SDK that a Karl2D build needs. The NDK is the one Karl2D's build tool was tried with; any installed NDK is used when it is newer.
ANDROID_SDK_PACKAGES :: []string{"platform-tools", "build-tools;36.0.0", "platforms;android-36", "ndk;29.0.14206865"}

// Google's command line tools (sdkmanager): SHA-256 of the files of repository2-3.xml (which lists SHA-1s), version 17093898 = "latest" of 2026-12
CMDLINE_TOOLS_VERSION :: "17093898"
CMDLINE_TOOLS_BASE :: "https://dl.google.com/android/repository/commandlinetools-"

@(rodata)
CMDLINE_TOOLS_DOWNLOADS := [?]Download{
    {.Windows, .amd64, CMDLINE_TOOLS_BASE + "win-" + CMDLINE_TOOLS_VERSION + "_latest.zip", "38b020bc7228564ced7ca5657410569f2528e1a64d4987d9a3eb5ca19c2fdf4a"},
    {.Linux, .amd64, CMDLINE_TOOLS_BASE + "linux-" + CMDLINE_TOOLS_VERSION + "_latest.zip", "c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3"},
    {.Darwin, .amd64, CMDLINE_TOOLS_BASE + "mac_x86_64-" + CMDLINE_TOOLS_VERSION + "_latest.zip", "68fff08b9029a454da85def3ecba2063853e59ec68895734ab64bee222d83bda"},
    {.Darwin, .arm64, CMDLINE_TOOLS_BASE + "mac_arm64-" + CMDLINE_TOOLS_VERSION + "_latest.zip", "ad8b5eb52d4c3138caa7cc23533d6ac2fb2768276c4c2ccf903965e89a39bb9a"},
}

// Temurin (Eclipse Adoptium) JDK 21: the checksums are the ones of the release's assets
JDK_VERSION :: "21.0.13.1"
JDK_BASE :: "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jdk_"

@(rodata)
JDK_DOWNLOADS := [?]Download{
    {.Windows, .amd64, JDK_BASE + "x64_windows_hotspot_21.0.13.1_2.zip", "bbebea1469996b276683c9299c227b294f85c847039c82633218186a4ad4fbf2"},
    {.Linux, .amd64, JDK_BASE + "x64_linux_hotspot_21.0.13.1_2.tar.gz", "bb8a93f9ae6e7a693b2b721e85dbeff26ae1a77447985a8d7afcdd9c7cf6222e"},
    {.Linux, .arm64, JDK_BASE + "aarch64_linux_hotspot_21.0.13.1_2.tar.gz", "8c72816a6b308842d5ed1f13e5826b69c567da4784f7238d7e800efa71fe54b1"},
    {.Darwin, .amd64, JDK_BASE + "x64_mac_hotspot_21.0.13.1_2.tar.gz", "1b5eff1741bb83d32e2e19aade71452bb42e40f047c01d3e178d438304c9a26d"},
    {.Darwin, .arm64, JDK_BASE + "aarch64_mac_hotspot_21.0.13.1_2.tar.gz", "48067f2b7c958ed104a9d8a5749be7d25220b0a356b4d2d1bcfaab3e16ad0b14"},
}

// bundletool (Google): makes an .aab (the upload format of Google Play) from the module that `odin bundle android` writes; a single jar, so it is downloaded as a file, not unpacked
BUNDLETOOL_VERSION :: "1.18.3"
BUNDLETOOL_URL :: "https://github.com/google/bundletool/releases/download/" + BUNDLETOOL_VERSION + "/bundletool-all-" + BUNDLETOOL_VERSION + ".jar"
BUNDLETOOL_SHA256 :: "a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29"

// The environment variable that holds the password of the release key (never a command line argument of ours, never a file of the repository)
KEYSTORE_PASSWORD_VARIABLE :: "CROSS_DEV_KEYSTORE_PASSWORD"

// The hashes that the SDK manager writes into `<sdk>/licenses/android-sdk-license` when the licence is accepted (they name the text of the licence, they are not secret)
ANDROID_LICENSE_HASHES :: []string{"24333f8a63b6825ea9c5514f83c2829b004d1fee", "d56f5187479451eabf01fb78af6dfcb131a6481e", "84831b9409646a918e30573bab4c9c91346d8abd"}

// The C libraries of this repository that an APK links: the text of the compile time panic that asks for one, the tool that builds it (`--android-ndk`)
ANDROID_REPOSITORY_LIBRARIES :: []struct{ name, panic, tool: string }{
    {"box3d", "Could not find the compiled Box3D library", "box3d_physics/box3d/tool/build_lib"},
    {"meshoptimizer", "Could not find the compiled meshoptimizer library", "meshoptimizer/tool/build_lib"},
}

Android_Toolchain :: struct {
    compilers: string,      // the folder for compilers ("" when this computer has none: everything goes under ToolsDir)
    sdk:       string,      // the SDK folder that is complete (platform-tools, build-tools, a platform, an NDK), "" when none is
    sdk_goes:  string,      // where a new one is made
    jdk:       string,      // the JDK folder (bin/java and bin/keytool)
    keystore:  string,      // the debug key (an existing one, or where it is made)
    missing:   [dynamic]string,
}

// The folder for compilers: CROSS_DEV_COMPILERS, else the first `<drive>:/compilers` that exists (Windows), `~/compilers` or `/opt/compilers`. "" when there is none.
CompilersDir :: proc(allocator := context.temp_allocator) -> string {
    if set := os.get_env("CROSS_DEV_COMPILERS", allocator); set != "" { return set }
    when ODIN_OS == .Windows {
        for letter in 'A' ..= 'Z' {
            path: string = fmt.tprintf("%c:/compilers", letter)
            if os.is_directory(path) { return strings.clone(path, allocator) }
        }
    } else {
        home: string = os.get_env("HOME", context.temp_allocator)
        for path in ([]string{fmt.tprintf("%s/compilers", home), "/opt/compilers"}) {
            if os.is_directory(path) { return strings.clone(path, allocator) }
        }
    }
    return ""
}

// Where the downloads go: the folder for compilers when there is one, else ToolsDir
AndroidBase :: proc(dir: string) -> string {
    if compilers := CompilersDir(); compilers != "" { return compilers }
    return dir
}

@(private)
hasEntryStarting :: proc(folder, prefix: string) -> bool {
    entries, error := os.read_directory_by_path(folder, -1, context.temp_allocator)
    if error != nil { return false }
    for entry in entries {
        if entry.type == .Directory && strings.has_prefix(entry.name, prefix) { return true }
    }
    return false
}

// An SDK that can build: the tools for the phone, build tools, a platform and an NDK
AndroidSdkComplete :: proc(sdk: string) -> bool {
    if sdk == "" { return false }
    adb: string = fmt.tprintf("%s/platform-tools/adb%s", sdk, ".exe" if ODIN_OS == .Windows else "")
    return os.is_file(adb) && hasEntryStarting(fmt.tprintf("%s/build-tools", sdk), "") && hasEntryStarting(fmt.tprintf("%s/platforms", sdk), "android-") && hasEntryStarting(fmt.tprintf("%s/ndk", sdk), "")
}

// A JDK: bin/java and bin/keytool (a JRE has no keytool on some builds, and the signing needs it)
@(private)
jdkFolder :: proc(root: string) -> string {
    return FolderUnder(root, {"java", "keytool"}, 4) if root != "" else ""
}

// The JDK folder (the one that holds bin) under the candidates, "" when none
AndroidJdkFind :: proc(base: string, dir: string, allocator := context.temp_allocator) -> string {
    roots: [dynamic]string
    roots.allocator = context.temp_allocator
    if set := os.get_env("JAVA_HOME", context.temp_allocator); set != "" { append(&roots, set) }
    append(&roots, fmt.tprintf("%s/java", base), fmt.tprintf("%s/jdk", base), fmt.tprintf("%s/java", dir))
    for root in roots {
        if bin := jdkFolder(root); bin != "" {
            // FolderUnder answers the bin folder: the JDK is its parent
            return strings.clone(strings.trim_suffix(strings.trim_suffix(bin, "/bin"), "\\bin"), allocator)
        }
    }
    return ""
}

// What this computer has of the toolchain and where the rest goes
AndroidToolchainFind :: proc(dir: string) -> (chain: Android_Toolchain) {
    chain.missing.allocator = context.temp_allocator
    chain.compilers = CompilersDir()
    base: string = AndroidBase(dir)
    candidates: [dynamic]string
    candidates.allocator = context.temp_allocator
    for variable in ([]string{"ODIN_ANDROID_SDK", "ANDROID_HOME", "ANDROID_SDK_ROOT"}) {
        if set := os.get_env(variable, context.temp_allocator); set != "" { append(&candidates, set) }
    }
    chain.sdk_goes = fmt.tprintf("%s/android/sdk", base)
    append(&candidates, chain.sdk_goes)
    for candidate in candidates {
        if AndroidSdkComplete(candidate) {
            chain.sdk = candidate
            break
        }
    }
    chain.jdk = AndroidJdkFind(base, dir)
    chain.keystore = fmt.tprintf("%s/android/debug.keystore", base)
    if chain.sdk == "" { append(&chain.missing, "the Android SDK with an NDK") }
    if chain.jdk == "" { append(&chain.missing, "a JDK") }
    if !os.is_file(chain.keystore) { append(&chain.missing, "the debug key") }
    return
}

AndroidToolchainReport :: proc(chain: Android_Toolchain, out: ^strings.Builder) {
    fmt.sbprintfln(out, "folder for compilers: %s", chain.compilers if chain.compilers != "" else "none (downloads go to the per user folder)")
    fmt.sbprintfln(out, "Android SDK: %s", chain.sdk if chain.sdk != "" else fmt.tprintf("missing (it goes to %s)", chain.sdk_goes))
    fmt.sbprintfln(out, "JDK:         %s", chain.jdk if chain.jdk != "" else "missing")
    fmt.sbprintfln(out, "debug key:   %s%s", chain.keystore, "" if os.is_file(chain.keystore) else " (not made yet)")
}

@(private)
unpackInto :: proc(archive_tool: Tool, dir: string) -> string {
    download, ok := DownloadFor(archive_tool)
    if !ok { return fmt.tprintf("there is no download of %s for this system", archive_tool.name) }
    return Fetch(archive_tool, download, dir)
}

// Makes the toolchain complete: a JDK, the SDK (through Google's `sdkmanager`), the debug key. `accept_licenses`: the person accepted the Android SDK licence
// (https://developer.android.com/studio/terms); without it the SDK is not downloaded. "" when the toolchain is complete afterwards, else what is missing and why.
AndroidToolchainSetup :: proc(dir: string, accept_licenses: bool, out: ^strings.Builder) -> string {
    base: string = AndroidBase(dir)
    chain: Android_Toolchain = AndroidToolchainFind(dir)
    if len(chain.missing) == 0 { return "" }

    if chain.jdk == "" {
        fmt.sbprintfln(out, "downloading a JDK (Temurin %s) into %s/java ...", JDK_VERSION, base)
        jdk: Tool = {id = "java", name = "JDK (Temurin 21)", pinned = JDK_VERSION, downloads = JDK_DOWNLOADS[:]}
        if problem := unpackInto(jdk, base); problem != "" { return problem }
        chain.jdk = AndroidJdkFind(base, dir)
        if chain.jdk == "" { return "the JDK was unpacked but has no bin/java" }
    }

    if chain.sdk == "" {
        licence: string = fmt.tprintf("%s/licenses/android-sdk-license", chain.sdk_goes)
        if !os.is_file(licence) {
            if !accept_licenses {
                return "the Android SDK licence is not accepted on this computer: read https://developer.android.com/studio/terms and run again with --accept-licenses"
            }
            if !os.exists(fmt.tprintf("%s/licenses", chain.sdk_goes)) && os.make_directory_all(fmt.tprintf("%s/licenses", chain.sdk_goes)) != nil { return "cannot make the licenses folder" }
            text: strings.Builder = strings.builder_make(context.temp_allocator)
            for hash in ANDROID_LICENSE_HASHES { fmt.sbprintf(&text, "\n%s", hash) }
            if os.write_entire_file(licence, transmute([]u8)strings.to_string(text)) != nil { return "cannot write the licence file" }
        }
        // Google's command line tools, then the packages through them
        cmdline: Tool = {id = "android_cmdline", name = "Android command line tools", pinned = CMDLINE_TOOLS_VERSION, downloads = CMDLINE_TOOLS_DOWNLOADS[:]}
        // a .bat file is no .exe: FolderUnder does not see it, so the file is looked for by name
        manager_folder: string = findFile(fmt.tprintf("%s/android_cmdline", base), "sdkmanager.bat" if ODIN_OS == .Windows else "sdkmanager", 5)
        if manager_folder == "" {
            fmt.sbprintfln(out, "downloading the Android command line tools into %s/android_cmdline ...", base)
            if problem := unpackInto(cmdline, base); problem != "" { return problem }
            manager_folder = findFile(fmt.tprintf("%s/android_cmdline", base), "sdkmanager.bat" if ODIN_OS == .Windows else "sdkmanager", 5)
            if manager_folder == "" { return "the command line tools were unpacked but have no sdkmanager" }
        }
        manager: string = fmt.tprintf("%s/%s", manager_folder, "sdkmanager.bat" if ODIN_OS == .Windows else "sdkmanager")
        command: [dynamic]string
        command.allocator = context.temp_allocator
        if ODIN_OS == .Windows { append(&command, "cmd", "/c") }
        append(&command, manager, fmt.tprintf("--sdk_root=%s", chain.sdk_goes))
        append(&command, ..ANDROID_SDK_PACKAGES)
        fmt.sbprintfln(out, "installing the SDK packages into %s (a few hundred megabytes) ...", chain.sdk_goes)
        ran := Run(command[:], {timeout = 3600 * time.Second, env = {fmt.tprintf("JAVA_HOME=%s", chain.jdk)}})
        if ran.code != 0 || !AndroidSdkComplete(chain.sdk_goes) { return fmt.tprintf("sdkmanager did not finish:\n%s", ran.text) }
        chain.sdk = chain.sdk_goes
    }

    if !os.is_file(chain.keystore) {
        keytool: string = fmt.tprintf("%s/bin/keytool%s", chain.jdk, ".exe" if ODIN_OS == .Windows else "")
        parent: string = fmt.tprintf("%s/android", base)
        if !os.exists(parent) && os.make_directory_all(parent) != nil { return fmt.tprintf("cannot make %s", parent) }
        ran := Run({keytool, "-genkeypair", "-keystore", chain.keystore, "-alias", "androiddebugkey", "-storepass", "android", "-keypass", "android", "-keyalg", "RSA", "-validity", "10000", "-dname", "CN=Android Debug,O=Android,C=US"}, {timeout = 120 * time.Second})
        if ran.code != 0 { return fmt.tprintf("the debug key was not made:\n%s", ran.text) }
    }
    return ""
}

// The bundletool jar: ODIN_ANDROID_BUNDLETOOL when it names a file, else `<compilers>/bundletool/<version>/`, downloaded (checksum checked) when `fetch` and it is not there.
AndroidBundletool :: proc(dir: string, fetch: bool, out: ^strings.Builder) -> (jar, problem: string) {
    if set := os.get_env("ODIN_ANDROID_BUNDLETOOL", context.temp_allocator); set != "" && os.is_file(set) { return set, "" }
    folder: string = fmt.tprintf("%s/bundletool/%s", AndroidBase(dir), BUNDLETOOL_VERSION)
    jar = fmt.tprintf("%s/bundletool-all-%s.jar", folder, BUNDLETOOL_VERSION)
    if os.is_file(jar) { return jar, "" }
    if !fetch { return "", "bundletool is not there: run `cross_dev android toolchain --setup`" }
    if !os.exists(folder) && os.make_directory_all(folder) != nil { return "", fmt.tprintf("cannot make %s", folder) }
    fmt.sbprintfln(out, "downloading bundletool %s into %s ...", BUNDLETOOL_VERSION, folder)
    partial: string = fmt.tprintf("%s.part", jar)
    defer os.remove(partial)
    if problem = DownloadFile(BUNDLETOOL_URL, BUNDLETOOL_SHA256, partial); problem != "" { return "", problem }
    if os.rename(partial, jar) != nil { return "", fmt.tprintf("cannot rename %s", partial) }
    return jar, ""
}

// A release key (an upload key for Google Play): made once with `keytool`, its password is read from KEYSTORE_PASSWORD_VARIABLE (keytool takes it from the environment, so it is not
// on a command line). The file goes where the person says (outside of every repository; back it up: Google Play accepts only updates signed by the same key, or by the upload key
// that was registered). "" when the key is there afterwards.
AndroidReleaseKeyMake :: proc(dir, keystore, alias, distinguished_name: string) -> string {
    if os.is_file(keystore) { return fmt.tprintf("%s is there already: a key is never replaced", keystore) }
    if os.get_env(KEYSTORE_PASSWORD_VARIABLE, context.temp_allocator) == "" { return fmt.tprintf("set %s to the password of the new key first", KEYSTORE_PASSWORD_VARIABLE) }
    jdk: string = AndroidJdkFind(AndroidBase(dir), dir)
    if jdk == "" { return "no JDK: run `cross_dev android toolchain --setup`" }
    keytool: string = fmt.tprintf("%s/bin/keytool%s", jdk, ".exe" if ODIN_OS == .Windows else "")
    ran := Run({keytool, "-genkeypair", "-keystore", keystore, "-alias", alias, "-storepass:env", KEYSTORE_PASSWORD_VARIABLE, "-keypass:env", KEYSTORE_PASSWORD_VARIABLE, "-keyalg", "RSA", "-keysize", "4096", "-validity", "9125", "-dname", distinguished_name}, {timeout = 120 * time.Second})
    if ran.code != 0 { return fmt.tprintf("the key was not made:\n%s", ran.text) }
    return ""
}

// A build that stops because folders are missing (a slim worktree keeps only the folders of its task) gets the command that brings them, first in the message:
// the errors of the compiler came as a page of import lines and were filtered away by a reader that looked only for the result line.
AndroidBuildHint :: proc(text: string) -> string {
    if strings.contains(text, "Path does not exist") || strings.contains(text, "Failed finding directory") {
        return " A folder is missing: in a slim worktree run `odin run tool/worktree -- edit <folder>` once for each folder named below (the folder of the program, then the packages it imports)."
    }
    return ""
}

// Builds the Karl2D program in `program_folder` as a signed Android App Bundle with the release key in `keystore` (alias `alias`, password in KEYSTORE_PASSWORD_VARIABLE), checks it
// (`AndroidAabVerify`) and returns its path. `extra` goes to the build (`-define:...`, `-o:speed`, `-minimum-os-version:...`, `-abis:...`).
AndroidAabBuild :: proc(root, dir, program_folder, keystore, alias: string, out: ^strings.Builder, extra: []string = {}) -> (aab, problem: string) {
    if !os.is_file(keystore) { return "", fmt.tprintf("the key %s is not there: `cross_dev android release-key --keystore %s --alias %s` makes one", keystore, keystore, alias) }
    password: string = os.get_env(KEYSTORE_PASSWORD_VARIABLE, context.temp_allocator)
    if password == "" { return "", fmt.tprintf("set %s to the password of the key", KEYSTORE_PASSWORD_VARIABLE) }
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "-aab", fmt.tprintf("-android-keystore:%s", keystore), fmt.tprintf("-android-keystore-alias:%s", alias), fmt.tprintf("-android-keystore-password:%s", password))
    append(&arguments, ..extra)
    built, _, failed := AndroidApkBuild(root, dir, program_folder, arguments[:])
    if failed != "" { replaced, _ := strings.replace_all(failed, password, "***", context.temp_allocator)
        return "", replaced
    }
    fmt.sbprintfln(out, "built %s", built)
    if failed = AndroidAabVerify(dir, built, out); failed != "" { return "", failed }
    return built, ""
}

// What `AndroidAabBuild` checks afterwards: bundletool accepts the bundle, and the signature is the one of the key that was asked for (`jarsigner -verify`)
AndroidAabVerify :: proc(dir, aab: string, out: ^strings.Builder) -> string {
    jar, problem := AndroidBundletool(dir, false, out)
    if problem != "" { return problem }
    jdk: string = AndroidJdkFind(AndroidBase(dir), dir)
    if jdk == "" { return "no JDK" }
    suffix: string = ".exe" if ODIN_OS == .Windows else ""
    if ran := Run({fmt.tprintf("%s/bin/java%s", jdk, suffix), "-jar", jar, "validate", fmt.tprintf("--bundle=%s", aab)}, {timeout = 300 * time.Second}); ran.code != 0 { return fmt.tprintf("bundletool does not accept the bundle:\n%s", ran.text) }
    ran := Run({fmt.tprintf("%s/bin/jarsigner%s", jdk, suffix), "-verify", aab}, {timeout = 300 * time.Second})
    if ran.code != 0 || !strings.contains(ran.text, "jar verified") { return fmt.tprintf("the bundle is not signed:\n%s", ran.text) }
    fmt.sbprintfln(out, "%s is valid and signed", aab)
    return ""
}

// The folder that holds a file of this name, `depth` folders down
@(private)
findFile :: proc(root, name: string, depth: int) -> string {
    if os.is_file(fmt.tprintf("%s/%s", root, name)) { return strings.clone(root, context.temp_allocator) }
    if depth == 0 { return "" }
    entries, error := os.read_directory_by_path(root, -1, context.temp_allocator)
    if error != nil { return "" }
    for entry in entries {
        if entry.type != .Directory || entry.name == UNPACKING { continue }
        if found := findFile(fmt.tprintf("%s/%s", root, entry.name), name, depth - 1); found != "" { return found }
    }
    return ""
}

// Builds the Karl2D program in `program_folder` (a folder of Odin files for Karl2D, relative to the odin_utilities checkout that `karl2d/build_android` is in) as an APK with the
// toolchain above and returns the path of the APK, and the package name. `root` is the checkout. "" in `problem` when it worked.
AndroidApkBuild :: proc(root, dir, program_folder: string, extra: []string = {}) -> (apk, package_name, problem: string) {
    // a slim worktree lacks most folders: say so before a build that would end in a page of compiler errors
    if !os.exists(fmt.tprintf("%s/%s", root, program_folder)) { return "", "", fmt.tprintf("the program folder %s is not in %s.%s", program_folder, root, AndroidBuildHint("Path does not exist")) }
    chain: Android_Toolchain = AndroidToolchainFind(dir)
    if len(chain.missing) > 0 { return "", "", fmt.tprintf("the Android toolchain is not complete (%s missing): run `cross_dev android toolchain --setup`", strings.join(chain.missing[:], ", ", context.temp_allocator)) }
    jdk_bin: string = fmt.tprintf("%s/bin", chain.jdk)
    path: string = os.get_env("PATH", context.temp_allocator)
    separator: string = ";" if ODIN_OS == .Windows else ":"
    command: [dynamic]string
    command.allocator = context.temp_allocator
    out: string = fmt.tprintf("%s/cross_dev_build_android_%d%s", temp_dir(), os.get_pid(), ".exe" if ODIN_OS == .Windows else "")
    append(&command, "odin", "run", fmt.tprintf("%s/karl2d/build_android", root), fmt.tprintf("-out:%s", out), "--", program_folder)
    // the debug key signs unless the caller brings a key of its own (a release build)
    own_key: bool
    app_bundle: bool
    has_orientation: bool
    for argument in extra {
        if strings.has_prefix(argument, "-android-keystore:") { own_key = true }
        if argument == "-aab" { app_bundle = true }
        if strings.has_prefix(argument, "-orientation:") { has_orientation = true }
    }
    // the demos are made for a wide window (the desktop look): a test build is landscape unless the caller says otherwise; a release bundle leaves the choice to the app
    if !has_orientation && !app_bundle { append(&command, "-orientation:landscape") }
    if !own_key { append(&command, fmt.tprintf("-android-keystore:%s", chain.keystore), "-android-keystore-alias:androiddebugkey", "-android-keystore-password:android") }
    append(&command, ..extra)
    env: [dynamic]string
    env.allocator = context.temp_allocator
    append(&env, fmt.tprintf("ODIN_ANDROID_SDK=%s", chain.sdk), fmt.tprintf("JAVA_HOME=%s", chain.jdk), fmt.tprintf("PATH=%s%s%s", jdk_bin, separator, path))
    if app_bundle {
        sink: strings.Builder = strings.builder_make(context.temp_allocator)
        bundletool, bundletool_problem := AndroidBundletool(dir, true, &sink)
        if bundletool_problem != "" { return "", "", bundletool_problem }
        append(&env, fmt.tprintf("ODIN_ANDROID_BUNDLETOOL=%s", bundletool))
    }
    defer os.remove(out)
    ran := Run(command[:], {working_dir = root, timeout = 1800 * time.Second, env = env[:]})
    // Odin has no Box2D, STB or Box3D archive for Android: the build runs again with a copy of Odin's folder that has them, made by the NDK
    if ran.code != 0 && AndroidNeedsApkOdinRoot(ran.text) {
        odin_root, made := AndroidApkOdinRoot(ToolsDir(), NdkFind(chain.sdk))
        if made != "" { return "", "", fmt.tprintf("the APK needs Box2D for Android: %s", made) }
        append(&env, fmt.tprintf("ODIN_ROOT=%s", odin_root))
        ran = Run(command[:], {working_dir = root, timeout = 1800 * time.Second, env = env[:]})
    }
    // the libraries of this repository for Android (Box3D, meshoptimizer) are made by their own tools with the NDK, once, when a build asks for them
    for library in ANDROID_REPOSITORY_LIBRARIES {
        if ran.code == 0 || !strings.contains(ran.text, library.panic) || !strings.contains(ran.text, "_android_arm64.a") { continue }
        made := Run({"odin", "run", fmt.tprintf("%s/%s", root, library.tool), fmt.tprintf("-out:%s_%s", out, library.name), "--", "--android-ndk", NdkFind(chain.sdk)}, {working_dir = root, timeout = 1800 * time.Second})
        os.remove(fmt.tprintf("%s_%s", out, library.name))
        if made.code != 0 { return "", "", fmt.tprintf("%s for Android was not built:\n%s", library.name, made.text) }
        ran = Run(command[:], {working_dir = root, timeout = 1800 * time.Second, env = env[:]})
    }
    if ran.code != 0 { return "", "", fmt.tprintf("the APK did not build:%s\n%s", AndroidBuildHint(ran.text), ran.text) }
    marker: string = "The aab is at `" if app_bundle else "The apk is at `"
    at: int = strings.index(ran.text, marker)
    if at < 0 { return "", "", fmt.tprintf("build_android gave no APK:\n%s", ran.text) }
    rest: string = ran.text[at + len(marker):]
    end: int = strings.index_byte(rest, '`')
    if end < 0 { return "", "", "build_android named no APK" }
    apk = strings.clone(strings.trim_space(rest[:end]), context.temp_allocator)
    apk, _ = strings.replace_all(apk, "\\", "/", context.temp_allocator)
    base: string = apk[strings.last_index_byte(apk, '/') + 1:]
    // Karl2D's build tool names the package com.karl2d.<program name>
    package_name = fmt.tprintf("com.karl2d.%s", strings.trim_suffix(base, ".apk"))
    return apk, package_name, ""
}

// Stops a program of ours on the phone: it goes to the background first and gets a moment to finish what the GPU has in flight. A force stop of a program that is drawing
// restarted the phone by itself (Mali-T830, kernel driver, found 2027-01-01 with the GPU drawer of `box3d_physics`; a force stop of the same program in the background did not).
// This is the only place of the library that force stops a program: a test (`test_no_program_is_force_stopped_while_it_draws`) fails on any other `force-stop`, and a
// program that is installed over a running one (`install -r` kills it) is stopped here first.
AndroidAppStop :: proc(adb: string, device: Android_Device, package_name: string) {
    if pid, _ := AndroidRun(adb, device.serial, "shell", "pidof", package_name); strings.trim_space(pid) != "" {
        AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_HOME")
        time.sleep(3 * time.Second)
    }
    AndroidRun(adb, device.serial, "shell", "am", "force-stop", package_name)
}

// Stops every Karl2D program of ours that is on the phone (package names `com.karl2d.*`), gently: what an earlier run left drawing (a tool that was stopped by a time limit
// leaves its program running), before anything else is installed or started. Called at the start of every phone run.
AndroidStopOurs :: proc(adb: string, device: Android_Device) {
    text, _ := AndroidRun(adb, device.serial, "shell", "pm", "list", "packages", "com.karl2d.")
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        name: string = strings.trim_space(strings.trim_prefix(strings.trim_space(line), "package:"))
        if strings.has_prefix(name, "com.karl2d.") { AndroidAppStop(adb, device, name) }
    }
}

// Builds the Karl2D program in `program_folder`, installs it on the phone, starts it and reads a screenshot: it has to show at least two colours (a started program that draws
// nothing is one colour). `out` gets the steps. "" when it runs and draws, else what failed.
AndroidApkRun :: proc(adb: string, device: Android_Device, root, dir, program_folder: string, out: ^strings.Builder, extra: []string = {}, keyboard: bool = false, script_seconds: int = 0) -> string {
    build_extra: [dynamic]string
    build_extra.allocator = context.temp_allocator
    append(&build_extra, ..extra)
    // the keyboard check measures the phone held upright: the system keyboard and the text field are placed for a portrait screen
    if keyboard { append(&build_extra, "-orientation:portrait") }
    // the files of the checkout the demo reads (`<library>/demo_common/phone_files.txt`, one path per line): packed into the APK at the same path from the checkout's root, where the demo's
    // file reads look for them (`/android_asset/<path>`)
    if files := AndroidDemoFiles(fmt.tprintf("%s/%s/../demo_common/phone_files.txt", root, program_folder)); len(files) > 0 {
        append(&build_extra, fmt.tprintf("-assets-root:%s", root))
        for file in files { append(&build_extra, fmt.tprintf("-assets:%s", file)) }
    }
    // a scripted run: the demos play their scripts with simulated input inside the program and report through the system log (glue_karl2d/stdio_android.odin)
    if script_seconds > 0 {
        append(&build_extra, "-define:DEMO_TEST=true")
        // the demos of the library that do not belong on a phone: `phone_skip.txt` in its demo_common, lines `<name>  <why>`
        if skipped := AndroidDemoSkips(fmt.tprintf("%s/%s/../demo_common/phone_skip.txt", root, program_folder)); skipped != "" {
            append(&build_extra, fmt.tprintf("-define:DEMO_SKIP=%s", skipped))
        }
    }
    apk, package_name, problem := AndroidApkBuild(root, dir, program_folder, build_extra[:])
    if problem != "" { return problem }
    fmt.sbprintfln(out, "built %s", apk)
    // an install over the running program kills it where it stands: stop it gently first
    AndroidAppStop(adb, device, package_name)
    text, ok := AndroidRun(adb, device.serial, "install", "-r", apk)
    if strings.contains(text, "INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
        // an older build signed with another debug key (another computer's toolchain): the phone keeps no data of a test program, so it goes and the new one comes
        AndroidRun(adb, device.serial, "uninstall", package_name)
        text, ok = AndroidRun(adb, device.serial, "install", "-r", apk)
    }
    if !ok || !strings.contains(text, "Success") { return fmt.tprintf("the APK was not installed: %s", text) }
    screen: Phone_Screen = AndroidScreenOn(adb, device)
    defer AndroidScreenRestore(adb, device, screen)
    AndroidAppStop(adb, device, package_name)
    if script_seconds > 0 { AndroidRun(adb, device.serial, "logcat", "-c") }
    started, started_ok := AndroidRun(adb, device.serial, "shell", "am", "start", "-n", fmt.tprintf("%s/org.odin_lang.OdinActivity", package_name))
    if !started_ok || strings.contains(started, "Error") { return fmt.tprintf("the program did not start: %s", started) }
    if script_seconds > 0 { return AndroidApkScriptResult(adb, device, package_name, script_seconds, out) }
    shot: string = fmt.tprintf("%s/cross_dev_apk_%d.png", temp_dir(), os.get_pid())
    defer os.remove(shot)
    // a heavy program (the 3D layer: shaders compile, its first frame takes seconds on the phone's GPU) draws late: look again every 5 s, for 30 s at most
    colors: int
    counted: bool
    for _ in 0 ..< 6 {
        time.sleep(5 * time.Second)
        if !phoneShot(adb, device, shot) { return "no screenshot of the phone" }
        colors, counted = PictureColorsWhole(shot, 64)
        if !counted || colors >= 2 { break }
    }
    if keyboard && counted && colors >= 2 {
        // the touch demo with its text field: a tap shows the system keyboard, the field rises above it, typing arrives, Back hides it (the same check as the web page has)
        keyed, said := AndroidTouchKeyboard(adb, device, shot)
        fmt.sbprintfln(out, "%s", said)
        if !keyed {
            AndroidAppStop(adb, device, package_name)
            return said
        }
    }
    AndroidAppStop(adb, device, package_name)
    if !counted { return "the screenshot could not be read" }
    if colors < 2 { return fmt.tprintf("%s started but the screen shows %d colour (it drew nothing, or the phone is locked)", package_name, colors) }
    fmt.sbprintfln(out, "%s runs on the phone and draws (%d or more colours)", package_name, colors)
    return ""
}

// The paths of `phone_files.txt` (a file or folder of the checkout per line; `#` starts a comment; the word `inside` is for the unit tests and means nothing here)
AndroidDemoFiles :: proc(path: string) -> []string {
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil { return nil }
    files: [dynamic]string
    files.allocator = context.temp_allocator
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        trimmed: string = strings.trim_space(line)
        if trimmed == "" || strings.has_prefix(trimmed, "#") || trimmed == "inside" { continue }
        append(&files, trimmed)
    }
    return files[:]
}

// The names of `phone_skip.txt` (`<name>  <why>` per line, two spaces between; `#` starts a comment) as a list for -define:DEMO_SKIP, "" when there is no file
AndroidDemoSkips :: proc(path: string) -> string {
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil { return "" }
    names: [dynamic]string
    names.allocator = context.temp_allocator
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        trimmed: string = strings.trim_space(line)
        if trimmed == "" || strings.has_prefix(trimmed, "#") { continue }
        at: int = strings.index(trimmed, "  ")
        append(&names, trimmed if at < 0 else trimmed[:at])
    }
    return strings.join(names[:], ",", context.temp_allocator)
}

// Waits for the end of the scripts of a demo program that runs on the phone (`DEMO_TEST_RESULT` in the log of `demo_kit`), up to `seconds`, and reports them: the result lines of every
// demo and every failed check. "" when they all passed.
AndroidApkScriptResult :: proc(adb: string, device: Android_Device, package_name: string, seconds: int, out: ^strings.Builder) -> string {
    deadline: time.Time = time.time_add(time.now(), time.Duration(seconds) * time.Second)
    log: string
    dead: int
    for time.diff(time.now(), deadline) > 0 {
        time.sleep(2 * time.Second)
        log, _ = AndroidRun(adb, device.serial, "logcat", "-d", "-s", "demo_kit:I")
        if strings.contains(log, "DEMO_TEST_RESULT") { break }
        // a program that died (a crash, a null function pointer of a GL entry point that OpenGL ES lacks) never writes a result: waiting out the limit took 25 minutes
        if pids, _ := AndroidRun(adb, device.serial, "shell", "pidof", package_name); strings.trim_space(pids) == "" {
            dead += 1
            if dead >= 2 {
                crash, _ := AndroidRun(adb, device.serial, "logcat", "-d", "-b", "crash")
                cut: string = crash
                lines: int
                for line in strings.split_lines_iterator(&cut) {
                    if strings.contains(line, package_name) || strings.contains(line, "Fatal signal") || strings.contains(line, "backtrace") || strings.contains(line, "#0") {
                        fmt.sbprintfln(out, "%s", strings.trim_space(line))
                        lines += 1
                        if lines >= 8 { break }
                    }
                }
                return fmt.tprintf("%s ended without a result: it crashed or was closed (the log lines are listed below)", package_name)
            }
        } else { dead = 0 }
    }
    AndroidAppStop(adb, device, package_name)
    passed: bool = strings.contains(log, "DEMO_TEST_RESULT PASSED")
    finished: bool = strings.contains(log, "DEMO_TEST_RESULT")
    rest: string = log
    for line in strings.split_lines_iterator(&rest) {
        at: int = strings.index(line, "demo_kit: ")
        if at < 0 { continue }
        text: string = line[at + len("demo_kit: "):]
        if strings.contains(text, "[DEMO TEST]") || strings.contains(text, "check failed") || strings.contains(text, "DEMO_TEST_RESULT") { fmt.sbprintfln(out, "%s", text) }
    }
    if passed { return "" }
    if !finished { return fmt.tprintf("%s did not finish its scripts in %d s (no result in the log of demo_kit)", package_name, seconds) }
    return fmt.tprintf("%s: a script failed (the failed checks are listed below)", package_name)
}

@(test)
test_a_build_that_lacks_folders_says_how_to_get_them :: proc(t: ^testing.T) {
    testing.expect(t, strings.contains(AndroidBuildHint("x.odin(7:1) Syntax Error: Path does not exist: ../widgets/timeline"), "worktree -- edit"))
    testing.expect(t, AndroidBuildHint("a real compile error") == "")
}

@(test)
test_the_files_of_a_demo_are_the_paths_of_its_list :: proc(t: ^testing.T) {
    folder, _ := os.make_directory_temp("", "cross_dev_files", context.temp_allocator)
    defer os.remove_all(folder)
    list: string = fmt.tprintf("%s/phone_files.txt", folder)
    _ = os.write_entire_file(list, "# a comment\nassets/gltf/A.glb\n\ninside\n  box3d_physics/data  \n")
    files: []string = AndroidDemoFiles(list)
    testing.expect_value(t, len(files), 2)
    if len(files) == 2 {
        testing.expect_value(t, files[0], "assets/gltf/A.glb")
        testing.expect_value(t, files[1], "box3d_physics/data")
    }
    testing.expect_value(t, len(AndroidDemoFiles(fmt.tprintf("%s/none.txt", folder))), 0)
}

@(test)
test_an_sdk_is_complete_with_platform_tools_build_tools_a_platform_and_an_ndk :: proc(t: ^testing.T) {
    root: string = fmt.tprintf("%s/cross_dev_sdk_test_%d", temp_dir(), os.get_pid())
    defer os.remove_all(root)
    testing.expect(t, !AndroidSdkComplete(root), "nothing there")
    suffix: string = ".exe" if ODIN_OS == .Windows else ""
    for folder in ([]string{"platform-tools", "build-tools/36.0.0", "platforms/android-36"}) { _ = os.make_directory_all(fmt.tprintf("%s/%s", root, folder)) }
    _ = os.write_entire_file(fmt.tprintf("%s/platform-tools/adb%s", root, suffix), []u8{0})
    testing.expect(t, !AndroidSdkComplete(root), "no NDK yet")
    _ = os.make_directory_all(fmt.tprintf("%s/ndk/29.0.1", root))
    testing.expect(t, AndroidSdkComplete(root), "everything there")
}

@(test)
test_bundletool_is_pinned_and_found_by_its_variable :: proc(t: ^testing.T) {
    testing.expect_value(t, len(BUNDLETOOL_SHA256), 64)
    testing.expect(t, strings.contains(BUNDLETOOL_URL, BUNDLETOOL_VERSION), "the address names the pinned version")
    jar: string = fmt.tprintf("%s/cross_dev_bundletool_test_%d.jar", temp_dir(), os.get_pid())
    _ = os.write_entire_file(jar, []u8{0})
    defer os.remove(jar)
    previous: string = os.get_env("ODIN_ANDROID_BUNDLETOOL", context.temp_allocator)
    _ = os.set_env("ODIN_ANDROID_BUNDLETOOL", jar)
    defer os.set_env("ODIN_ANDROID_BUNDLETOOL", previous)
    sink: strings.Builder = strings.builder_make(context.temp_allocator)
    found, problem := AndroidBundletool("", false, &sink)
    testing.expect_value(t, problem, "")
    testing.expect_value(t, found, jar)
}

@(test)
test_a_phone_skip_file_gives_the_names_before_the_reasons :: proc(t: ^testing.T) {
    path: string = fmt.tprintf("%s/cross_dev_skip_test_%d.txt", temp_dir(), os.get_pid())
    _ = os.write_entire_file(path, transmute([]u8)string("# comment\nskin  reads files\n\nbaldr shell  why\n"))
    defer os.remove(path)
    testing.expect_value(t, AndroidDemoSkips(path), "skin,baldr shell")
    testing.expect_value(t, AndroidDemoSkips("does/not/exist.txt"), "")
}

// A program that draws must never be force stopped (it restarted the phone, see `AndroidAppStop`): this is the only `force-stop` of the library, and an install over a
// running program (which kills it) comes after a stop. A new command that needs to stop a program calls `AndroidAppStop`.
@(test)
test_no_program_is_force_stopped_while_it_draws :: proc(t: ^testing.T) {
    entries, _ := os.read_all_directory_by_path(#directory, context.temp_allocator)
    count: int
    for entry in entries {
        if !strings.has_suffix(entry.name, ".odin") { continue }
        data, error := os.read_entire_file(entry.fullpath, context.temp_allocator)
        if error != nil { continue }
        // the quoted word, so this test's own comment and the name above do not count
        found: int = strings.count(string(data), "\"force-" + "stop\"")
        count += found
        testing.expectf(t, found == 0 || entry.name == "android_sdk.odin", "%s calls force-stop itself: use AndroidAppStop", entry.name)
    }
    testing.expect_value(t, count, 1)
    sdk, _ := os.read_entire_file(fmt.tprintf("%s/android_sdk.odin", #directory), context.temp_allocator)
    run: string = string(sdk)
    start: int = strings.index(run, "AndroidApkRun :: proc")
    stop_at: int = strings.index(run[start:], "AndroidAppStop(adb, device, package_name)")
    install_at: int = strings.index(run[start:], "\"install\", \"-r\"")
    testing.expect(t, stop_at >= 0 && install_at >= 0 && stop_at < install_at, "the APK is installed over a program that was not stopped first")
}
