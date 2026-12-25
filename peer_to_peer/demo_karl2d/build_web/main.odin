// Builds the web version of the sample game into demo_karl2d/web/bin/web.
//
//   odin run demo_karl2d/build_web                  build (from p2p; works from any folder)
//   odin run demo_karl2d/build_web -- --serve       build, then serve it on a free port (printed) until stopped
//   odin run demo_karl2d/build_web -- --check       build, load it in a headless browser and report console errors (no network)
//   odin run demo_karl2d/build_web -- --play        build, then both directions, meeting at a public relay (internet) and going direct: host here without a window, a headless
//                                                   page joins by its link, a key held in the page moves its square here; then "Host a game" is clicked
//                                                   in a page and the game's own join code connects from here with the link the page made; two pages, which
//                                                   must leave the relay for a direct WebRTC channel; last, two desktop ends must not take the relay
//   --browser chrome|edge|firefox   --guest chrome|edge|firefox (the second page, default the same)   --relay N   --picture <file.png> (with --play)   --no-build
//
// Exit code 0: fine. 1: failed. 3: no browser.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import p2p "../.."
import demo_common "../../demo_common"
import browser_drive "../../../browser_automation"
import kit "../../../demo_kit"
import web_build "../../../web_build"
import web_serve "../../../web_file_server"

SOURCE :: "peer_to_peer/demo_karl2d/web"

Server :: struct {
    server: web_serve.Server,
    stop: bool,
}

main :: proc() {
    _ = os.set_working_directory(#directory + "../../..")
    serve, check, play, no_build: bool
    wanted, guest: Maybe(browser_drive.Browser)
    relay: int = demo_common.RELAY
    picture: string
    for i := 1; i < len(os.args); i += 1 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--serve": serve = true
        case "--check": check = true
        case "--play": play = true
        case "--no-build": no_build = true
        case "--relay":
            relay = strconv.parse_int(value) or_else relay
            i += 1
        case "--picture":
            picture, _ = os.get_absolute_path(value, context.allocator)
            i += 1
        case "--browser", "--guest":
            chosen: ^Maybe(browser_drive.Browser) = &wanted if os.args[i] == "--browser" else &guest
            switch value {
            case "chrome": chosen^ = .CHROME
            case "edge": chosen^ = .EDGE
            case "firefox": chosen^ = .FIREFOX
            }
            i += 1
        case:
            fmt.eprintln("unknown argument", os.args[i])
            os.exit(1)
        }
    }

    config: web_build.WebBuildConfig = {
        source_directory = SOURCE,
        title = "Coin grab",
        copy_files = {"peer_to_peer/p2p.js", "karl2d/audio_backend_web_audio.js", "karl2d/audio_backend_web_audio_processor.js"},
        scripts = {"p2p.js", "audio_backend_web_audio.js"},
        imports_js = "{ ...p2pJsImports, ...karl2dAudioJsImports }",
        start_js = "setP2pWasmMemory(exports.memory); setKarl2dAudioWasmMemory(exports.memory);",
        odin_arguments = {fmt.tprintf("-define:RELAY=%d", relay), "-o:speed"},
    }
    if !no_build && !web_build.WebBuild(config) {
        os.exit(1)
    }
    output: string = web_build.WebBuildGetPaths(config, context.allocator).output_directory
    fmt.println("the page is in", output)
    if check {
        result: web_build.WebBuildCheckResult = web_build.WebBuildCheck(config, wanted, min_colors = 4)
        fmt.printfln("page check: %v %s", result.status, result.message)
        if result.status == .NO_BROWSER { os.exit(3) }
        if result.status != .PASSED { os.exit(1) }
    }
    if play {
        result: int = play_check(output, wanted, relay, picture)
        if result == 0 {
            result = play_hosted_by_the_page(output, wanted)
        }
        if result == 0 {
            result = play_pages(output, wanted, guest)
        }
        if result == 0 {
            result = play_desktops()
        }
        os.exit(result)
    }
    if serve {
        server: ^Server = new(Server)
        // a port the system says is free, so two runs at once never meet (the address is printed)
        if !web_serve.ServerInit(&server.server, {directory = output, port = 0}) {
            fmt.eprintln("could not listen on a free port")
            os.exit(1)
        }
        fmt.printfln("open http://127.0.0.1:%d/   (join a game: add #<code>)", server.server.port)
        web_serve.ServerRun(&server.server, &server.stop)
    }
}

