# peer_to_peer: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md (limits and measured free servers are there). Builds for js too (section "Web"). The demo_kit demo is the sample game "coin grab" (section "Sample game").

## Connection core (serverless, pasted codes)
- `stun.odin`: RFC 5389 + CHANGE-REQUEST, pure.
- `code.odin` `Invite`: candidates incl. one IPv6, NAT facts; text = Crockford base32 + crc32 over a `binary_serialization` Writer. `Invite.secret` seals every packet (`PeerSeal/PeerOpen` in link.odin, replay window). Whoever has the code can join unless `LinkConfig.key` is set (a secret outside the code, mixed into the pair keys).
- `birthday.odin`: birthday punching, see the README. A symmetric NAT with random ports (own mapping DEPENDENT, delta 0) against a stable mapping + port filter: the random side (`SENDER`) opens up to 256 extra sockets (`LinkExtraOpen`: platform in link_socket.odin, a `Transport`'s `extra_*` hooks in the sim, none in the browser), the other (`SPRAYER`) sprays 256 fresh ports per 200 ms. A PUNCH or PUNCH_ACK that arrives on extra socket i makes `BirthdayRoute` (remote endpoint -> socket) which `LinkSendRaw` consults, the others close; the peer is still found by its id. Also tried while a peer is connected through a relay or the mailbox (the direct path takes over). Random against random or counting NATs is not done (TODO). The sim gives every socket of a host its own mapping and a long permission list for the sprayer (`SIM_BIG_LISTS`); `SimBirthdayTest` runs 50 seeds in both roles (`-define:BIRTHDAY_SEEDS=n`).
- `link.odin` `Link`: IPv4+IPv6 sockets or a `Transport`, STUN gathering, NAT mapping/filtering measurement, hole punching, port guessing for symmetric NATs, selective repeat reliable channel, events, inbox. Fixed capacities, ~4.4 MB, heap or global (never build one by value: `link^ = {...}` overflows the stack, see `LinkClear`); `now_ms` is a parameter.
- `netstats.odin`: ping, jitter and packet loss per peer (`LinkProbeSet`, `LinkPeerStats`), modelled on NetStats.gd of references/variant-ZombieShooter: numbered PROBE every 100 ms, 3 s window, 0.5 s grace. Loss in comes free from the gaps in the nonce counters, loss out from the packet count the probe answer carries. Always answers probes; sends them only when switched on. Test `LinkStatsMeasureLossBothWaysTest` (`drop_percent`).
- `portmap.odin`: PCP, NAT-PMP, UPnP IGD, blocking and time bounded.

## Reliable channel speed
- Why a loss repairs quickly (README "Reliable channel"): copies of unacknowledged small messages ride with new ones (`DATA_REPEATED`), resend on a gap judged by send order (`send_order`/`acked_order`), timer rtt + 4 var; unacknowledged bytes limited by delay, not by loss (`PeerFlightAdjust`). Ideas checked against `references/GameNetworkingSockets` (clone, git ignored): it NACKs gaps, has no message window, and ships a fixed send rate; its 3x ping + 60 ms timer is slower than ours.
- `WINDOW` is 256. What must stay larger than it or follow it: `REPLAY_BITS` (a narrow replay window dropped reordered packets of a full window and bulk traffic fell below the old one), `INBOX`, `SCTP_WINDOW` and the page's queues in `p2p.js`, `fake_lan.TCP_AHEAD`. The `#assert` keeps it at 512 at most: acknowledgement mask + full message must fit a WebRTC datagram. A relay is held to `FLIGHT_RELAY_MAX`.
- Two rules that keep a slow line usable, both found when the window grew (a 50 kB/s download held a small message for 15 s): the flight limit grows only with `rtt_fresh`, and a timer resend backs off all timers until a new sample (`PeerTimedOut`, Karn). Throughput alone did not show it: the bulk cases of `tool/bench` print the delay of a small message too.
- Never pass or iterate a `Peer` by value (`for peer in link.peers`): it is half a megabyte.
- Measure a change with `odin run peer_to_peer/tool/bench` (simulated line and time, same numbers every run): game like delays, then bulk throughput and waste on a limited line.
- Lanes share one window and sequence space: the wire carries no lane number, only `after` (u16: distance to the previous message of the same lane, bits 14 and 15 mark pieces of a large message, `big.odin`). `recv_next` passes only delivered messages, so a full inbox or a missing message of a lane never reorders it. `LinkConfig.pack` queues in the window (`send_unsent`) until `PeerFlush`.
- `code.odin` `INVITE_VERSION` also stands for the packet format: raise it when packets change, so old and new programs refuse each other instead of failing silently.

## Web
- Shared by every target: the Link (link, big, netstats, code, stun, turn, nacl, derp_proto, derp_link, mailbox, mailbox_link). Desktop only (`#+build !js`): link_socket, derp (TCP + TLS + threads), portmap, proxy*, tls*, relay_find, channel_probe. Browser only: link_web, derp_web + `p2p.js`. A new proc that both sides of the split call (`Derp*`, `LinkSocket*`, `LinkPlatformClose`) needs both versions.
- Tests are at the bottom of the file they test when that file is desktop only (`#+build !js`). Only for files that also build for the web are they in `<file>_test.odin` with `#+build !js` (core:testing does not build for js); `sim_*`, `derp_resilience`, `web_build` and `tls13_vectors` tests belong to no single file. `web_build_test.odin` checks the web build; `odin run peer_to_peer/tool/webcheck [-- --browser edge|firefox]` runs a real page against a native program through a live relay, in both directions (run it after touching derp_*, p2p.js or link_web).
- A library proc never calls `free_all(context.temp_allocator)`: `LinkUpdate` did while listing the network cards and destroyed the caller's strings (use `runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD`).

## Direct channel with web pages (WebRTC)
- `rtc.odin` (shared): offer/answer as `.RTC` packets over the relay (the side with the lower id offers, whole descriptions, no trickle), then the channel is a made up endpoint (`RtcEndpoint`) with `relay = false`, so the upgrade and path logic of link.odin applies unchanged. Fallback to the relay on closed or 3 s silent. `rtc_web.odin` + `p2p.js` are the driver; `rtc_test.odin` runs it all with a fake one.
- Desktop: `rtc_native.odin` drives `webrtc/` (own package, no sockets: ICE-lite, DTLS 1.2 client, SCTP for one unordered never resent channel; answers only, so it sends `RtcSignal.ASK` when its id would make it wait). It shares the UDP socket: first byte < 64 is offered to it (STUN by user name, DTLS only from addresses that signed a check). Not installed with `no_webrtc`, `relay_only`, `derp_only` or on a `Transport`. Older builds ignore `.RTC`/`ASK`, so `INVITE_VERSION` was not raised.
- A browser's datagrams are larger than ours (up to ~1250 bytes): `link.datagram` is at least 1500 (a smaller buffer lost them silently on Windows).
- `webrtc/` parses input of the network: keep every length checked (`RandomInputTest`). Tests there are offline; the real test is `odin run tool/webcheck [-- --browser edge|firefox]`, which requires a direct path.
- Reviewed 2026-12-07; rules that keep it safe: `.RTC` is not taken from a channel; an answering side takes a new attempt every `RTC_ACCEPT_MS` at most; candidates are few, unique and never loopback, multicast or the made up relay/channel addresses; a STUN check copied to another address is ignored; one SCTP control answer per packet.
- Page and shared code, reviewed 2026-12-08: only a `discoverable` host answers `WHO` (its answer holds the secret); a relay named in a code is `RelayNameOk`; `int` is 32 bits on wasm, so index with unsigned values from the network; the page's WebSocket queue is bounded.
- Also held: DTLS replay window, unencrypted alerts ignored, the server's handshake messages only in their order, SCTP set up only by our cookie. The sample asks before a link joins.
- Known and left: members of one session can derive each other's pair keys, so a channel does not prove which member is at the other end.
- `LinkClose` sends the goodbyes before it closes the relay and channels (it did not, and relayed peers waited 8 s).
- Changes here: `odin run peer_to_peer/demo_karl2d/build_web -- --play [--browser a --guest b]` is the test with real browsers.

## Sample game
- `demo_common/`: `match.odin` (rules, no network; `move` runs on both ends and must stay one arithmetic), `session.odin` (host authoritative netcode, prediction, interpolation), `demo_coins.odin` (screens and connecting). The headless test runs a host and a guest over a lossy, delayed line and requires zero corrections; the script plays solo.
- `demo_karl2d/web` is the page (join by `#code`), `demo_karl2d/build_web` builds it: `--check` (page starts, offline; part of `tool/test --browser`), `--play` (internet: page joins a headless host and a held key moves it; a page hosts after a click and the game's join connects; page and desktop and two pages must leave the relay; two desktop ends must not use the relay). Run `--play` after changing the game, p2p.js or the relay code.

## Relays
- `rendezvous.odin`: pluggable meeting place (`Rendezvous.post/fetch` by room and key; notes are binary invites, host key 0, guest key = link id) (since 2026-12-20: host key = link id with bit 31 set, reply key = link id & 0x3fffffff, mailbox notes 01 in the top two bits: three kinds that never collide; `RENDEZVOUS_NOTE_MAX` 512, a smaller fetch buffer ends the scan of a provider), `LinkRendezvousUpdate` runs host/guest from the link's role (call `LinkHost` first for a host), `RendezvousBoard` = in memory provider; tests `rendezvous_test.odin` (NAT matrix, many guests, other room). `DerpChannelKey` rooms and pasted codes stay as they are; a provider for them is not written. Timers use `LONG_AGO`, not `min(i64)` (subtraction overflows).
- `tool/meet`: the manual and live test of `RendezvousFreenet` between two computers (host and guest by room name); checked on one PC (path LAN, connected in 3 s) and see FREENET.md for the two network run.
- `rendezvous_freenet.odin`: `RendezvousFreenet(light)`, the meeting place on the public Freenet network through the light node of `freenet/light` (no node program; `peer_to_peer` imports `freenet/light`, which imports only the core `freenet`: never the other way round). `!js` only.
- `mailbox.odin`: `Mailbox` carries link datagrams as notes of the room (provider agnostic, tested on `RendezvousBoard` with a delayed write in `mailbox_test.odin`), `mailbox_link.odin` is the Link side: `MailboxEndpoint(id)` is a candidate in 198.18.0.0/15 (peers are found by the id in the packet, so a made up address punches like any other and the packet that arrives through it connects the peer with `via_relay`; a real path takes over at the next upgrade punch, `DERP_UPGRADE_MS`). It skips what a mailbox cannot do: no direct punch spam (one a 1.5 s), long silence limit (40 s), keepalive 5 s, flight limit 2 kB, `PeerPath.MAILBOX`. Room budget: 32 notes in all; a direction writes at most 3 to 4 notes (one datagram needs 3), control datagrams of a kind replace the one waiting, a flush keeps the newest data. A batch is delivered only whole and newer than the last (batches start at 0 per link id). Limit: a busy full mesh of more than 3 members does not fit the 32 notes; a post that fails keeps the data for the next flush.
- `FREENET.md`: notes on using Freenet for rendezvous and slow state instead of DERP, with a first latency measurement (the provider is the `freenet` library).
- `turn.odin`: TURN client, long term credentials, non blocking from `LinkUpdate`.
- `derp.odin` + `derp_link.odin`: free Tailscale DERP relays; failure kinds + advice, three attempts for a first connection (state stays `.CONNECTING`), reconnect with backoff, custom relay by name in invites, SIGNAL packets so the guest reply needs no pasting, direct-path upgrade. `LinkPeerRetry` restarts a failed guest peer (a reply code carried by hand takes longer than the 20 s punch timeout). A relay that stays down is replaced along `DERP_FALLBACK`. `tool/derp diagnose|map`.
- `nacl.odin`: box, verified against the derpnet C code (`references/derpnet`).
- `relay_find.odin` `RelayFind`: which TURN servers answer from here (unauthenticated Allocate), candidates with free-tier sign-up links.
- `channel_probe.odin`: is another member the host of a relay channel too.

## TLS and proxies
- `tls13.odin`: minimal TLS 1.3 client, verified against RFC 8448.
- `tls_verify.odin`: chain, name, dates, CertificateVerify via core:crypto/x509. Roots: two built in (`trust/`), system store (Windows CryptoAPI / PEM bundles), `P2P_CA_FILE`; on Windows a root missing from the store is looked up through CryptoAPI; `P2P_TLS_VERIFY=off`.
- `tls_revoke.odin`: CRL of the chain, `P2P_TLS_REVOCATION=soft|strict|off`.
- `proxy.odin`, `proxy_ntlm.odin`, `proxy_sspi_*.odin`, `proxy_tunnel.odin`: http, https, socks5, socks4 via HTTPS_PROXY / ALL_PROXY; Basic, NTLM, Windows SSPI Negotiate.

## WireGuard
- `wireguard/` (own package): optional encrypted tunnel, keys with core:crypto x25519; installs WireGuard on request (official signed installer on Windows / package manager on Linux), every step logged first, needs administrator rights; Windows and Linux only.

## Tools
- `odin run peer_to_peer/tool/<name>`: `chat`, `probe`, `portmap`, `turn`, `multi`. `multi [n] [chat flags]` starts a host and n-1 guests (up to 8), passes the codes, merges output with timestamps, exit 0/1. chat flags: `--find-relay`, `--wireguard [--yes]`, `--wireguard-dry` (whole key exchange without touching the system, used by tests).

## Tests
- `odin test peer_to_peer -strict-style -vet` (83 tests, ~3 s; `P2P_LIVE=1` adds a live relay test), `odin test peer_to_peer/wireguard -strict-style -vet` (4), `odin check peer_to_peer/tool/<name> -strict-style -vet`.
- `sim_test.odin`: simulated internet (NATs of every mapping/filtering kind, LANs, IPv6 firewalls, STUN with a second address, TURN server); the NAT pair matrix and relay/IPv6 scenarios run there. `sim_derp_test.odin`: fake relay in it. The simulation needs no sleep; real-socket tests sleep 1 ms per pump.
- `Link` and `PortMapState` are too big for a stack: `new(...)` in tests.

## Findings
- A real STUN server drops a request whose datagram is longer than its header says: send `request[:length]`.
- A pipe handed to a child on Windows keeps the child waiting for end of input: give `clip` a temp file as stdin.
- The CHANGE-REQUEST result includes the PC firewall.
- `DerpRace` hands each attempt to a detached thread; the `Derp` is shared (`references`) and allocated and freed with `runtime.heap_allocator()`, never with the allocator of the caller (a test context has a tracking allocator, and freeing from another thread through the wrong one crashes the test run silently, exit 127).
- The TLS client offers X25519 and secp256r1 key shares: servers on Azure (login.microsoftonline.com, demo.duendesoftware.com) take only P-256 and used to close the connection or answer with a HelloRetryRequest, which is not handled. Verified live against Google, Microsoft, GitHub, Cloudflare, Auth0, SpacetimeAuth. `Tls.alert` holds the description of an alert that ended a handshake.
