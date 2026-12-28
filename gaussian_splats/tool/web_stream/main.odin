package web_stream

// The demo of the splats as a page, streaming a chunk file over HTTP range requests, in a headless browser: builds the page (demo_kit/tool/web), makes
// a small chunk file with harmonics of its own (the real ones are git ignored captures), serves both from a folder, asks the page for the chunk file and waits for the
// pages of the file to arrive. Fails when the page writes an error (a harmonics texture the browser refuses, a shader that does not compile), when
// no page of the file was read or when the picture did not change. Exit 1 on a failure, 3 when no browser is installed.
//     odin run gaussian_splats/tool/web_stream [-- chrome|edge|firefox]       (from odin_utilities)
//     odin run gaussian_splats/tool/web_stream -- [--gpu] --measure <chunk file> <delay ms> <pages ahead> [KB/s] [page KiB] [requests]   (times the first picture and the settled view)

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:time"
import "core:strings"
import "core:sync"
import "core:thread"
import browser_drive "../../../browser_automation"
import web_build "../../../web_build"
import web_serve "../../../web_file_server"
import splats "../.."
import pcap "../../../process_capture"

// what demo_kit/tool/web builds, and the site beside it (both under the folder of WEB_BUILD_OUT when tool/test sets one, so two runs at once never share them)
PAGE_SOURCE :: "web_demos/gaussian_splats"
SITE: string
PAGE: string
// the first file the page looks for (demo_common STREAM_PATHS, under assets/)
CHUNK_FILE :: "assets/gaussian_splats/bonsai-7k.splatc"
COUNT :: 60000

Job :: struct {
    server: ^web_serve.Server,
    stop:   bool,
}

// the browser that is running, so that a failure (os.exit skips the defers) still closes it
running: ^browser_drive.Driver

fail :: proc(message: string) -> ! {
    if running != nil { browser_drive.DriverStop(running) }
    fmt.println("FAIL", message)
    os.exit(1)
}

// A ball of coloured splats with degree 1 harmonics, cut into chunks and written the way tool/chunkfile does
makeChunkFile :: proc(path: string) {
    cloud: []splats.Splat = make([]splats.Splat, COUNT)
    coefficients: []f16 = make([]f16, COUNT * splats.ShPerSplat(1))
    seed: u32 = 7
    next :: proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / f32(1 << 24)
    }
    per: int = splats.ShPerSplat(1)
    for i in 0 ..< COUNT {
        p: [3]f32
        for {
            p = {next(&seed) * 2 - 1, next(&seed) * 2 - 1, next(&seed) * 2 - 1}
            if p.x * p.x + p.y * p.y + p.z * p.z <= 1 { break }
        }
        p = p * 2.5 + {0, 1.3, 0}
        color: [4]u8 = {u8(128 + p.x * 45), u8(128 + (p.y - 1.3) * 45), u8(128 - p.z * 45), 220}
        cloud[i] = splats.SplatMake(p[:], {0.12, 0.12, 0.12}, color, {1, 0, 0, 0})
        cloud[i].id = u32(i)
        for k in 0 ..< per {
            coefficients[i * per + k] = f16(0.4 * math.sin(f32(i % 97 + k)))
        }
    }
    chunks: [splats.CHUNKS_MAX]splats.Chunk
    chunk_count: int = splats.ChunksBuild(cloud, chunks[:])
    // the harmonics follow their splats into the new order
    ordered: []f16 = make([]f16, len(coefficients))
    for i in 0 ..< COUNT {
        copy(ordered[i * per:][:per], coefficients[int(cloud[i].id) * per:][:per])
        cloud[i].id = u32(i)
    }
    // the packed file (what the page streams in practice: 17 bytes a splat and one byte a coefficient); 60 000 of them are several pages of 128 KiB
    bytes: []u8 = make([]u8, splats.ChunkFilePackedSize(chunk_count, COUNT, 1))
    splats.ChunkFileEncodePacked(chunks[:chunk_count], cloud, ordered, 1, splats.ShFrameMake(), bytes)
    if os.write_entire_file(path, bytes) != nil { fail("cannot write the chunk file") }
}

// The built page and the chunk file in one folder that the server serves
makeSite :: proc(real_file: string) {
    os.remove_all(SITE)
    if err := os.make_directory_all(fmt.tprintf("%s/assets/gaussian_splats", SITE)); err != nil { fail("cannot make the site folder") }
    entries, err := os.read_all_directory_by_path(PAGE, context.temp_allocator)
    if err != nil { fail("the page is not built") }
    for entry in entries {
        if entry.type == .Directory { continue }
        data, read_err := os.read_entire_file(fmt.tprintf("%s/%s", PAGE, entry.name), context.temp_allocator)
        if read_err != nil { fail(fmt.tprintf("cannot read %s", entry.name)) }
        if os.write_entire_file(fmt.tprintf("%s/%s", SITE, entry.name), data) != nil { fail(fmt.tprintf("cannot write %s", entry.name)) }
    }
    if real_file == "" {
        makeChunkFile(fmt.tprintf("%s/%s", SITE, CHUNK_FILE))
        return
    }
    data, read_err := os.read_entire_file(real_file, context.temp_allocator)
    if read_err != nil { fail("cannot read the file to measure") }
    if os.write_entire_file(fmt.tprintf("%s/%s", SITE, CHUNK_FILE), data) != nil { fail("cannot write the file to measure") }
}