play_check :: proc(output: string, wanted: Maybe(browser_drive.Browser), relay: int, picture: string) -> int {
    chosen, found := wanted.?
    if !found {
        chosen, found = web_build.WebBuildBrowserPick()
    }
    if !found || len(browser_drive.BrowserFind(chosen)) == 0 {
        fmt.println("no Chrome, Edge or Firefox found")
        return 3
    }

    // the host: the game's own code without a window
    link: ^p2p.Link = new(p2p.Link)
    defer p2p.LinkClose(link)
    if !p2p.LinkInit(link) { return 1 }
    p2p.LinkProbeSet(link, p2p.PROBE_DEFAULT_MS)
    p2p.LinkDerpBegin(link, relay, p2p.LinkNow())
    p2p.LinkGatherBegin(link, nil, p2p.LinkNow())
    began: time.Tick = time.tick_now()
    for !p2p.LinkGathered(link) && time.tick_since(began) < 15 * time.Second {
        p2p.LinkUpdate(link, p2p.LinkNow())
        time.sleep(time.Millisecond)
    }
    if link.derp.state != .READY {
        fmt.println("could not reach the relay:", link.derp.failure)
        return 1
    }
    p2p.LinkHost(link, "host")
    text: [p2p.CODE_TEXT_MAX]byte
    code, _ := p2p.InviteEncode(p2p.LinkMakeInvite(link), text[:])
    session: ^demo_common.Session = new(demo_common.Session)
    demo_common.session_start(session, .HOST, link, 99)

    server: ^Server = new(Server)
    if !web_serve.ServerInit(&server.server, {directory = output, port = 0}) { return 1 }
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(server, proc(server: ^Server) {
        web_serve.ServerRun(&server.server, &server.stop)
    })
    defer {
        sync.atomic_store(&server.stop, true)
        thread.join(runner)
        web_serve.ServerShutdown(&server.server)
    }
    driver: ^browser_drive.Driver = new(browser_drive.Driver)
    if error := browser_drive.DriverStart(driver, {browser = chosen}); error != .NONE {
        fmt.println("the browser did not start:", error, browser_drive.DriverLastError(driver))
        return 1
    }
    defer browser_drive.DriverStop(driver)
    url: string = fmt.aprintf("http://127.0.0.1:%d/#%s", server.server.port, code)
    if error := browser_drive.DriverNavigate(driver, url); error != .NONE {
        fmt.println("the page did not load:", error, browser_drive.DriverLastError(driver))
        return 1
    }

    // run the host for `seconds`, or until the guest is there
    run :: proc(session: ^demo_common.Session, driver: ^browser_drive.Driver, seconds: f64, until_joined: bool) {
        start: time.Tick = time.tick_now()
        last: time.Tick = start
        for time.duration_seconds(time.tick_since(start)) < seconds {
            now: i64 = p2p.LinkNow()
            p2p.LinkUpdate(session.link, now)
            delta: f32 = f32(time.duration_seconds(time.tick_since(last)))
            last = time.tick_now()
            demo_common.session_update(session, {}, delta, now)
            for {
                p2p.LinkPollEvent(session.link) or_break
            }
            if until_joined && session.match.players[1].present { return }
            browser_drive.DriverWait(driver, 2)
        }
    }
    // the link alone must not connect: the person is asked first
    browser_drive.DriverWaitUntil(driver, "window.odinStarted === true", 15000)
    run(session, driver, 5, true)
    if session.match.players[1].present {
        fmt.println("the page joined without being asked to")
        return 1
    }
    accept_invite(driver)
    run(session, driver, 30, true)
    if !session.match.players[1].present {
        browser_drive.DriverWait(driver, 500)
        fmt.println("the page never joined:", browser_drive.DriverLog(driver), browser_drive.DriverConsoleErrors(driver))
        return 1
    }
    run(session, driver, 3, false)
    before: [2]f32 = session.match.players[1].position
    key :: `window.dispatchEvent(new KeyboardEvent('%s', {{code: 'KeyD', key: 'd'}}))`
    browser_drive.DriverEvaluate(driver, fmt.tprintf(key, "keydown"))
    run(session, driver, 1, false)
    browser_drive.DriverEvaluate(driver, fmt.tprintf(key, "keyup"))
    if picture != "" {
        browser_drive.DriverScreenshot(driver, picture)
    }
    run(session, driver, 2, false)
    after: [2]f32 = session.match.players[1].position
    stats: p2p.PeerStats = p2p.LinkPeerStats(link, 0, p2p.LinkNow())
    fmt.printfln("%s joined by link; holding D moved its square %.0f units here; ping %.0f ms, %s", browser_drive.BrowserName(chosen), after.x - before.x, stats.rtt_ms,
        "relay" if p2p.LinkPeerPath(link, 0) == .RELAY else "direct")
    log: string = browser_drive.DriverLog(driver)
    fmt.println(log)
    errors: string = browser_drive.DriverConsoleErrors(driver)
    if errors != "" {
        fmt.println("console errors:", errors)
    }
    passed: bool = errors == "" && after.x - before.x > demo_common.SPEED / 2 && session.tick > 100 && p2p.LinkPeerPath(link, 0) != .RELAY
    fmt.println("RESULT", "PASS" if passed else "FAIL")
    return 0 if passed else 1
}

