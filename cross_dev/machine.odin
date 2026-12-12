#+build !js
// A whole Linux ARM64 computer in QEMU (Ubuntu 24.04), for what depends on the real system. The emulation is slow (a few times slower than a real machine, more for the compiler):
// single programs are much faster with LinuxTest. Its image, disk and key are in `MachineDir`; the project that runs there is copied over ssh, so it needs no access to any server.
package cross_dev

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

IMAGE_URL :: "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-arm64.img"
SSH_PORT :: "2222"
SEED_PORT :: 8099

Machine :: struct {
    dir:    string,     // MachineDir
    qemu:   string,     // the folder of the QEMU programs
    cpus:   string,     // "" : 8
    memory: string,     // MB, "" : 8192
}

// CROSS_DEV_VM_DIR (or ODIN_VM_DIR), the remembered folder, `<home>/odin_vm` when there is one, else in the tools folder
MachineDir :: proc(tools_dir: string, allocator := context.temp_allocator) -> string {
    for variable in ([]string{"CROSS_DEV_VM_DIR", "ODIN_VM_DIR"}) {
        if set := os.get_env(variable, allocator); set != "" { return set }
    }
    if folder := Remembered(tools_dir, "vm", allocator); folder != "" { return folder }
    home: string = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
    old: string = fmt.tprintf("%s/odin_vm", home)
    if os.exists(old) { return strings.clone(old, allocator) }
    return fmt.aprintf("%s/vm", tools_dir, allocator = allocator)
}

// The release of the compiler on this computer, from what `odin version` says ("odin version dev-2026-12:abc" -> "dev-2026-12"), "" when it says something else
ReleaseOf :: proc(version_line: string) -> string {
    fields: []string = strings.fields(version_line, context.temp_allocator)
    if len(fields) < 3 { return "" }
    word: string = fields[2]
    if colon := strings.index_byte(word, ':'); colon >= 0 { word = word[:colon] }
    word = strings.trim_suffix(word, "-nightly")
    return word if strings.has_prefix(word, "dev-") && len(word) == len("dev-2026-12") else ""
}

@(private)
qemu_program :: proc(machine: Machine, program: string) -> string {
    return fmt.tprintf("%s/%s%s", machine.qemu, program, ".exe" if ODIN_OS == .Windows else "")
}

@(private)
ssh_options :: proc(machine: Machine, command: ^[dynamic]string) {
    append(command, "-i", fmt.tprintf("%s/key", machine.dir), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8")
}

@(private)
ssh_command :: proc(machine: Machine, script: string) -> []string {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "ssh", "-p", SSH_PORT)
    ssh_options(machine, &command)
    append(&command, "dev@127.0.0.1", script)
    return command[:]
}

MachineAnswers :: proc(machine: Machine) -> bool {
    return Run(ssh_command(machine, "true"), {timeout = 30 * time.Second}).code == 0
}

// A command in the machine, its output goes to this screen. Its exit code.
MachineRun :: proc(machine: Machine, script: string) -> int {
    process, start_error := os.process_start({command = ssh_command(machine, script), stdout = os.stdout, stderr = os.stderr})
    if start_error != nil { return 127 }
    state, error := os.process_wait(process)
    return state.exit_code if error == nil else 127
}

MachineStart :: proc(machine: Machine) -> int {
    if MachineAnswers(machine) {
        fmt.println("already running")
        return 0
    }
    if !os.exists(fmt.tprintf("%s/disk.qcow2", machine.dir)) {
        fmt.println("the machine is not set up yet: vm setup")
        return 1
    }
    if !machine_boot(machine, false) { return 1 }
    return machine_wait(machine, 240)
}

MachineStop :: proc(machine: Machine) -> int {
    if !MachineAnswers(machine) {
        fmt.println("not running")
        return 0
    }
    Run(ssh_command(machine, "sudo poweroff"), {timeout = 30 * time.Second})
    fmt.println("powering off")
    return 0
}

@(private)
machine_boot :: proc(machine: Machine, seed: bool) -> bool {
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    firmware: string = fmt.tprintf("%s/share/edk2-aarch64-code.fd", machine.qemu)
    if !os.exists(firmware) { firmware = "/usr/share/qemu-efi-aarch64/QEMU_EFI.fd" }
    append(&arguments, qemu_program(machine, "qemu-system-aarch64"), "-M", "virt", "-cpu", "max", "-accel", "tcg,thread=multi")
    append(&arguments, "-smp", machine.cpus if machine.cpus != "" else "8", "-m", machine.memory if machine.memory != "" else "8192")
    append(&arguments, "-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", firmware))
    append(&arguments, "-drive", fmt.tprintf("if=pflash,format=raw,file=%s/vars.fd", machine.dir))
    append(&arguments, "-drive", fmt.tprintf("file=%s/disk.qcow2,if=virtio,format=qcow2", machine.dir))
    append(&arguments, "-netdev", fmt.tprintf("user,id=n0,hostfwd=tcp:127.0.0.1:%s-:22", SSH_PORT), "-device", "virtio-net-pci,netdev=n0")
    if seed { append(&arguments, "-smbios", fmt.tprintf("type=1,serial=ds=nocloud;s=http://10.0.2.2:%d/", SEED_PORT)) }
    append(&arguments, "-display", "none", "-serial", fmt.tprintf("file:%s/console.log", machine.dir))
    return start_detached(arguments[:], fmt.tprintf("%s/qemu.log", machine.dir))
}

