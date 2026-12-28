package main

// Runs the live tests of the freenet library against nodes that it starts itself: one gateway and two peers on loopback addresses of their own, so
// they never touch a node of the person who runs it. The node program is `freenet` from the PATH or FREENET_BIN (a release of freenet-core).
//
//   odin run freenet/tool/room            starts three nodes, runs `odin test freenet/local_node` with FREENET_PORTS set, stops the nodes
//   odin run freenet/tool/room -- up      starts them and keeps them, prints the FREENET_PORTS line; `-- down` stops them
//   odin run freenet/tool/room -- check   exit 0 when the node program is there, 3 when it is not (`tool/test` runs the live tests only then)

import "core:crypto"
import "core:crypto/x25519"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import pcap "../../../process_capture"

NODES :: 3
FIRST_WS_PORT :: 7510
FIRST_NET_PORT :: 31337
SETTLE :: 12 * time.Second          // the peers need a while to find the gateway and each other

Node :: struct {
    process: os.Process,
    started: bool,
}

main :: proc() {
    os.set_working_directory(#directory + "/../../..")
    mode: string = os.args[1] if len(os.args) > 1 else "test"
    root: string = fmt.tprintf("%s/freenet_room_nodes", os.temp_dir(context.temp_allocator) or_else ".")
    if mode == "check" {
        os.exit(0 if nodeProgramThere() else 3)
    }
    if mode == "down" {
        os.exit(down(root))
    }
    nodes: [NODES]Node
    if !start(&nodes, root) {
        os.exit(2)
    }
    ports: string = fmt.tprintf("%d,%d", FIRST_WS_PORT + 1, FIRST_WS_PORT + 2)
    fmt.printfln("FREENET_PORTS=%s", ports)
    exit_code: int
    if mode == "up" {
        write_pids(&nodes, root)
        fmt.println("nodes are running; `odin run freenet/tool/room -- down` stops them")
    } else {
        exit_code = run_tests(ports)
        for &node in nodes {
            if node.started {
                _ = os.process_kill(node.process)
            }
        }
    }
    os.exit(exit_code)
}

nodeProgram :: proc() -> string {
    binary: string = os.get_env("FREENET_BIN", context.temp_allocator)
    return binary if len(binary) > 0 else "freenet"
}

nodeProgramThere :: proc() -> bool {
    state, _, _, error := pcap.Exec({command = {nodeProgram(), "--version"}}, context.temp_allocator)
    return error == nil && state.exit_code == 0
}

start :: proc(nodes: ^[NODES]Node, root: string) -> bool {
    binary: string = nodeProgram()
    os.make_directory_all(root)
    public_keys: [NODES][32]u8
    gateway_text: string
    for i in 0 ..< NODES {
        folder: string = fmt.tprintf("%s/node%d", root, i)
        os.make_directory_all(folder)
        secret: [32]u8
        crypto.rand_bytes(secret[:])
        x25519.scalarmult_basepoint(public_keys[i][:], secret[:])
        key_file: string = fmt.tprintf("%s/keypair.pem", folder)
        _ = os.write_entire_file(key_file, hex.encode(secret[:], context.temp_allocator))
        _ = os.write_entire_file(fmt.tprintf("%s/public_key.pem", folder), hex.encode(public_keys[i][:], context.temp_allocator))

        address: string = fmt.tprintf("127.%d.0.1", i + 1)
        net_port: string = fmt.tprintf("%d", FIRST_NET_PORT + i)
        command: [dynamic]string
        append(&command, binary, "network", "--data-dir", folder, "--config-dir", folder,
            "--ws-api-port", fmt.tprintf("%d", FIRST_WS_PORT + i), "--network-address", address, "--network-port", net_port,
            "--public-network-address", address, "--public-network-port", net_port, "--skip-load-from-network",
            "--transport-keypair", key_file, "--min-number-of-connections", "1", "--max-number-of-connections", "8")
        if i == 0 {
            append(&command, "--is-gateway")
            gateway_text = fmt.tprintf("%s:%s,%s", address, net_port, string(hex.encode(public_keys[0][:], context.temp_allocator)))
        } else {
            append(&command, "--gateway", gateway_text)
        }
        log, log_error := os.open(fmt.tprintf("%s/node.log", folder), {.Write, .Create, .Trunc})
        if log_error != nil {
            fmt.eprintln("cannot write the node log:", log_error)
            return false
        }
        process, error := os.process_start({
            working_dir = folder,
            command = command[:],
            env = node_environment(),
            stdout = log,
            stderr = log,
        })
        os.close(log)
        if error != nil {
            fmt.eprintfln("cannot start `%s`: %v. Install a release of freenet-core (freenet.org) and put `freenet` in the PATH, or set FREENET_BIN.", binary, error)
            return false
        }
        nodes[i] = {process, true}
        time.sleep(3 * time.Second if i == 0 else 1 * time.Second)
    }
    time.sleep(SETTLE)
    return true
}

node_environment :: proc() -> []string {
    environment: [dynamic]string
    for entry in os.environ(context.temp_allocator) or_else nil {
        append(&environment, entry)
    }
    append(&environment, "FREENET_TELEMETRY_ENABLED=false")
    return environment[:]
}

run_tests :: proc(ports: string) -> int {
    environment: [dynamic]string
    for entry in os.environ(context.temp_allocator) or_else nil {
        append(&environment, entry)
    }
    append(&environment, fmt.tprintf("FREENET_PORTS=%s", ports))
    state, stdout, stderr, error := pcap.Exec({
        command = {"odin", "test", "freenet/local_node", "-strict-style", "-vet"},
        env = environment[:],
    }, context.temp_allocator)
    fmt.print(string(stdout))
    fmt.eprint(string(stderr))
    if error != nil {
        fmt.eprintln("cannot run odin:", error)
        return 2
    }
    return state.exit_code
}

write_pids :: proc(nodes: ^[NODES]Node, root: string) {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    for node in nodes {
        fmt.sbprintfln(&builder, "%d", node.process.pid)
    }
    _ = os.write_entire_file(fmt.tprintf("%s/pids.txt", root), builder.buf[:])
}

// Stops the nodes that `up` started (by the process ids it wrote down; only those).
down :: proc(root: string) -> int {
    data, error := os.read_entire_file(fmt.tprintf("%s/pids.txt", root), context.temp_allocator)
    if error != nil {
        fmt.println("no nodes are recorded as running")
        return 0
    }
    for line in strings.split_lines(string(data), context.temp_allocator) {
        if len(line) == 0 {
            continue
        }
        kill_command: []string = {"taskkill", "/F", "/PID", line} if ODIN_OS == .Windows else {"kill", line}
        _, _, _, _ = pcap.Exec({command = kill_command}, context.temp_allocator)
    }
    os.remove(fmt.tprintf("%s/pids.txt", root))
    return 0
}
