package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"

// A Linux ARM64 virtual machine (QEMU, Ubuntu 24.04) to run the tests on a system this PC is not: GitHub runs are the last resort, this is the
// next one before it. Windows runs the tests here, WSL covers Linux x86_64, this covers ARM64. macOS cannot be emulated.
//
//   odin run tool/vm -- setup           download the image, make the key and the disk, first boot (installs git, clang, Odin), about 10 minutes
//   odin run tool/vm -- start           boot it (detached) and wait until ssh answers
//   odin run tool/vm -- stop            power it off
//   odin run tool/vm -- status
//   odin run tool/vm -- run <command>   one command in the machine, its output here
//   odin run tool/vm -- test <packages> the pushed commit of this checkout plus its uncommitted changes of tracked files, then `odin run tool/test -- <packages>` there
//
// Where things are: ODIN_VM_DIR (the image, disk, key; default `<home>/odin_vm`), ODIN_QEMU_DIR (the folder of qemu-system-aarch64; default: PATH).
// The emulation is slow (a few times slower than a real machine, more for the compiler): test the packages that matter for ARM, not all of them.

IMAGE_URL :: "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-arm64.img"
ODIN_RELEASE :: "dev-2026-12"                            // the compiler of the machine: the release that matches the one on this PC (`odin version`)
SSH_PORT :: "2222"
SEED_PORT :: 8099
CPUS :: "8"
MEMORY :: "8192"
REPOSITORY :: "https://github.com/nezvers/odin_utilities.git"

main :: proc() {
    args: []string = os.args[1:]
    if len(args) == 0 {
        fmt.println("usage: odin run tool/vm -- setup | start | stop | status | run <command> | test <packages>")
        os.exit(2)
    }
    switch args[0] {
    case "setup":
        os.exit(Setup())
    case "start":
        os.exit(Start())
    case "stop":
        os.exit(Stop())
    case "status":
        fmt.println("running" if SshOk() else "not answering (odin run tool/vm -- start)")
    case "run":
        os.exit(Ssh(strings.join(args[1:], " ", context.temp_allocator)))
    case "test":
        os.exit(Test(args[1:]))
    case:
        fmt.println("unknown command", args[0])
        os.exit(2)
    }
}

VmDir :: proc() -> string {
    if dir := os.get_env("ODIN_VM_DIR", context.temp_allocator); dir != "" {
        return dir
    }
    home: string = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
    return fmt.tprintf("%s/odin_vm", home)
}

Qemu :: proc(program: string) -> string {
    suffix: string = ".exe" if ODIN_OS == .Windows else ""
    if dir := os.get_env("ODIN_QEMU_DIR", context.temp_allocator); dir != "" {
        return fmt.tprintf("%s/%s%s", dir, program, suffix)
    }
    return fmt.tprintf("%s%s", program, suffix)
}

// The pieces of the firmware that QEMU ships (a folder `share` next to the programs).
Firmware :: proc() -> string {
    if dir := os.get_env("ODIN_QEMU_DIR", context.temp_allocator); dir != "" {
        return fmt.tprintf("%s/share/edk2-aarch64-code.fd", dir)
    }
    return "/usr/share/qemu-efi-aarch64/QEMU_EFI.fd"
}

Run :: proc(command: []string, show: bool = true) -> (code: int, output: string) {
    state, stdout, stderr, err := os.process_exec({command = command}, context.temp_allocator)
    if err != nil {
        if show {
            fmt.eprintfln("cannot run %s: %v", command[0], err)
        }
        return 127, ""
    }
    if show && len(stderr) > 0 {
        fmt.eprint(string(stderr))
    }
    return state.exit_code, string(stdout)
}

SshArguments :: proc(command: string) -> []string {
    key: string = fmt.tprintf("%s/key", VmDir())
    result: []string = make([]string, 15, context.temp_allocator)
    copy(result, []string{"ssh", "-i", key, "-p", SSH_PORT, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL" if ODIN_OS == .Windows else "UserKnownHostsFile=/dev/null",
        "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8", "dev@127.0.0.1", command})
    return result
}

SshOk :: proc() -> bool {
    code, _ := Run(SshArguments("true"), false)
    return code == 0
}

