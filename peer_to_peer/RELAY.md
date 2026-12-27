# A standalone relay: what PurrRelay is and what Odin needs to make one

Notes from reading PurrRelay (`references/PurrRelay`, checked out 2026-12-26, git ignored; C#, Go for the browser gateway, MIT). It is the relay of the PurrNet game
framework: players of a game that cannot reach each other directly send their traffic through a server that holds a room per game. We have no such server: `peer_to_peer`
is a client of other people's relays (Tailscale DERP, TURN) and of Freenet. This file says how PurrRelay is built, what we already have of it, and the list of pieces a
relay of our own would need, in the order that gives something working early.

## 1. How PurrRelay is built

Two programs:

- **PurrLay** (the relay, `PurrLay/`, about 3 000 lines of C# without the vendored LiteNetLib): rooms, authentication, forwarding. One per region (and per "generation", see 5).
- **PurrBalancer** (`PurrBalancer/`, 2 000 lines): the directory. A relay registers itself (`/registerServer`) and every room it makes (`/registerRoom`, `/unregisterRoom`,
  `/updateConnectionCount`); a client asks `/servers` (regions, with a ping check against each relay) and `/join` (which relay holds this room name). It also runs the
  deployment of relay generations (`Deployment.cs`) and keeps its directory in a checkpoint file on a volume.

Transports a client can use to reach PurrLay, all ending in the same `Transport` (rooms and forwarding):

| Transport | What | Notes |
|---|---|---|
| UDP, LiteNetLib v1 / v2 (`PurrLay.UdpV1`, `UdpV2`) | the native clients | v2 is a fork of LiteNetLib with CRC32C and XOR layers, NAT introduction, a large window and GF(256) repairs, see 4 |
| WebSocket (`WebSockets.cs`, SimpleWeb) | browsers, and anything behind a proxy | plain TCP framing, one message per frame |
| WebRTC data channel (`WebRtcGatewayRuntime.cs`, a Go/Pion process `PurrLay.WebRtcGateway`) | browsers that can use UDP | one shared UDP port for ICE, a private TCP bridge to PurrLay (loopback, random token); signalling by HTTPS `POST /webrtc/offer` |
| WebRTC P2P (`Transport.WebRtcP2P.cs`) | direct browser to browser (or Unity) after the relay negotiated it | optional, 8 s then back to the relay; the route is fixed for the session |

### 1.1 The protocol on a connection (`Transport.cs`)

Everything is a message on one connection that the transport frames (LiteNetLib packet, WebSocket frame, bridge frame). A connection has a `connId` (an int the relay
hands out, shared by all transports). On the UDP transport each message starts with the delivery method byte (LiteNetLib's: 2 = reliable ordered, others unreliable,
sequenced, ...); the WebSocket has no such byte (everything is reliable ordered).

1. **Authentication**: the first message of a connection is UTF-8 JSON `{roomName, clientSecret, pipe, nat, webRtcP2P}`. The relay answers `SERVER_AUTHENTICATED` or
   `SERVER_AUTHENTICATION_FAILED` (a code byte, no reason). `clientSecret` is the room's client secret (a guest) or its host secret (the host); the host secret is accepted once,
   while the room has no host. `pipe = true` skips rooms: a "pipe" connection gets a `connId` and sends `[targetConnId u32][data]`, the target gets `[senderConnId u32][data]`
   (no rooms, no host, a plain connection to connection forwarder).
2. **Host to relay** (`HOST_PACKET_TYPE`): `SEND_KEEPALIVE`, `SEND_ONE [targetConnId u32][method u8 (UDP only)][data]` (to one player of the room), `KICK_PLAYER [connId]`,
   `WEBRTC_P2P`. The host is the hub: there is no broadcast; the host sends one message per player.
3. **Relay to host** (`SERVER_PACKET_TYPE`): `CLIENT_CONNECTED [connId]`, `CLIENT_DISCONNECTED [connId]`, `CLIENT_DATA [connId][data]`. A client's message `[method][data]` becomes
   `CLIENT_DATA` for the host; a client cannot reach another client (the same star as our `Link`).
4. **Relay to client**: the host's `SEND_ONE` payload as it is. `NAT_INTRODUCE [token]` tells a peer to start a hole punch (peers that sent `nat = true`).
5. The relay checks only: authenticated or not, same room, host or client. It does not look inside the data.

### 1.2 Rooms (`Rooms.cs`)

A room is `{name, hostSecret, clientSecret, roomId, instanceId, emptySince, migration fields}`. The names are chosen by the game; reuse is allowed once the room is empty.

- **Create** (`/allocate_ws` and the UDP allocation, HTTP): the relay makes the secrets (random GUIDs), registers the room with the balancer, returns the host secret and the
  connection details (ports per transport, `webRtcUrl` when the gateway is healthy). A name that has admitted players is refused ("Room already exists").
- **Join** (`/getJoinDetails`, the balancer's `/join`): the client gets the client secret and where to connect.
- **A client that joins while the room has no host** (host dropped) is held, not authenticated, until a host joins (`_awaitingHost`); such waiting clients do not make a room
  non empty; creating the room again disconnects them.
- **A host that reconnects** with its host secret replaces its old connection if the relay still holds it; the clients of the old connection are disconnected so they join again.
- **Empty rooms** are unregistered after `EMPTY_ROOM_TIMEOUT_SECONDS` (300), checked every 30 s; a failed unregister is retried at the next check.
- **Host migration** (`/migration/claim`, `/migration/authorize`, `/migration/current`): a room has a `generation` and a `fencing token`. A claim with the host secret, a
  one time authorization (`/migration/authorize`, signed by the old host, valid 60 s, for one promoted player or any), or the client secret when the host is gone, makes
  new secrets and bumps the generation; the old host and any directly connected clients are kicked. A client secret alone cannot take a connected host's room
  (`host_connected`). `expectedGeneration` guards against two claims racing (`generation_mismatch`). The new host then connects with the new host secret and the others rejoin.

### 1.3 Operations

- Health `/ping`, status `/admin/status`, `/admin/activate|drain|retire`: a draining relay refuses new rooms; a retired one refuses connections. Retirement is only done when the
  relay has no rooms, pending allocations, negotiations or transport connections.
- **Generations**: a deploy starts a new relay Machine next to the old one; new rooms go to the new one, old rooms stay on the old one until empty (no deadline). The balancer
  hands its whole directory to the successor on a balancer update (and keeps a checkpoint on disk). A crash of a relay loses its rooms (not transferred).
- **Metrics**: `purrlay.room.count`, `player.count`, `connection.count`, `player.joins`, `received`, `relayed` (OpenTelemetry, optional).
- Config by `.env` / environment variables (`Env.cs`): ports, the balancer address and key, empty room timeout, WebRTC settings.

## 2. What the reliable layer does that ours did not (`ReliableChannel.cs`)

PurrNet's LiteNetLib v2 has two things on its reliable channel that we looked at on 2026-12-26 with `tool/bench`:

- A **large window** (`UsesLargeWindow`, negotiated). Our `WINDOW` is 256 and now a build setting (`-define:P2P_WINDOW=512`); the same finding: the window is the ceiling of
  a lossy fast line.
- **Repairs**: random GF(256) combinations of the packets in flight, a repair for whichever packet went missing, instead of copies. The rate follows the measured loss:
  repairs per packet = burst / spread where the burst is the longest loss run that happens less than 0.003 times a second at the measured loss, spread over 33 ms
  (`RepairsPerPacket`); a resend credits one extra repair; repairs are sent in their own datagram; a repair covers at most 32 packets of the last round trip that lie within
  64 sequence numbers; the receiver keeps rows in echelon form over the missing packets (at most 32) and cancels packets that arrive late. Negotiated in the handshake (a flag in the
  connection time), so stock peers still connect.

`peer_to_peer/repair` is our version of that codec (own wire format, tests, no transport: `RepairWrite`, `Decoder`, `RepairsPerPacket`). We measured earlier that forward error
correction did not help on lines that a game or a file transfer uses, and did not put it into `Link`; a relay carries all the traffic of a room through one server, where one
lost datagram stalls an ordered stream for a round trip, which is the case that repairs are for. Integration into the reliable channel is the open task (section 5, step 9).

## 3. What we already have (for a relay of our own)

| Need | Have | Where |
|---|---|---|
| UDP sockets, IPv4 and IPv6, a fixed capacity peer table, sealed packets (secret per code), replay window | yes | `link.odin`, `link_socket.odin` |
| A reliable ordered channel over UDP with lanes, large messages, ping/loss stats | yes | `link.odin`, `big.odin`, `netstats.odin` |
| Hole punching, STUN, birthday punching | yes (client side) | `stun.odin`, `birthday.odin` |
| A relay client (Tailscale DERP, TURN) | yes (client side only) | `derp*.odin`, `turn.odin` |
| WebRTC data channel, answering side (ICE-lite, DTLS 1.2, SCTP, one unordered channel) | yes, for the browser to native direction | `webrtc/`, `rtc_native.odin` |
| Browser side (WebSocket to relay, WebRTC) | yes | `p2p.js`, `link_web.odin`, `derp_web.odin`, `rtc_web.odin` |
| HTTPS client (TLS 1.3, chain verification, proxies) | yes | `tls13.odin`, `tls_verify.odin`, `proxy*.odin` |
| An HTTP server for files | yes (static files, local only) | `web_file_server` |
| Rooms with a host and guests, a star | yes, as `Link` roles and the `Rendezvous` rooms | `link.odin`, `rendezvous.odin` |
| A room directory and an unauthenticated mailbox over Freenet | yes | `rendezvous_freenet.odin`, `mailbox*.odin` |
| Random secrets | `core:crypto` | |
| Host migration by a race on a name | yes (amsg `.AUTO`, `after_host_loss`, goodbye) | a private messaging program |
| Fixed capacity threads, lanes | yes | `thread_lanes` |
| Metrics, OpenTelemetry | no | |

## 4. What a standalone relay in Odin needs

Decide first: **compatible with PurrNet clients or our own protocol**. Compatible means implementing LiteNetLib v1 or v2 on the server (a few thousand lines of reliable
UDP, fragmentation, merge, NAT, CRC32C and the repair format) and the JSON authentication and packet types above; only worth it if PurrNet games are to use it. Our own
protocol needs far less and can reuse `Link` for the UDP clients, which is the default recommendation: the relay is a `Link` host that holds many rooms.

Pieces, with what each means here:

1. **Connection table**: `connId`, transport kind, room, role, last seen, bounded outgoing buffer per connection (drop unreliable when full, disconnect when a reliable queue
   cannot be kept). `Link` has `MAX_PEERS = 8` and a half megabyte per peer: a relay needs thousands of connections, so either many small connections (a leaner peer record
   without 256 payload buffers each) or one `Link` per room (a room of 8 is a Link: a thousand rooms are a thousand Links of 4.4 MB, too much; make `WINDOW` and the
   peer count build settings per use, see `P2P_WINDOW`). This is the main design question. Answered 2026-12-26: stream clients over TCP (`relay/tcp_server.odin`, 18 kB a slot, TCP does order and repair); UDP clients with `Link` stay for a few rooms only.
2. **Authentication and rooms**: the JSON of 1.1 is not required; our own is a binary frame with the room name and a secret. Secrets from `core:crypto` random bytes, compared
   in constant time. A registry (name to room) with a lock or a single owning thread; room states: registering, open, empty since, migrating.
3. **Forwarding**: host to one player, players to the host; counters for metrics. Pipe mode (connection to connection) is a second table entry.
4. **HTTP API** for create, join, migration claim and authorize, status, drain, retire, ping. Needs an HTTP/1.1 server (we have a static file server only: request parsing,
   JSON bodies, keep alive, size limits) and TLS in front of it (a reverse proxy; a TLS server in Odin is not needed first, `tls13.odin` is a client).
5. (done 2026-12-26 in `relay/websocket.odin`, tested in Chrome, Edge and Firefox) **WebSocket server** (RFC 6455: handshake, masking, ping/pong, fragmentation, limits) for browsers and proxies. We have the client side in the page (`p2p.js`, the browser's own WebSocket) and the
   HTTP upgrade of the DERP client; the server side is new. Could share the HTTP server's listener (an upgrade).
6. **WebRTC for browsers**: `webrtc/` already is the answering side (ICE-lite, DTLS, SCTP) for one peer on a shared UDP socket, which is the role PurrRelay's Go gateway has. Needed:
   many peers on one socket (a peer table keyed by the remote address and the ICE user name), SCTP with several messages in flight and ordered/reliable channels in addition to our
   unordered unreliable one, the signalling endpoint (`POST /webrtc/offer`, SDP answer with the candidate of the public address), a session limit.
7. **Directory (balancer)**: region list, which relay holds a room, a join redirect; registering rooms and counts with a shared secret; health checks; a checkpoint file so a restart
   restores the directory (`binary_serialization`). For one relay it is the relay itself; do it as a separate step.
8. **Deployment lifecycle**: draining, retirement, generations, handing the directory to a successor. Plain files and a process manager at first (drain on a signal, exit when empty).
9. **Repairs on the reliable channel** (`peer_to_peer/repair`): negotiated in the handshake; sends per the loss estimate; the decoder per connection (about 0.45 MB: another
   reason for item 1).
10. **Limits against abuse**: rate and size limits per connection and per room, room count cap, name rules, a ban on too many failed authentications per address, bytes per second per
    room. PurrRelay leaves these to the platform; a public relay needs them.
11. **Metrics and logs**: the counters of section 1.3, a status endpoint, a log file (`demo_kit` has a log); OpenTelemetry later (OTLP over HTTP/protobuf is a client we do not have).
12. **Configuration**: environment variables and a file, no code changes between regions.
13. **Tests**: a simulated line (`Sim` in `sim_test.odin`) for the transport, rooms and migration with scripted clients, a lifecycle test list like PurrRelay's (`PurrLay.Tests`:
    room reuse, waiting clients, host reconnect, migration races, empty room cleanup, drain).

Suggested order (each step usable and tested before the next): 1 and 2 and 3 with `Link` clients in one process (a relay and clients over the simulated line); then 4 for room
creation; 5 and 6 for browsers; 10 and 11 before it faces the internet; 7 and 8 when there is more than one relay; 9 when a measured case needs it.

## 5. What was taken into `peer_to_peer` and `odin_utilities` from this reading

- `peer_to_peer/repair`: the GF(256) repair codec, tested (one repair replaces a lost packet, k losses need k repairs, wrap around, late packets cancel out of waiting repairs, hostile
  input, a lossy stream: 168 of 209 lost packets back with 2 repairs per 16 packets at 5% loss). Not in `Link` yet.
- The room rules that a relay needs and our `Link` based rooms do not state: waiting clients do not keep a room alive, a host that reconnects replaces its old connection,
  an authorization from the host for a handoff and a generation that fences racing claims. The rollback game uses them (2026-12-26, `relay_link`): a guest takes the room and
  the match goes on with it as the host (`TODO.md`).
- The "pipe" mode (no rooms, connection to connection) is what DERP does for us; no change.

## 6. License and compatibility

PurrRelay is MIT licensed; the LiteNetLib fork inside it is MIT too (LiteNetLib). We copied no code: `repair` is written from the description of the technique with our own
wire format. A relay that speaks PurrNet's protocol would implement the format described in section 1.1, which is behaviour, not code.
