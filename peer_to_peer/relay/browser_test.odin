#+build !js
package relay

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import ba "../../browser_automation"

// tool/test: covers "../../browser_automation"

// The page opens two WebSockets (a host and a guest), authenticates both and sends a message each way. The answer lists what arrived:
// AUTHENTICATED, AUTHENTICATED, CLIENT_CONNECTED, CLIENT_DATA, first and last byte of the data, then the two bytes the guest got.
PAGE_SCRIPT :: `(async () => {
  const open = (name, secret) => new Promise((resolve, reject) => {
    const w = new WebSocket('ws://127.0.0.1:PORT'); w.binaryType = 'arraybuffer'; w.queue = []; w.waiters = [];
    w.onmessage = e => { const m = new Uint8Array(e.data); const f = w.waiters.shift(); if (f) f(m); else w.queue.push(m); };
    w.onopen = () => { const n = new TextEncoder().encode(name), s = new TextEncoder().encode(secret);
      const a = new Uint8Array(2 + n.length + s.length); a[0] = 0xA0; a[1] = n.length; a.set(n, 2); a.set(s, 2 + n.length); w.send(a); resolve(w); };
    w.onerror = () => reject('socket error');
  });
  const next = w => new Promise(r => { if (w.queue.length) r(w.queue.shift()); else w.waiters.push(r); });
  const h = await open('ROOM', 'HOSTSECRET'); const a = await next(h);
  const g = await open('ROOM', 'GUESTSECRET'); const b = await next(g); const c = await next(h);
  const id = Array.from(c.slice(1, 5));
  g.send(new Uint8Array([10, 20, 30])); const d = await next(h);
  h.send(new Uint8Array([1, ...id, 7, 9])); const e = await next(g);
  return [a[0], b[0], c[0], d[0], d[5], d[7], e[0], e[1]].join(',');
})()`

// A page of a data: URL has no origin the browser trusts, and Chrome's local network access check blocks it from reaching a server on this computer
LOOPBACK_ARGUMENTS :: []string{"--disable-features=LocalNetworkAccessChecks,BlockInsecurePrivateNetworkRequests"}

Pump :: struct {
    server: ^TcpServer,
    http:   ^HttpServer,
    stop:   bool,
}

pump_thread :: proc(job: ^Pump) {
    start: time.Tick = time.tick_now()
    for !sync.atomic_load(&job.stop) {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(start)))
        TcpServerUpdate(job.server, now)
        HttpServerUpdate(job.http, now)
        time.sleep(time.Millisecond)
    }
}

// Runs `make_script(port, http_port)` in a page of every installed browser against a relay that runs in this process; the answer must be `expected`
run_in_browsers :: proc(t: ^testing.T, expected: string, make_script: proc(port: int, http_port: int, host_secret: Secret, guest_secret: Secret) -> string) {
    found: int
    for browser in ([]ba.Browser{.CHROME, .EDGE, .FIREFOX}) {
        if ba.BrowserFind(browser) == "" {
            fmt.println("SKIPPED:", ba.BrowserName(browser), "is not installed")
            continue
        }
        found += 1
        server: ^TcpServer = new(TcpServer)
        defer free(server)
        http: ^HttpServer = new(HttpServer)
        defer free(http)
        port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
        http_port, http_ok := HttpServerInit(http, &server.relay, net.IP4_Loopback, 0, "")
        if !testing.expect(t, ok && http_ok) { return }
        host_secret, _ := RelayCreateRoom(&server.relay, "room", 0)
        guest_secret, _ := RelayJoin(&server.relay, "room")
        pump: Pump = {server = server, http = http}
        worker: ^thread.Thread = thread.create_and_start_with_poly_data(&pump, pump_thread)

        driver: ^ba.Driver = new(ba.Driver)
        // a browser that is slow to start under load is given a second try (as the checks of browser_automation do)
        started: bool = ba.DriverStart(driver, {browser = browser, arguments = LOOPBACK_ARGUMENTS}) == nil
        if !started {
            ba.DriverStop(driver)
            driver^ = {}
            started = ba.DriverStart(driver, {browser = browser, arguments = LOOPBACK_ARGUMENTS}) == nil
        }
        if testing.expectf(t, started, "%s did not start", ba.BrowserName(browser)) {
            ba.DriverNavigate(driver, "data:text/html,<title>relay</title>")
            value, error := ba.DriverEvaluate(driver, make_script(port, http_port, host_secret, guest_secret))
            testing.expectf(t, error == nil && value == expected, "%s: %q (%v) %s", ba.BrowserName(browser), value, error, ba.DriverLastError(driver))
            ba.DriverStop(driver)
        }
        free(driver)
        sync.atomic_store(&pump.stop, true)
        thread.join(worker)
        thread.destroy(worker)
        TcpServerClose(server)
        HttpServerClose(http)
    }
    if found == 0 { fmt.println("SKIPPED: no browser is installed") }
}

