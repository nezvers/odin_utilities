// Proves that a web page and a desktop program play together: builds demo_web, opens it in a headless browser and connects with it, twice: the page hosts
// and this program joins, then this program hosts and a page that opens its link joins. They meet through a public relay (it needs the internet) and must
// move to a direct WebRTC channel; then messages and a large one go from here and the page echoes them.
//
//   Two machines: `--page` on one opens a hosting page, prints its code and keeps it open for 90 s; `--join <code>` on the other is the
//   desktop half alone (no browser there). The code holds no '#', quote it anyway.
//
//   --relay-only      the desktop side has no WebRTC (LinkConfig.no_webrtc): measure the way through the relay
//
//   odin run tool/webcheck                      (from p2p; Chrome, Edge or Firefox)
//   odin run tool/webcheck -- --browser edge    --relay 8
//
// Exit code 0: everything came back. 1: something failed. 3: no browser.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import p2p "../.."
import "../../webrtc"
import browser_drive "../../../browser_automation"
import web_build "../../../web_build"
import web_serve "../../../web_file_server"

SOURCE :: "peer_to_peer/demo_web/game"
PINGS :: 100
BIG_SIZE :: 100_000

Server :: struct {
    server: web_serve.Server,
    stop: bool,
}

main :: proc() {
    _ = os.set_working_directory(#directory + "../../..")
    wanted: Maybe(browser_drive.Browser)
    relay: int = 4
    relay_only, page_only: bool
    remote: string
    for i := 1; i < len(os.args); i += 1 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--page":
            page_only = true
        case "--join":
            remote = value
            i += 1
        case "--relay-only":
            relay_only = true
        case "--browser":
            switch value {
            case "chrome": wanted = .CHROME
            case "edge": wanted = .EDGE
            case "firefox": wanted = .FIREFOX
            }
            i += 1
        case "--relay":
            relay = strconv.parse_int(value) or_else relay
            i += 1
        }
    }
    if page_only || remote != "" {
        os.exit(run(wanted, relay, relay_only, page_joins = false, page_only = page_only, remote = remote))
    }
    result: int = run(wanted, relay, relay_only, page_joins = false)
    if result == 0 {
        result = run(wanted, relay, relay_only, page_joins = true)
    }
    os.exit(result)
}