// A click on "Join this game" in a page that was opened by a link
accept_invite :: proc(driver: ^browser_drive.Driver) {
    button: kit.Rect = demo_common.JOIN_BUTTON
    browser_drive.DriverClick(driver, f64(button.x + button.z / 2), f64(button.y + button.w / 2))
}

// The page hosts (a real click on its button); this program joins with demo_common's own join and update, as the desktop game does.
play_hosted_by_the_page :: proc(output: string, wanted: Maybe(browser_drive.Browser)) -> int {
    chosen, found := wanted.?
    if !found {
        chosen, found = web_build.WebBuildBrowserPick()
    }
    server: ^Server = new(Server)
    if !found || !web_serve.ServerInit(&server.server, {directory = output, port = 0}) { return 1 }
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(server, proc(server: ^Server) {
        web_serve.ServerRun(&server.server, &server.stop)
    })
    defer {
        sync.atomic_store(&server.stop, true)
        thread.join(runner)
        web_serve.ServerShutdown(&server.server)
    }
    driver: ^browser_drive.Driver = new(browser_drive.Driver)
    if browser_drive.DriverStart(driver, {browser = chosen}) != .NONE { return 1 }
    defer browser_drive.DriverStop(driver)
    if browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.server.port)) != .NONE { return 1 }
    browser_drive.DriverWaitUntil(driver, "window.odinStarted === true", 15000)
    browser_drive.DriverWait(driver, 500)
    host_button: kit.Rect = demo_common.HOST_BUTTON
    browser_drive.DriverClick(driver, f64(host_button.x + host_button.z / 2), f64(host_button.y + host_button.w / 2))
    if browser_drive.DriverWaitUntil(driver, "location.hash.length > 50", 20000) != .NONE {
        browser_drive.DriverWait(driver, 500)
        fmt.println("the page made no link:", browser_drive.DriverLog(driver), browser_drive.DriverConsoleErrors(driver))
        return 1
    }
    link_text, _ := browser_drive.DriverEvaluate(driver, "location.href")

    ctx: kit.Context = {delta_time = 1.0 / 60}
    demo_common.join(link_text)
    defer demo_common.leave()
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < 30 * time.Second && demo_common.game.session.snapshots < 150 {
        demo_common.update(&ctx)
        free_all(context.temp_allocator)
        browser_drive.DriverWait(driver, 14)
    }
    snapshots: int = demo_common.game.session.snapshots
    path: p2p.PeerPath = p2p.LinkPeerPath(demo_common.game.link, 0)
    fmt.printfln("%s hosts after a click; joined from here with its link: player %d, %d snapshots, path %v, notice %q", browser_drive.BrowserName(chosen), demo_common.game.session.me, snapshots,
        path, string(demo_common.game.notice[:demo_common.game.notice_length]))
    errors: string = browser_drive.DriverConsoleErrors(driver)
    if errors != "" {
        fmt.println("console errors:", errors)
    }
    passed: bool = errors == "" && demo_common.game.session.me == 1 && snapshots >= 90 && path != .RELAY
    fmt.println("RESULT", "PASS" if passed else "FAIL")
    return 0 if passed else 1
}