// A command in the machine, its output goes to this screen. Returns its exit code.
Ssh :: proc(command: string) -> int {
    state, err := os.process_wait(os.process_start({command = SshArguments(command), stdout = os.stdout, stderr = os.stderr}) or_else {})
    if err != nil {
        return 127
    }
    return state.exit_code
}

Start :: proc() -> int {
    if SshOk() {
        fmt.println("already running")
        return 0
    }
    vm: string = VmDir()
    if !os.exists(fmt.tprintf("%s/disk.qcow2", vm)) {
        fmt.println("not set up: odin run tool/vm -- setup")
        return 1
    }
    if !Boot(false) {
        return 1
    }
    return WaitSsh(240)
}

Boot :: proc(seed: bool) -> bool {
    vm: string = VmDir()
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, Qemu("qemu-system-aarch64"), "-M", "virt", "-cpu", "max", "-accel", "tcg,thread=multi", "-smp", CPUS, "-m", MEMORY)
    append(&arguments, "-drive", fmt.tprintf("if=pflash,format=raw,readonly=on,file=%s", Firmware()))
    append(&arguments, "-drive", fmt.tprintf("if=pflash,format=raw,file=%s/vars.fd", vm))
    append(&arguments, "-drive", fmt.tprintf("file=%s/disk.qcow2,if=virtio,format=qcow2", vm))
    append(&arguments, "-netdev", fmt.tprintf("user,id=n0,hostfwd=tcp:127.0.0.1:%s-:22", SSH_PORT), "-device", "virtio-net-pci,netdev=n0")
    if seed {
        append(&arguments, "-smbios", fmt.tprintf("type=1,serial=ds=nocloud;s=http://10.0.2.2:%d/", SEED_PORT))
    }
    append(&arguments, "-display", "none", "-serial", fmt.tprintf("file:%s/console.log", vm))
    log, log_error := os.open(fmt.tprintf("%s/qemu.log", vm), {.Write, .Create, .Trunc}, {.Read_User, .Write_User})
    if log_error != nil {
        fmt.eprintln("cannot write", vm)
        return false
    }
    _, error := os.process_start({command = arguments[:], stdout = log, stderr = log})
    if error != nil {
        fmt.eprintfln("cannot start %s: %v (ODIN_QEMU_DIR?)", arguments[0], error)
        return false
    }
    return true
}

WaitSsh :: proc(seconds: int) -> int {
    fmt.printf("waiting for the machine (up to %d s)", seconds)
    for _ in 0 ..< seconds / 4 {
        if SshOk() {
            fmt.println(" up")
            return 0
        }
        fmt.print(".")
        time.sleep(4 * time.Second)
    }
    fmt.println(" no answer (see console.log in the vm folder)")
    return 1
}

Stop :: proc() -> int {
    if !SshOk() {
        fmt.println("not running")
        return 0
    }
    Run(SshArguments("sudo poweroff"), false)
    fmt.println("powering off")
    return 0
}

// ------------------------------------------------------------------------------------------------------------------ setup

@(private = "file")
seed_files: [3]string                                    // meta-data, user-data, vendor-data

