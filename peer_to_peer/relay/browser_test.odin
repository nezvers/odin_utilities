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
    stop:   bool,
}

pump_thread :: proc(job: ^Pump) {
    start: time.Tick = time.tick_now()
    for !sync.atomic_load(&job.stop) {
        TcpServerUpdate(job.server, i64(time.duration_milliseconds(time.tick_since(start))))
        time.sleep(time.Millisecond)
    }
}

@(test)
test_a_real_browser_plays_host_and_guest_through_the_websocket :: proc(t: ^testing.T) {
    found: int
    for browser in ([]ba.Browser{.CHROME, .EDGE, .FIREFOX}) {
        if ba.BrowserFind(browser) == "" {
            fmt.println("SKIPPED:", ba.BrowserName(browser), "is not installed")
            continue
        }
        found += 1
        server: ^TcpServer = new(TcpServer)
        defer free(server)
        port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
        if !testing.expect(t, ok) { return }
        host_secret, _ := RelayCreateRoom(&server.relay, "room", 0)
        guest_secret, _ := RelayJoin(&server.relay, "room")
        pump: Pump = {server = server}
        worker: ^thread.Thread = thread.create_and_start_with_poly_data(&pump, pump_thread)
        stop_pump :: proc(pump: ^Pump, worker: ^thread.Thread) {
            sync.atomic_store(&pump.stop, true)
            thread.join(worker)
            thread.destroy(worker)
        }

        driver: ^ba.Driver = new(ba.Driver)
        started: bool = ba.DriverStart(driver, {browser = browser, arguments = LOOPBACK_ARGUMENTS}) == nil
        if testing.expectf(t, started, "%s did not start", ba.BrowserName(browser)) {
            script, _ := strings.replace_all(PAGE_SCRIPT, "PORT", fmt.tprintf("%d", port), context.temp_allocator)
            script, _ = strings.replace_all(script, "ROOM", "room", context.temp_allocator)
            script, _ = strings.replace_all(script, "HOSTSECRET", string(host_secret[:]), context.temp_allocator)
            script, _ = strings.replace_all(script, "GUESTSECRET", string(guest_secret[:]), context.temp_allocator)
            ba.DriverNavigate(driver, "data:text/html,<title>relay</title>")
            value, error := ba.DriverEvaluate(driver, script)
            testing.expectf(t, error == nil && value == "3,3,0,2,10,30,7,9", "%s: %q (%v) %s", ba.BrowserName(browser), value, error, ba.DriverLastError(driver))
            ba.DriverStop(driver)
        }
        free(driver)
        stop_pump(&pump, worker)
        TcpServerClose(server)
    }
    if found == 0 { fmt.println("SKIPPED: no browser is installed") }
}
