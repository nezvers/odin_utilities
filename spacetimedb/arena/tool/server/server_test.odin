#+build !js
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import st "../../.."
import wait_for "../../../../timed_wait"
import game_lib "../../game"
import session "../../session"
import pcap "../../../../process_capture"

// The headless server as a program of its own: it is built and started, its invite is read from what it prints, a guest in this process joins (the reply
// code goes into the server's standard input), plays through the tunnel, and sees the world the server keeps.
@(test)
test_a_guest_joins_the_server_without_window :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    folder: string = "arena_server_tool_test"
    os.make_directory_all(folder)
    defer os.remove_all(folder)
    // the whole path: Windows does not start "folder/server.exe" ("Not_Exist")
    absolute, path_error := os.get_absolute_path(folder, context.temp_allocator)
    if !testing.expect(t, path_error == nil) { return }
    program: string = fmt.tprintf("%s/server.exe" if ODIN_OS == .Windows else "%s/server.bin", absolute)
    build_state, _, build_text, build_error := pcap.Exec({command = {"odin", "build", #directory, "-strict-style", "-vet", fmt.tprintf("-out:%s", program)}}, context.temp_allocator)
    if !testing.expectf(t, build_error == nil && build_state.exit_code == 0, "the server does not build: %s", string(build_text)) { return }

    in_read, in_write, pipe_error := os.pipe()
    testing.expect(t, pipe_error == nil)
    process, start_error := os.process_start({
        command = {program, "--loopback", "--port", "3160", "--root", fmt.tprintf("%s/root", folder), "--invite-file", fmt.tprintf("%s/invite.txt", folder)},
        stdin = in_read,
    })
    if !testing.expect(t, start_error == nil) { return }
    defer {
        // the program started the server as its own child: end the whole tree (a plain kill would leave the server running)
        if ODIN_OS == .Windows {
            _, _, _, _ = pcap.Exec({command = {"taskkill", "/F", "/T", "/PID", fmt.tprintf("%d", process.pid)}}, context.temp_allocator)
        } else {
            _, _, _, _ = pcap.Exec({command = {"pkill", "-f", folder}}, context.temp_allocator)
            _ = os.process_kill(process)
        }
        _, _ = os.process_wait(process)
        os.close(in_read)
        os.close(in_write)
    }

    invite: string
    for deadline := wait_for.DeadlineStart(90); !wait_for.DeadlineExpired(&deadline); {
        data, _ := os.read_entire_file(fmt.tprintf("%s/invite.txt", folder), context.temp_allocator)
        if len(data) > 0 {
            invite = strings.clone(strings.trim_space(string(data)), context.temp_allocator)
            break
        }
        time.sleep(100 * time.Millisecond)
    }
    if !testing.expect(t, invite != "", "the server wrote no invite") { return }

    guest := new(session.Guest)
    defer free(guest)
    testing.expect(t, session.GuestJoin(guest, invite, {loopback = true, name = "Tester"}), guest.error)
    defer session.GuestStop(guest)
    reply: string = fmt.tprintf("%s\n", session.GuestReply(guest))
    _, write_error := os.write(in_write, transmute([]u8)reply)
    testing.expect(t, write_error == nil)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        session.GuestUpdate(guest)
        if session.GuestConnected(guest) { break }
        time.sleep(time.Millisecond)
    }
    if !testing.expect(t, session.GuestConnected(guest), "the guest did not connect") { return }

    testing.expect(t, session.GuestStartTunnel(guest))
    session.SetIdle(guest)
    defer session.ClearIdle()
    game := new(game_lib.Game)
    defer free(game)
    testing.expect(t, game_lib.GameOpen(game, session.GuestEndpoint(guest), "Tester"), game.error)
    defer game_lib.GameClose(game)
    ready: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        session.GuestUpdate(guest)
        game_lib.GamePoll(game)
        if game.phase == .PLAYING && game.player_count == 1 && game.coin_count > 0 { ready = true; break }
        time.sleep(time.Millisecond)
    }
    testing.expectf(t, ready, "the guest sees itself and the coins of the server: %d players, %d coins (%s)", game.player_count, game.coin_count, game.error)
    if !ready { return }

    // `status` is answered (its text goes to the console of the server, which a test cannot read), then `stop` ends the program by itself with exit code 0 and takes the game server with it
    game_lib.GameClose(game)
    session.GuestStop(guest)
    session.ClearIdle()
    _, _ = os.write(in_write, transmute([]u8)string("status\n"))
    time.sleep(300 * time.Millisecond)
    _, _ = os.write(in_write, transmute([]u8)string("stop\n"))
    state, wait_error := os.process_wait(process, 30 * time.Second)
    testing.expectf(t, wait_error == nil && state.exited && state.exit_code == 0, "stop ends the server cleanly: %v %v", wait_error, state)
    endpoint, dial_error := net.dial_tcp_from_hostname_and_port_string("127.0.0.1:3160")
    if dial_error == nil { net.close(endpoint) }
    testing.expect(t, dial_error != nil, "the game server is gone with the program")
}