Setup :: proc() -> int {
    vm: string = VmDir()
    os.make_directory_all(vm)
    image: string = fmt.tprintf("%s/base.img", vm)
    if !os.exists(image) {
        fmt.println("downloading the image (about 600 MB)...")
        if code, _ := Run({"curl", "-L", "-sS", "-o", image, IMAGE_URL}); code != 0 {
            return 1
        }
    }
    key: string = fmt.tprintf("%s/key", vm)
    if !os.exists(key) {
        if code, _ := Run({"ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "odin-vm", "-f", key}); code != 0 {
            return 1
        }
    }
    public, _ := os.read_entire_file(fmt.tprintf("%s.pub", key), context.temp_allocator)
    disk: string = fmt.tprintf("%s/disk.qcow2", vm)
    if !os.exists(disk) {
        if code, _ := Run({Qemu("qemu-img"), "create", "-q", "-f", "qcow2", "-b", image, "-F", "qcow2", disk, "30G"}); code != 0 {
            return 1
        }
    }
    vars: string = fmt.tprintf("%s/vars.fd", vm)
    if !os.exists(vars) {
        source: string = fmt.tprintf("%s/share/edk2-arm-vars.fd", os.get_env("ODIN_QEMU_DIR", context.temp_allocator))
        data, error := os.read_entire_file(source, context.temp_allocator)
        if error != nil || os.write_entire_file(vars, data) != nil {
            fmt.eprintln("cannot copy the firmware variables from", source, "(ODIN_QEMU_DIR?)")
            return 1
        }
    }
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
`, strings.trim_space(string(public)), ODIN_RELEASE, ODIN_RELEASE)
    seed_files[2] = ""
    thread.create_and_start(SeedServer)
    if !Boot(true) {
        return 1
    }
    fmt.println("first boot: the machine installs git, clang and Odin (about 10 minutes)")
    if WaitSsh(900) != 0 {
        return 1
    }
    for _ in 0 ..< 150 {
        if code, _ := Run(SshArguments("test -f /var/lib/odin-vm-ready"), false); code == 0 {
            version_code, version := Run(SshArguments("odin version"), false)
            fmt.printfln("ready: %s", strings.trim_space(version))
            return version_code
        }
        time.sleep(6 * time.Second)
    }
    fmt.println("the machine did not finish installing: ssh in and look at /var/log/cloud-init-output.log")
    return 1
}

// The machine asks for its first configuration over http at the address of the host (QEMU's user network: 10.0.2.2).
SeedServer :: proc() {
    socket, error := net.listen_tcp({address = net.IP4_Loopback, port = SEED_PORT})
    if error != nil {
        return
    }
    for {
        client, _, accept_error := net.accept_tcp(socket)
        if accept_error != nil {
            continue
        }
        net.set_blocking(client, true)
        buffer: [2048]byte
        count, _ := net.recv_tcp(client, buffer[:])
        request: string = string(buffer[:max(count, 0)])
        body: string
        status: string = "200 OK"
        switch {
        case strings.has_prefix(request, "GET /meta-data"):
            body = seed_files[0]
        case strings.has_prefix(request, "GET /user-data"):
            body = seed_files[1]
        case strings.has_prefix(request, "GET /vendor-data"):
            body = seed_files[2]
        case:
            status = "404 Not Found"
        }
        response: string = fmt.tprintf("HTTP/1.1 %s\r\nContent-Length: %d\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n%s", status, len(body), body)
        net.send_tcp(client, transmute([]byte)response)
        net.close(client)
    }
}

// ------------------------------------------------------------------------------------------------------------------ test

Test :: proc(packages: []string) -> int {
    if len(packages) == 0 {
        fmt.println("usage: odin run tool/vm -- test <package> ...")
        return 2
    }
    if !SshOk() && Start() != 0 {
        return 1
    }
    code, head := Run({"git", "rev-parse", "HEAD"})
    if code != 0 {
        return 1
    }
    sha: string = strings.trim_space(head)
    // the commit has to be on GitHub (the machine fetches it there); what is not committed goes over as a patch
    prepare: string = fmt.tprintf("cd ~ && ([ -d odin_utilities ] || git clone -q %s) && cd odin_utilities && git fetch -q origin && git checkout -q -f %s && git clean -fdq && git reset -q --hard %s", REPOSITORY, sha, sha)
    if code = Ssh(prepare); code != 0 {
        fmt.println("the machine could not check out", sha[:10], "(is it pushed?)")
        return 1
    }
    _, patch := Run({"git", "diff", "HEAD"}, false)
    if len(patch) > 0 {
        file := fmt.tprintf("%s/local.patch", VmDir())
        if os.write_entire_file(file, transmute([]byte)patch) != nil {
            return 1
        }
        key: string = fmt.tprintf("%s/key", VmDir())
        // a copy first: a file handle given as stdin did not reach the remote command on Windows
        copied, _ := Run({"scp", "-i", key, "-P", SSH_PORT, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL" if ODIN_OS == .Windows else "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", file, "dev@127.0.0.1:/tmp/local.patch"})
        if copied != 0 || Ssh("cd ~/odin_utilities && git apply --whitespace=nowarn /tmp/local.patch") != 0 {
            fmt.println("the uncommitted changes did not apply (new files are not sent: commit them first)")
            return 1
        }
        fmt.println("sent the uncommitted changes of tracked files")
    }
    return Ssh(fmt.tprintf("cd ~/odin_utilities && odin run tool/test -- %s", strings.join(packages, " ", context.temp_allocator)))
}