main :: proc() {
    _ = os.set_working_directory(#directory + "../../..")
    SITE = web_build.WebBuildOutDirectory("web_demos/gaussian_splats_stream", "")
    PAGE = web_build.WebBuildGetPaths({source_directory = PAGE_SOURCE}).output_directory
    browser: browser_drive.Browser = .CHROME
    // `--gpu` anywhere: Chrome renders with the graphics card instead of the software renderer (timings of a page want the card)
    args: [dynamic]string
    use_gpu: bool
    for argument in os.args {
        if argument == "--gpu" { use_gpu = true } else { append(&args, argument) }
    }
    // `--measure <chunk file> <delay ms> <pages ahead> [kilobytes a second] [page KiB] [requests in flight]`: serves that file with every fetch of the page delayed (and, with the last number, the
    // download limited to that speed: Chrome's network emulation), and prints when the pages arrive
    measure_file: string
    delay_ms, ahead, throttle, page_kb: int = 0, 0, 0, 128
    requests: int = 24
    if len(args) >= 5 && len(args) <= 8 && args[1] == "--measure" {
        measure_file = args[2]
        delay_ms, _ = strconv.parse_int(args[3])
        ahead, _ = strconv.parse_int(args[4])
        if len(args) >= 6 { throttle, _ = strconv.parse_int(args[5]) }
        if len(args) >= 7 { page_kb, _ = strconv.parse_int(args[6]) }
        if len(args) >= 8 { requests, _ = strconv.parse_int(args[7]) }
    } else if len(args) > 1 {
        switch strings.to_lower(args[1], context.temp_allocator) {
        case "chrome": browser = .CHROME
        case "edge": browser = .EDGE
        case "firefox": browser = .FIREFOX
        case: fail("usage: web_stream [chrome|edge|firefox]")
        }
    }
    if len(browser_drive.BrowserFind(browser)) == 0 {
        fmt.printfln("no %s found: the page was not loaded", browser_drive.BrowserName(browser))
        os.exit(3)
    }
    // the page: the tool of demo_kit builds it and loads it once (its own check)
    // its program goes to a temp file of this process: `odin run` without -out would write web.exe into the checkout, where another run builds it too
    temp, _ := os.temp_directory(context.temp_allocator)
    program: string = fmt.tprintf("%s/odin_utilities_web_stream_tool_%d.exe", temp, os.get_pid())
    defer os.remove(program)
    state, stdout, stderr, run_err := pcap.Exec({command = {"odin", "run", "demo_kit/tool/web", fmt.tprintf("-out:%s", program), "--", "gaussian_splats", "--check"}}, context.temp_allocator)
    // the tool prints its reasons on either stream (a missing karl2d checkout was reported as an empty "did not build")
    if run_err != nil || state.exit_code != 0 { fail(fmt.tprintf("the page did not build: %s %s", strings.trim_space(string(stdout)), strings.trim_space(string(stderr)))) }
    makeSite(measure_file)

    server: web_serve.Server
    if !web_serve.ServerInit(&server, {directory = SITE, port = 0}) { fail("could not listen on a free port") }
    defer web_serve.ServerShutdown(&server)
    job: Job = {server = &server}
    runner: ^thread.Thread = thread.create_and_start_with_poly_data(&job, proc(job: ^Job) { web_serve.ServerRun(job.server, &job.stop) })
    defer {
        sync.atomic_store(&job.stop, true)
        thread.join(runner)
        thread.destroy(runner)
    }

    driver: ^browser_drive.Driver = new(browser_drive.Driver)
    defer free(driver)
    if error := browser_drive.DriverStart(driver, {browser = browser, gpu = use_gpu}); error != .NONE {
        fail(fmt.tprintf("%s did not start: %v %s", browser_drive.BrowserName(browser), error, browser_drive.DriverLastError(driver)))
    }
    defer browser_drive.DriverStop(driver)
    running = driver
    if measure_file != "" {
        // a server far away: every request of the page waits `delay_ms` (the local one answers at once), and the read ahead is the one asked for
        script: string = fmt.tprintf("window.splatStreamPageBytes = %d; window.splatStreamReadAhead = %d; window.splatStreamRequests = %d; const realFetch = window.fetch; window.fetch = (...a) => new Promise((r) => setTimeout(r, %d)).then(() => realFetch(...a));", page_kb * 1024, ahead, requests, delay_ms)
        browser_drive.DriverPreload(driver, script)
        if throttle > 0 {
            limit: int = throttle * 1024
            _, _ = browser_drive.DriverCall(driver, "Network.enable")
            _, throttle_error := browser_drive.DriverCall(driver, "Network.emulateNetworkConditions", fmt.tprintf(`{{"offline":false,"latency":0,"downloadThroughput":%d,"uploadThroughput":%d}}`, limit, limit))
            if throttle_error != .NONE { fail(fmt.tprintf("the network could not be limited: %v", throttle_error)) }
        }
    }
    browser_drive.DriverNavigate(driver, fmt.tprintf("http://127.0.0.1:%d/", server.port))
    if browser_drive.DriverWaitUntil(driver, "window.odinStarted === true", 30000) != .NONE { fail("the page did not start") }
    browser_drive.DriverWait(driver, 500)

    // the page opens the chunk file when it is asked to (a person chooses it in the scene list)
    if _, error := browser_drive.DriverEvaluate(driver, "window.splatStreamAutostart = true"); error != .NONE { fail(fmt.tprintf("the page was not asked for the chunk file: %v", error)) }
    if measure_file != "" {
        started: time.Tick = time.tick_now()
        first_ms: f64 = -1
        first_pages, first_bytes: int
        last_count: int = -1
        last_change: f64
        quiet: f64 = 12 if throttle > 0 else 3
        for time.duration_seconds(time.tick_since(started)) < 150 {
            browser_drive.DriverWait(driver, 100)
            value, _ := browser_drive.DriverEvaluate(driver, "String(window.splatStreamPagesLoaded || 0)")
            now_count, _ := strconv.parse_int(value)
            if first_ms < 0 {
                // the demo says when its first picture of the file was ready (it waits for the nearest chunks)
                first_text, _ := browser_drive.DriverEvaluate(driver, "window.splatStreamFirstPictureMs === undefined ? '' : [window.splatStreamFirstPictureMs, window.splatStreamFirstPicturePages, window.splatStreamFirstPictureBytes].join(' ')")
                parts: []string = strings.split(first_text, " ", context.temp_allocator)
                if len(parts) == 3 {
                    first_ms, _ = strconv.parse_f64(parts[0])
                    first_pages, _ = strconv.parse_int(parts[1])
                    first_bytes, _ = strconv.parse_int(parts[2])
                }
            }
            seconds: f64 = time.duration_seconds(time.tick_since(started))
            if now_count != last_count {
                last_count, last_change = now_count, seconds
            } else if last_count > 0 && seconds - last_change > quiet { // not before the first page, and with a limit the requests in flight share the speed and arrive together
                break
            }
        }
        bytes_text, _ := browser_drive.DriverEvaluate(driver, "String(performance.getEntriesByType('resource').filter((e) => e.name.includes('splatc')).reduce((n, e) => n + e.encodedBodySize, 0))")
        bytes, _ := strconv.parse_int(bytes_text)
        settled_text, _ := browser_drive.DriverEvaluate(driver, "String(window.splatStreamSettledMs) + ' ' + String(window.splatStreamSettledBytes)")
        settled_parts: []string = strings.split(settled_text, " ", context.temp_allocator)
        settled_ms: f64
        settled_bytes: int
        if len(settled_parts) == 2 {
            settled_ms, _ = strconv.parse_f64(settled_parts[0])
            settled_bytes, _ = strconv.parse_int(settled_parts[1])
        }
        fmt.printfln("view complete %.1f s after the file was asked for, %.1f MB had arrived (0 = not within the run)", settled_ms / 1000, f64(settled_bytes) / 1e6)
        fmt.printfln("first picture %.1f s after the file was asked for (%d pages, %.1f MB had arrived)", first_ms / 1000, first_pages, f64(first_bytes) / 1e6)
        fmt.printfln("delay %d ms, %s, %d pages ahead: %d pages of %d KiB (%.1f MB on the wire), the last arrived %.1f s after the key", delay_ms, fmt.tprintf("%d KB/s", throttle) if throttle > 0 else "no limit", ahead, last_count, page_kb, f64(bytes) / 1e6, last_change)
        return
    }
    // the header and the splats are two pages at least
    if browser_drive.DriverWaitUntil(driver, "(window.splatStreamPagesLoaded || 0) >= 2", 30000) != .NONE { fail("the page read less than two pages of the chunk file") }
    if browser_drive.DriverWaitUntil(driver, "(window.splatStreamRangeAnswers || 0) >= 1", 5000) != .NONE { fail("the server never answered a range with 206: the page downloads the whole file for every page") }
    // the demo moves its camera by itself, so the picture never stands still: wait a moment for the drawing instead
    browser_drive.DriverWait(driver, 1500)
    colors, _ := browser_drive.DriverPictureColors(driver, 200)
    if colors < 200 { fail(fmt.tprintf("the picture has only %d colors", colors)) }
    if errors: string = browser_drive.DriverConsoleErrors(driver); len(errors) > 0 { fail(fmt.tprintf("the console has errors: %s", strings.trim_space(errors))) }
    log: string = browser_drive.DriverLog(driver)
    for word in ([?]string{"Failed", "Error"}) {
        if strings.contains(log, word) { fail(fmt.tprintf("the console log says %q: %s", word, strings.trim_space(log))) }
    }
    pages, _ := browser_drive.DriverEvaluate(driver, "String(window.splatStreamPagesLoaded || 0)")
    fmt.printfln("page streams a chunk file of %d splats with harmonics (%s pages of 128 KiB read, %d colors, %s)", COUNT, pages, colors, browser_drive.BrowserName(browser))
}