// Two pages, each in its own browser: they meet through the relay and must move to a WebRTC channel between them.
play_pages :: proc(output: string, wanted, guest: Maybe(browser_drive.Browser)) -> int {
    chosen, found := wanted.?
    if !found {
        chosen, found = web_build.WebBuildBrowserPick()
    }
    second: browser_drive.Browser = guest.? or_else chosen
    server: ^Server = new(Server)
    if !found || !web_serve.ServerInit(&server.server, {directory = output, port = 0}) { return 1 }
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(server, proc(server: ^Server) {
        web_serve.ServerRun(&server.server, &server.stop)
    })
    defer {
        sync.atomic_store(&server.stop, true)
        thread.join(runner)
        web_serve.ServerShutdown(&server.server)
    }
    hosting, joining: ^browser_drive.Driver = new(browser_drive.Driver), new(browser_drive.Driver)
    if browser_drive.DriverStart(hosting, {browser = chosen}) != .NONE { return 1 }
    defer browser_drive.DriverStop(hosting)
    if browser_drive.DriverStart(joining, {browser = second}) != .NONE { return 1 }
    defer browser_drive.DriverStop(joining)
    if browser_drive.DriverNavigate(hosting, fmt.tprintf("http://127.0.0.1:%d/", server.server.port)) != .NONE { return 1 }
    browser_drive.DriverWaitUntil(hosting, "window.odinStarted === true", 15000)
    browser_drive.DriverWait(hosting, 500)
    host_button: kit.Rect = demo_common.HOST_BUTTON
    browser_drive.DriverClick(hosting, f64(host_button.x + host_button.z / 2), f64(host_button.y + host_button.w / 2))
    if browser_drive.DriverWaitUntil(hosting, "location.hash.length > 50", 20000) != .NONE {
        fmt.println("the page made no link:", browser_drive.DriverConsoleErrors(hosting))
        return 1
    }
    link_text, _ := browser_drive.DriverEvaluate(hosting, "location.href")
    if browser_drive.DriverNavigate(joining, link_text) != .NONE { return 1 }
    browser_drive.DriverWaitUntil(joining, "window.odinStarted === true", 15000)
    browser_drive.DriverWait(joining, 500)
    accept_invite(joining)

    start: time.Tick = time.tick_now()
    direct: bool
    for !direct && time.tick_since(start) < 30 * time.Second {
        browser_drive.DriverWait(joining, 500)
        direct = strings.contains(browser_drive.DriverLog(joining), "route DIRECT")
    }
    // and it keeps going there
    browser_drive.DriverWait(joining, 8000)
    log: string = strings.trim_space(browser_drive.DriverLog(joining))
    lines: []string = strings.split_lines(log, context.temp_allocator)
    last: string = lines[len(lines) - 1]
    fmt.printfln("%s hosts, %s joins; last line of the guest: %s", browser_drive.BrowserName(chosen), browser_drive.BrowserName(second), last)
    errors: string = fmt.tprintf("%s%s", browser_drive.DriverConsoleErrors(hosting), browser_drive.DriverConsoleErrors(joining))
    if errors != "" {
        fmt.println("console errors:", errors)
    }
    passed: bool = errors == "" && direct && strings.contains(last, "route DIRECT")
    fmt.println("RESULT", "PASS" if passed else "FAIL")
    return 0 if passed else 1
}

// Two desktop ends, the host through the game's own host(): they must find a direct path, a relay is only for browsers and hopeless networks.
play_desktops :: proc() -> int {
    ctx: kit.Context = {delta_time = 1.0 / 60}
    demo_common.host()
    defer demo_common.leave()
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < 20 * time.Second && demo_common.game.code_length == 0 {
        demo_common.update(&ctx)
        time.sleep(time.Millisecond)
    }
    invite, ok := p2p.InviteDecode(string(demo_common.game.code[:demo_common.game.code_length]))
    link: ^p2p.Link = new(p2p.Link)
    defer p2p.LinkClose(link)
    if !ok || !p2p.LinkInit(link) || !p2p.LinkDerpBeginInvite(link, invite, p2p.LinkNow()) {
        fmt.println("the desktop host made no code")
        return 1
    }
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int = p2p.LinkResolveStun(servers[:])
    p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
    guest: ^demo_common.Session = new(demo_common.Session)
    demo_common.session_start(guest, .GUEST, link, 1)
    joined: bool
    start = time.tick_now()
    for time.tick_since(start) < 30 * time.Second && guest.snapshots < 90 {
        demo_common.update(&ctx)
        now: i64 = p2p.LinkNow()
        p2p.LinkUpdate(link, now)
        if !joined && p2p.LinkGathered(link) {
            joined = p2p.LinkJoin(link, invite, "guest", now)
        }
        demo_common.session_update(guest, {}, 1.0 / 60, now)
        free_all(context.temp_allocator)
        time.sleep(16 * time.Millisecond)
    }
    path: p2p.PeerPath = p2p.LinkPeerPath(link, 0)
    fmt.printfln("two desktop ends: %d snapshots, path %v", guest.snapshots, path)
    passed: bool = guest.snapshots >= 90 && (path == .LAN || path == .DIRECT)
    fmt.println("RESULT", "PASS" if passed else "FAIL")
    return 0 if passed else 1
}