@(private)
machine_wait :: proc(machine: Machine, seconds: int) -> int {
    fmt.printf("waiting for the machine (up to %d s)", seconds)
    started: time.Tick = time.tick_now()
    for time.duration_seconds(time.tick_since(started)) < f64(seconds) {
        if MachineAnswers(machine) {
            fmt.println(" up")
            return 0
        }
        fmt.print(".")
        time.sleep(4 * time.Second)
    }
    fmt.println(" no answer (see console.log in the machine's folder)")
    return 1
}

@(private = "file")
seed_files: [2]string       // meta-data, user-data

// Downloads the image, makes the key and the disk, boots once (the machine installs git, clang and Odin, about 10 minutes). `release` is the compiler to install (ReleaseOf).
MachineSetup :: proc(machine: Machine, release: string) -> int {
    if release == "" {
        fmt.println("the release of this computer's compiler could not be read from `odin version`")
        return 1
    }
    if !os.exists(machine.dir) && os.make_directory_all(machine.dir) != nil {
        fmt.println("cannot make", machine.dir)
        return 1
    }
    key: string = fmt.tprintf("%s/key", machine.dir)
    if !os.exists(key) && Run({"ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "cross-dev-vm", "-f", key}).code != 0 {
        fmt.println("ssh-keygen failed")
        return 1
    }
    disk: string = fmt.tprintf("%s/disk.qcow2", machine.dir)
    if !os.exists(disk) {
        image: string = fmt.tprintf("%s/base.img", machine.dir)
        if !os.exists(image) {
            fmt.println("downloading the image (about 600 MB)...")
            partial: string = fmt.tprintf("%s.part", image)
            if Run({"curl", "-fL", "-sS", "-o", partial, IMAGE_URL}).code != 0 || os.rename(partial, image) != nil {
                fmt.println("the download failed")
                return 1
            }
        }
        if ran := Run({qemu_program(machine, "qemu-img"), "create", "-q", "-f", "qcow2", "-b", image, "-F", "qcow2", disk, "30G"}); ran.code != 0 {
            fmt.println(ran.text)
            return 1
        }
    }
    vars: string = fmt.tprintf("%s/vars.fd", machine.dir)
    if !os.exists(vars) {
        source: string = fmt.tprintf("%s/share/edk2-arm-vars.fd", machine.qemu)
        data, error := os.read_entire_file(source, context.temp_allocator)
        if error != nil || os.write_entire_file(vars, data) != nil {
            fmt.println("cannot copy the firmware variables from", source)
            return 1
        }
    }
    public, _ := os.read_entire_file(fmt.tprintf("%s.pub", key), context.temp_allocator)
    seed_files[0] = "instance-id: odin-arm64\nlocal-hostname: odinvm\n"
    seed_files[1] = fmt.aprintf(`#cloud-config
users:
  - name: dev
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    lock_passwd: true
    ssh_authorized_keys:
      - %s
package_update: true
packages: [git, clang, llvm, make, curl, ca-certificates]
runcmd:
  - mkdir -p /opt/odin
  - curl -sSL -o /tmp/odin.tgz https://github.com/odin-lang/Odin/releases/download/%s/odin-linux-arm64-%s.tar.gz
  - tar -xzf /tmp/odin.tgz -C /opt/odin --strip-components=1 || tar -xzf /tmp/odin.tgz -C /opt/odin
  - ln -sf /opt/odin/odin /usr/local/bin/odin
  - touch /var/lib/odin-vm-ready
`, strings.trim_space(string(public)), release, release)
    thread.create_and_start(seed_server)
    if !machine_boot(machine, true) { return 1 }
    fmt.println("first boot: the machine installs git, clang and Odin", release, "(about 10 minutes)")
    if machine_wait(machine, 900) != 0 { return 1 }
    for _ in 0 ..< 150 {
        if Run(ssh_command(machine, "test -f /var/lib/odin-vm-ready"), {timeout = 30 * time.Second}).code == 0 {
            version: Ran = Run(ssh_command(machine, "odin version"), {timeout = 60 * time.Second})
            fmt.println("ready:", strings.trim_space(version.text))
            return version.code
        }
        time.sleep(6 * time.Second)
    }
    fmt.println("the machine did not finish installing: ssh in and look at /var/log/cloud-init-output.log")
    return 1
}

// The machine asks for its first configuration over http at the address of this computer (QEMU's user network: 10.0.2.2)
@(private = "file")
seed_server :: proc() {
    socket, error := net.listen_tcp({address = net.IP4_Loopback, port = SEED_PORT})
    if error != nil { return }
    for {
        client, _, accept_error := net.accept_tcp(socket)
        if accept_error != nil { continue }
        net.set_blocking(client, true)
        buffer: [2048]byte
        count, _ := net.recv_tcp(client, buffer[:])
        request: string = string(buffer[:max(count, 0)])
        body: string
        status: string = "200 OK"
        switch {
        case strings.has_prefix(request, "GET /meta-data"): body = seed_files[0]
        case strings.has_prefix(request, "GET /user-data"): body = seed_files[1]
        case strings.has_prefix(request, "GET /vendor-data"):
        case: status = "404 Not Found"
        }
        response: string = fmt.tprintf("HTTP/1.1 %s\r\nContent-Length: %d\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n%s", status, len(body), body)
        net.send_tcp(client, transmute([]byte)response)
        net.close(client)
    }
}

// The name of the folder a project gets in the machine: the last part of its path, only characters a shell leaves alone
ProjectName :: proc(root: string, allocator := context.temp_allocator) -> string {
    forward, _ := strings.replace_all(root, "\\", "/", context.temp_allocator)
    forward = strings.trim_right(forward, "/")
    base: string = forward[strings.last_index_byte(forward, '/') + 1:]
    builder: strings.Builder = strings.builder_make(allocator)
    for c in base {
        switch c {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '-': strings.write_rune(&builder, c)
        case: strings.write_rune(&builder, '_')
        }
    }
    return strings.to_string(builder) if strings.builder_len(builder) > 0 else "project"
}

// Copies the git project at `root` as it is now (committed or not, ignored files left out) into `~/work/<name>` of the machine, replacing what was there
MachineSync :: proc(machine: Machine, root: string) -> int {
    name: string = ProjectName(root)
    tracked: Ran = Run({"git", "-C", root, "-c", "core.quotepath=off", "ls-files", "--recurse-submodules"})
    new_files: Ran = Run({"git", "-C", root, "-c", "core.quotepath=off", "ls-files", "--others", "--exclude-standard"})
    if tracked.code != 0 || new_files.code != 0 {
        fmt.println(root, "is not a git project")
        return 1
    }
    list: strings.Builder = strings.builder_make(context.temp_allocator)
    for text in ([]string{tracked.text, new_files.text}) {
        rest: string = text
        for line in strings.split_lines_iterator(&rest) {
            // a file that was deleted and not yet committed, and an untracked folder that is a repository of its own, are left out
            if line != "" && os.is_file(fmt.tprintf("%s/%s", root, line)) { fmt.sbprintf(&list, "%s\n", line) }
        }
    }
    list_path: string = fmt.tprintf("%s/sync.list", machine.dir)
    archive: string = fmt.tprintf("%s/sync.tar.gz", machine.dir)
    defer { os.remove(list_path); os.remove(archive) }
    if os.write_entire_file(list_path, strings.to_string(list)) != nil { return 1 }
    tar: string = "C:/Windows/System32/tar.exe" when ODIN_OS == .Windows else "tar"
    if ran := Run({tar, "-czf", archive, "-C", root, "-T", list_path}); ran.code != 0 {
        fmt.println("packing failed:", ran.text)
        return 1
    }
    copy_command: [dynamic]string
    copy_command.allocator = context.temp_allocator
    append(&copy_command, "scp", "-P", SSH_PORT)
    ssh_options(machine, &copy_command)
    append(&copy_command, archive, "dev@127.0.0.1:/tmp/sync.tar.gz")
    if ran := Run(copy_command[:]); ran.code != 0 {
        fmt.println("copying failed:", ran.text)
        return 1
    }
    // a git project there too, tools find their files through git
    return MachineRun(machine, fmt.tprintf("rm -rf ~/work/%s && mkdir -p ~/work/%s && tar -xzf /tmp/sync.tar.gz -C ~/work/%s && cd ~/work/%s && git init -q && git -c core.safecrlf=false add -A -f && git -c user.name=cross_dev -c user.email=cross_dev@localhost commit -qm copy", name, name, name, name))
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_release_and_the_project_name_are_read :: proc(t: ^testing.T) {
    testing.expect_value(t, ReleaseOf("odin version dev-2026-12:abc123"), "dev-2026-12")
    testing.expect_value(t, ReleaseOf("odin.exe version dev-2026-01-nightly:x"), "dev-2026-01")
    testing.expect_value(t, ReleaseOf("something else"), "")
    testing.expect_value(t, ProjectName(`C:\work\my project\`), "my_project")
    testing.expect_value(t, ProjectName("/home/me/odin_utilities"), "odin_utilities")
}