raw_script :: proc(port: int, http_port: int, host_secret: Secret, guest_secret: Secret) -> string {
    host_secret, guest_secret := host_secret, guest_secret
    script, _ := strings.replace_all(PAGE_SCRIPT, "PORT", fmt.tprintf("%d", port), context.temp_allocator)
    script, _ = strings.replace_all(script, "ROOM", "room", context.temp_allocator)
    script, _ = strings.replace_all(script, "HOSTSECRET", string(host_secret[:]), context.temp_allocator)
    script, _ = strings.replace_all(script, "GUESTSECRET", string(guest_secret[:]), context.temp_allocator)
    return script
}

@(test)
test_a_real_browser_plays_host_and_guest_through_the_websocket :: proc(t: ^testing.T) {
    run_in_browsers(t, "3,3,0,2,10,30,7,9", raw_script)
}

CLIENT_SOURCE :: #load("relay_client.js", string)

// The page uses relay_client.js alone: HTTP calls to make and join a room, then host and guest over the WebSocket, a message each way, a kick, and a hand over by claim
CLIENT_SCRIPT :: `(async () => {
  new Function(SOURCE + '\nglobalThis.Relay = Relay;')();
  const http = 'http://127.0.0.1:HTTPPORT', ws = 'ws://127.0.0.1:PORT';
  const made = await Relay.createRoom(http, 'page-room');
  const joined = await Relay.join(http, 'page-room');
  const host = await Relay.connect(ws, 'page-room', made.host_secret, 'host');
  const log = [];
  const got = (target, field) => new Promise(r => { target[field] = (...a) => r(a); });
  const guestSeen = got(host, 'onguest');
  const guest = await Relay.connect(ws, 'page-room', joined.client_secret, 'guest');
  const [id] = await guestSeen;
  const hostData = got(host, 'ondata'); guest.send(new Uint8Array([4, 5, 6]));
  const [from, bytes] = await hostData; log.push(from === id, bytes.length, bytes[2]);
  const guestData = got(guest, 'ondata'); host.sendTo(id, new Uint8Array([9, 8]));
  const [reply] = await guestData; log.push(reply[0], reply[1]);
  const st = await Relay.status(http); log.push(st.rooms, st.players);
  // a wrong secret is refused and a room name with a slash never leaves the page
  let refused = 'no'; try { await Relay.connect(ws, 'page-room', 'x'.repeat(32), 'guest'); } catch (e) { refused = 'yes'; }
  let bad = 'no'; try { await Relay.createRoom(http, 'a/b'); } catch (e) { bad = 'yes'; }
  log.push(refused, bad);
  // the host hands the room over: authorize, claim; the old host connection ends (the guests stay and wait for the new host)
  const closed = new Promise(r => { host.onclose = () => r('closed'); });
  const token = await Relay.authorize(http, 'page-room', made.host_secret);
  const claimed = await Relay.claim(http, 'page-room', token.token, 0, token.generation);
  log.push(claimed.generation, await closed);
  return log.join(',');
})()`

client_script :: proc(port: int, http_port: int, host_secret: Secret, guest_secret: Secret) -> string {
    script, _ := strings.replace_all(CLIENT_SCRIPT, "HTTPPORT", fmt.tprintf("%d", http_port), context.temp_allocator)
    script, _ = strings.replace_all(script, "PORT", fmt.tprintf("%d", port), context.temp_allocator)
    script, _ = strings.replace_all(script, "SOURCE", fmt.tprintf("%q", CLIENT_SOURCE), context.temp_allocator)
    return script
}

@(test)
test_the_javascript_client_in_a_real_browser :: proc(t: ^testing.T) {
    run_in_browsers(t, "true,3,6,9,8,2,2,yes,yes,1,closed", client_script)
}