run :: proc(wanted: Maybe(browser_drive.Browser), relay: int, relay_only, page_joins: bool, page_only: bool = false, remote: string = "") -> int {
    browser: bool = remote == ""
    chosen, found := wanted.?
    if !found {
        chosen, found = web_build.WebBuildBrowserPick()
    }
    if browser && (!found || len(browser_drive.BrowserFind(chosen)) == 0) {
        fmt.println("no Chrome, Edge or Firefox found")
        return 3
    }

    config: web_build.WebBuildConfig = {
        source_directory = SOURCE,
        title = "p2p in a browser",
        copy_files = {"peer_to_peer/p2p.js"},
        scripts = {"p2p.js"},
        imports_js = "p2pJsImports",
        start_js = "setP2pWasmMemory(exports.memory);",
        odin_arguments = {fmt.tprintf("-define:RELAY=%d", relay), "-o:speed"},
    }
    if browser && !web_build.WebBuild(config) {
        return 1
    }

    server: ^Server = new(Server)
    if !web_serve.ServerInit(&server.server, {directory = web_build.WebBuildGetPaths(config).output_directory, port = 0}) {
        fmt.println("could not listen on a free port")
        return 1
    }
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(server, proc(server: ^Server) {
        web_serve.ServerRun(&server.server, &server.stop)
    })
    defer {
        sync.atomic_store(&server.stop, true)
        thread.join(runner)
        web_serve.ServerShutdown(&server.server)
    }

    driver: ^browser_drive.Driver = new(browser_drive.Driver)
    if browser {
        if error := browser_drive.DriverStart(driver, {browser = chosen}); error != .NONE {
            fmt.println("the browser did not start:", error, browser_drive.DriverLastError(driver))
            return 1
        }
    }
    defer if browser {
        browser_drive.DriverStop(driver)
    }
    page: string = fmt.tprintf("http://127.0.0.1:%d/", server.server.port)
    link: ^p2p.Link = new(p2p.Link)
    defer p2p.LinkClose(link)
    if !p2p.LinkInit(link, {no_webrtc = relay_only}) {
        return 1
    }
    invite: p2p.Invite
    if page_joins {
        // we host: our code goes into the address of the page
        p2p.LinkDerpBegin(link, relay, p2p.LinkNow())
        p2p.LinkGatherBegin(link, nil, p2p.LinkNow())
        began: time.Tick = time.tick_now()
        for !p2p.LinkGathered(link) && time.tick_since(began) < 15 * time.Second {
            p2p.LinkUpdate(link, p2p.LinkNow())
            time.sleep(time.Millisecond)
        }
        p2p.LinkHost(link, "desktop")
        text: [p2p.CODE_TEXT_MAX]byte
        code, ok := p2p.InviteEncode(p2p.LinkMakeInvite(link), text[:])
        if !ok || link.derp.state != .READY {
            fmt.println("could not reach the relay:", link.derp.failure)
            return 1
        }
        fmt.printfln("--- this program hosts on %s, %s joins", p2p.LinkDerpHost(link), browser_drive.BrowserName(chosen))
        if error := browser_drive.DriverNavigate(driver, fmt.tprintf("%s#%s", page, code)); error != .NONE {
            fmt.println("the page did not load:", error, browser_drive.DriverLastError(driver))
            return 1
        }
    } else {
        code: string = remote
        if browser {
            browser_drive.DriverNavigate(driver, page)
            if browser_drive.DriverWaitForLog(driver, "CODE: ", 30000) != .NONE {
                fmt.println("the page printed no code. Console:", browser_drive.DriverLog(driver), browser_drive.DriverConsoleErrors(driver))
                return 1
            }
            log: string = browser_drive.DriverLog(driver)
            code = log[strings.index(log, "CODE: ") + len("CODE: "):]
            if end := strings.index_any(code, "\r\n \""); end >= 0 {
                code = code[:end]
            }
        }
        if page_only {
            fmt.println("CODE:", code)
            os.flush(os.stdout)
            browser_drive.DriverWait(driver, 90000)
            fmt.println(browser_drive.DriverLog(driver), browser_drive.DriverConsoleErrors(driver))
            return 0
        }
        parsed: bool
        invite, parsed = p2p.InviteDecode(code)
        if !parsed || !p2p.LinkDerpBeginInvite(link, invite, p2p.LinkNow()) {
            fmt.println("the page has no relay, or printed something else:", code)
            return 1
        }
        fmt.printfln("--- %s hosts on %s, this program joins", browser_drive.BrowserName(chosen) if browser else "a page elsewhere", p2p.InviteDerpHost(&invite))
        // from another network the public address is needed too
        servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
        count: int = 0 if browser else p2p.LinkResolveStun(servers[:])
        p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
    }
    joined, connected, direct, sent_big, big_back: bool
    sent, reliable_back, unreliable_back: int
    round_trips: [dynamic]f64
    big: []byte = make([]byte, BIG_SIZE)
    echo: []byte = make([]byte, BIG_SIZE)
    for &value, i in big {
        value = u8(i * 31 + i >> 9)
    }
    started: time.Tick = time.tick_now()
    next_send: time.Tick
    big_started: time.Tick
    big_ms: f64
    for time.tick_since(started) < 40 * time.Second {
        now: i64 = p2p.LinkNow()
        p2p.LinkUpdate(link, now)
        if !page_joins && !joined && p2p.LinkGathered(link) {
            joined = p2p.LinkJoin(link, invite, "desktop", now)
        }
        for {
            event, ok := p2p.LinkPollEvent(link)
            if !ok {
                break
            }
            #partial switch event.kind {
            case .PEER_CONNECTED:
                connected = true
                p2p.LinkBigReceiveInto(link, 0, echo)
                fmt.printfln("connected in %.1f s", time.duration_seconds(time.tick_since(started)))
            case .BIG_RECEIVED:
                big_back = slice.equal(p2p.LinkBigReceived(link, 0), big)
                big_ms = time.duration_milliseconds(time.tick_since(big_started))
            }
        }
        path: p2p.PeerPath = p2p.LinkPeerPath(link, 0)
        if connected && !direct && (path == .LAN || path == .DIRECT) {
            direct = true
            fmt.printfln("direct after %.1f s", time.duration_seconds(time.tick_since(started)))
        }
        // pings: every other one reliable, 50 a second; on the path that is going to be used
        if connected && (direct || relay_only || time.tick_since(started) > 15 * time.Second) && sent < PINGS && time.tick_since(next_send) >= 20 * time.Millisecond {
            message: [9]byte
            reliable: bool = sent % 2 == 0
            message[0] = 'r' if reliable else 'u'
            stamp: i64 = i64(time.tick_since(started))
            for k in 0 ..< 8 {
                message[1 + k] = u8(stamp >> uint(8 * k))
            }
            if p2p.LinkSend(link, 0, message[:], reliable, now) {
                sent += 1
                next_send = time.tick_now()
            }
        }
        buffer: [p2p.MAX_PAYLOAD]byte
        for {
            _, length, ok := p2p.LinkReceive(link, buffer[:])
            if !ok {
                break
            }
            if length != 9 {
                continue
            }
            stamp: i64
            for k in 0 ..< 8 {
                stamp |= i64(buffer[1 + k]) << uint(8 * k)
            }
            append(&round_trips, time.duration_milliseconds(time.tick_since(started) - time.Duration(stamp)))
            if buffer[0] == 'r' {
                reliable_back += 1
            } else {
                unreliable_back += 1
            }
        }
        if connected && sent == PINGS && !sent_big && reliable_back == PINGS / 2 {
            sent_big = p2p.LinkBigSend(link, 0, big)
            big_started = time.tick_now()
        }
        if big_back {
            break
        }
        time.sleep(time.Millisecond)
    }
    if !connected && browser {
        browser_drive.DriverWait(driver, 1000)
        fmt.println("never connected. The page said:", browser_drive.DriverLog(driver), browser_drive.DriverConsoleErrors(driver))
    }
    path: p2p.PeerPath = p2p.LinkPeerPath(link, 0)
    if !relay_only && path != .LAN && path != .DIRECT {
        fmt.println("peer state:", link.peers[0].state, "rtc handle", link.rtc.peers[0].handle)
        // how far did it get?
        for place in link.rtc.native {
            if place != nil {
                rtc: ^webrtc.WebRtc = cast(^webrtc.WebRtc)place
                fmt.printfln("webrtc: %v %q, address found %v (nominated %v), DTLS %v, SCTP %v", rtc.state, rtc.failure, rtc.has_remote, rtc.nominated, rtc.dtls.phase, rtc.sctp.phase)
            }
        }
        if browser {
            fmt.println("the page said:", browser_drive.DriverLog(driver))
        }
    }
    slice.sort(round_trips[:])
    fmt.printfln("reliable %d/%d came back, unreliable %d/%d", reliable_back, PINGS / 2, unreliable_back, PINGS / 2)
    if len(round_trips) > 0 {
        fmt.printfln("path %v; round trip there and through the page: median %.0f ms, p95 %.0f ms (the page reads once a frame)", path, round_trips[len(round_trips) / 2], round_trips[len(round_trips) * 95 / 100])
    }
    fmt.printfln("%d bytes there and back: %v (%.0f ms)", BIG_SIZE, big_back, big_ms)
    if errors := browser_drive.DriverConsoleErrors(driver) if browser else ""; errors != "" {
        fmt.println("console errors:", errors)
        return 1
    }
    passed: bool = (relay_only || path == .LAN || path == .DIRECT) && reliable_back == PINGS / 2 && unreliable_back >= PINGS * 4 / 10 && big_back
    fmt.println("RESULT", "PASS" if passed else "FAIL")
    return 0 if passed else 1
}
