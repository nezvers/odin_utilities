// A client of the relay (relay.odin, tool/relay) for a web page: the HTTP calls that make and hand over rooms and a connection that talks the relay's messages over a
// WebSocket. A classic script (<script src="relay_client.js">): it defines the global `Relay`; nothing else is touched. No dependencies, no build step.
//
//   const http = 'http://relay.example:7778', ws = 'ws://relay.example:7777';
//   // the host
//   const { host_secret } = await Relay.createRoom(http, 'my-room');
//   const host = await Relay.connect(ws, 'my-room', host_secret, 'host');
//   host.onguest = id => ...;  host.ongone = id => ...;  host.ondata = (id, bytes) => host.sendTo(id, reply);
//   // a guest
//   const { client_secret } = await Relay.join(http, 'my-room');
//   const guest = await Relay.connect(ws, 'my-room', client_secret, 'guest');
//   guest.ondata = bytes => ...;  guest.send(bytes);
//
// Messages are Uint8Arrays of 1 to 1500 bytes (the relay's frame limit). The relay looks at no payload: a guest talks to the host, the host to one guest at a time.
// `connect` resolves when the relay says the connection is authenticated (a guest that arrives before its host waits until the host is there) and rejects when it is refused or
// the socket fails; `onclose` is called when the connection ends later (the host was lost, the relay drained, a kick). A room hand over (`authorize`, `claim`) is the HTTP side:
// after a claim the old connections end and the new host and guests connect with the new secrets.
//
// Limits: no reconnecting, no TLS of its own (use https and wss behind a proxy), a page of another site may call the HTTP API (the relay answers with `Access-Control-Allow-Origin: *`,
// the room secrets are the access control).
const Relay = (() => {
  const AUTH = 0xA0;
  // relay to client
  const CLIENT_CONNECTED = 0, CLIENT_DISCONNECTED = 1, CLIENT_DATA = 2, AUTHENTICATED = 3, AUTHENTICATION_FAILED = 4;
  // host to relay
  const KEEPALIVE = 0, SEND_ONE = 1, KICK = 2;
  const KEEPALIVE_MS = 15000;
  const FRAME_MAX = 1500;

  const call = async (base, method, path, headers) => {
    const response = await fetch(base + path, { method, headers });
    const text = await response.text();
    let body = {};
    try { body = JSON.parse(text); } catch (e) { /* an error page of a proxy */ }
    if (!response.ok) throw new Error('relay ' + response.status + ' ' + (body.error || text));
    return body;
  };
  const name_ok = name => /^[A-Za-z0-9_.-]{1,64}$/.test(name);
  const check = name => { if (!name_ok(name)) throw new Error('room names are 1 to 64 letters, digits, _ - .'); };

  // ---- the HTTP side
  const createRoom = (http, name) => { check(name); return call(http, 'POST', '/rooms?name=' + name); };
  const join = (http, name) => { check(name); return call(http, 'GET', '/rooms/' + name + '/join'); };
  // The host lets one player (0: any) take the room over once within a minute: { token, generation }
  const authorize = (http, name, host_secret, player = 0) => { check(name); return call(http, 'POST', '/rooms/' + name + '/authorize?player=' + player, { 'X-Secret': host_secret }); };
  // A hand over with the host secret, the token or (host gone) the guests' secret: { host_secret, client_secret, generation }. `generation` < 0: any.
  const claim = (http, name, secret, player = 0, generation = -1) => {
    check(name);
    return call(http, 'POST', '/rooms/' + name + '/claim?player=' + player + (generation >= 0 ? '&generation=' + generation : ''), { 'X-Secret': secret });
  };
  const status = http => call(http, 'GET', '/status');

  // ---- the connection
  class Connection {
    constructor(socket, role) {
      this.socket = socket; this.role = role;
      this.onguest = null; this.ongone = null; this.ondata = null; this.onclose = null;
      this.timer = 0;
    }
    // host: a message for one guest; guest: a message for the host (the id is not used)
    sendTo(id, bytes) {
      if (this.role !== 'host') throw new Error('only the host sends to a guest');
      if (bytes.length < 1 || bytes.length + 5 > FRAME_MAX) throw new Error('a message is 1 to ' + (FRAME_MAX - 5) + ' bytes');
      const m = new Uint8Array(5 + bytes.length);
      m[0] = SEND_ONE; new DataView(m.buffer).setUint32(1, id, true); m.set(bytes, 5);
      this.socket.send(m);
    }
    send(bytes) {
      if (this.role !== 'guest') throw new Error('a host sends with sendTo');
      if (bytes.length < 1 || bytes.length > FRAME_MAX) throw new Error('a message is 1 to ' + FRAME_MAX + ' bytes');
      this.socket.send(bytes);
    }
    kick(id) {
      const m = new Uint8Array(5); m[0] = KICK; new DataView(m.buffer).setUint32(1, id, true);
      this.socket.send(m);
    }
    close() { clearInterval(this.timer); this.socket.close(); }
  }

  // role: 'host' (the host secret) or 'guest' (the guests' secret)
  const connect = (ws, name, secret, role) => new Promise((resolve, reject) => {
    check(name);
    const socket = new WebSocket(ws);
    socket.binaryType = 'arraybuffer';
    const connection = new Connection(socket, role);
    let ready = false;
    socket.onopen = () => {
      const n = new TextEncoder().encode(name), s = new TextEncoder().encode(secret);
      const a = new Uint8Array(2 + n.length + s.length);
      a[0] = AUTH; a[1] = n.length; a.set(n, 2); a.set(s, 2 + n.length);
      socket.send(a);
    };
    socket.onerror = () => { if (!ready) reject(new Error('relay socket error')); };
    socket.onclose = () => {
      clearInterval(connection.timer);
      if (!ready) reject(new Error('relay refused the connection'));
      else if (connection.onclose) connection.onclose();
    };
    socket.onmessage = event => {
      const m = new Uint8Array(event.data);
      if (!ready) {
        if (m[0] === AUTHENTICATED) {
          ready = true;
          // the host says it is there now and then, a quiet proxy would end the connection
          if (role === 'host') connection.timer = setInterval(() => socket.send(new Uint8Array([KEEPALIVE])), KEEPALIVE_MS);
          resolve(connection);
        } else if (m[0] === AUTHENTICATION_FAILED) {
          reject(new Error('relay: wrong room or secret'));
        }
        return;
      }
      if (role === 'guest') {
        if (connection.ondata) connection.ondata(m);
        return;
      }
      if (m.length < 5) return;
      const id = new DataView(m.buffer, m.byteOffset).getUint32(1, true);
      if (m[0] === CLIENT_CONNECTED) { if (connection.onguest) connection.onguest(id); }
      else if (m[0] === CLIENT_DISCONNECTED) { if (connection.ongone) connection.ongone(id); }
      else if (m[0] === CLIENT_DATA) { if (connection.ondata) connection.ondata(id, m.subarray(5)); }
    };
  });

  return { createRoom, join, authorize, claim, status, connect };
})();
