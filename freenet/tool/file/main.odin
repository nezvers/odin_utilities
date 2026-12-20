#+build !js
package main

// A file over the public Freenet network (`freenet/light/transfer.odin`): the secret names the contracts and seals the chunks, so two programs
// that share only the secret find each other.
//
//   odin run freenet/tool/file -- send <secret> <path> [--lanes N]
//   odin run freenet/tool/file -- receive <secret> <path>
//   odin run freenet/tool/file -- selftest [--kb 1000] [--lanes 4]     both ends in this process, the real gateways, bytes compared

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"

import fn "../.."
import light "../../light"

FileEnd :: struct {
    handle: ^os.File,
    path: string,
}

source :: proc(user: rawptr, offset: u64, out: []u8) -> int {
    end: ^FileEnd = cast(^FileEnd)user
    count, error := os.read_at(end.handle, out, i64(offset))
    return count if error == nil || error == .EOF else -1
}

sink :: proc(user: rawptr, offset: u64, data: []u8) -> bool {
    end: ^FileEnd = cast(^FileEnd)user
    count, error := os.write_at(end.handle, data, i64(offset))
    return error == nil && count == len(data)
}

// Memory as the file (selftest): a slice for the sender, a slice for the receiver.
Bytes :: struct {
    data: []u8,
}

memorySource :: proc(user: rawptr, offset: u64, out: []u8) -> int {
    bytes: ^Bytes = cast(^Bytes)user
    return copy(out, bytes.data[offset:])
}

memorySink :: proc(user: rawptr, offset: u64, data: []u8) -> bool {
    bytes: ^Bytes = cast(^Bytes)user
    if int(offset) + len(data) > len(bytes.data) {
        return false
    }
    copy(bytes.data[offset:], data)
    return true
}

main :: proc() {
    if len(os.args) < 2 {
        fmt.println("usage: send <secret> <path> | receive <secret> <path> | selftest [--kb N] [--lanes N]")
        return
    }
    lanes: int
    kb: int = 1000
    for i := 2; i + 1 < len(os.args); i += 1 {
        switch os.args[i] {
        case "--lanes":
            lanes, _ = strconv.parse_int(os.args[i + 1])
        case "--kb":
            kb, _ = strconv.parse_int(os.args[i + 1])
        }
    }
    options: light.TransferOptions = {lanes = lanes}
    started: time.Tick = time.tick_now()
    clock :: proc(started: time.Tick) -> i64 {
        return i64(time.duration_milliseconds(time.tick_since(started)))
    }
    switch os.args[1] {
    case "send":
        if len(os.args) < 4 {
            return
        }
        handle, error := os.open(os.args[3])
        if error != nil {
            fmt.eprintln("cannot open", os.args[3])
            return
        }
        defer os.close(handle)
        size, _ := os.file_size(handle)
        end: FileEnd = {handle, os.args[3]}
        transfer := new(light.Transfer)
        defer free(transfer)
        contract: []u8 = fn.CHUNK_CONTRACT
        light.TransferSend(transfer, os.args[2], os.args[3], u64(size), contract, source, &end, options)
        run(transfer, started)
    case "receive":
        if len(os.args) < 4 {
            return
        }
        handle, error := os.open(os.args[3], {.Write, .Create, .Trunc})
        if error != nil {
            fmt.eprintln("cannot write", os.args[3])
            return
        }
        defer os.close(handle)
        end: FileEnd = {handle, os.args[3]}
        transfer := new(light.Transfer)
        defer free(transfer)
        contract: []u8 = fn.CHUNK_CONTRACT
        light.TransferReceive(transfer, os.args[2], contract, sink, &end, options)
        run(transfer, started)
    case "selftest":
        original: []u8 = make([]u8, kb * 1024)
        copied: []u8 = make([]u8, kb * 1024)
        defer delete(original)
        defer delete(copied)
        crypto.rand_bytes(original)
        secret: string = fmt.tprintf("selftest-%d-%d", fn.RoomWallMs(), os.get_pid())
        out, in_: Bytes = {original}, {copied}
        sender, receiver := new(light.Transfer), new(light.Transfer)
        defer free(sender)
        defer free(receiver)
        contract: []u8 = fn.CHUNK_CONTRACT
        light.TransferSend(sender, secret, "selftest.bin", u64(len(original)), contract, memorySource, &out, options)
        light.TransferReceive(receiver, secret, contract, memorySink, &in_, options)
        last_print: i64
        for sender.state != .DONE && sender.state != .FAILED && receiver.state != .FAILED && clock(started) < 600_000 {
            light.TransferUpdate(sender, clock(started))
            light.TransferUpdate(receiver, clock(started))
            if clock(started) - last_print > 2000 {
                last_print = clock(started)
                done, _, _ := light.TransferProgress(receiver)
                fmt.printfln("t %d s: sender %v, receiver %v, %d kB written", clock(started) / 1000, sender.state, receiver.state, done / 1024)
            }
            time.sleep(time.Millisecond)
        }
        for receiver.state != .DONE && receiver.state != .FAILED && clock(started) < 600_000 {
            light.TransferUpdate(receiver, clock(started))
            light.TransferUpdate(sender, clock(started))
            time.sleep(time.Millisecond)
        }
        elapsed: f64 = f64(clock(started)) / 1000
        same: bool = mem.compare(original, copied) == 0
        fmt.printfln("%d kB through in %.1f s: %.1f kB/s, bytes %s, sender %v %q, receiver %v %q, name %q", kb, elapsed, f64(kb) / elapsed,
            "equal" if same else "DIFFERENT", sender.state, sender.error, receiver.state, receiver.error, light.TransferName(receiver))
        light.TransferClose(sender)
        light.TransferClose(receiver)
    }
}

run :: proc(transfer: ^light.Transfer, started: time.Tick) {
    last_print: i64
    for transfer.state != .DONE && transfer.state != .FAILED {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(started)))
        light.TransferUpdate(transfer, now)
        if now - last_print > 2000 {
            last_print = now
            done, size, _ := light.TransferProgress(transfer)
            fmt.printfln("t %d s: %v, %d of %d kB %s", now / 1000, transfer.state, done / 1024, size / 1024, light.TransferName(transfer))
        }
        time.sleep(time.Millisecond)
    }
    fmt.printfln("%v %s", transfer.state, transfer.error)
    light.TransferClose(transfer)
}
