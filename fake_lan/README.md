# fake_lan

## Build and run

Run from this folder (`cd fake_lan`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
odin run tool/check -- host               # real network check, host side (prints a code); the guest: odin run tool/check -- join <code>
```

Play LAN co-op games over the internet without a VPN driver or administrator rights. One player hosts a room and picks the game; friends join with a pasted code (p2p hole punching, relays as fallback). On every friend's computer the game's ports are opened and forwarded to the host's game, and the host's "game found on the LAN" announcements are repeated on their network, so the game's LAN list shows the host.

```odin
lan: ^fake_lan.FakeLan = new(fake_lan.FakeLan)
profile, _ := fake_lan.ProfileParse("t7777 u27015-27020 a4445@224.0.2.60!mc", "my game")
fake_lan.LanHost(lan, profile)                 // or fake_lan.LanGuest(lan) on the other side
// every frame, after p2p.LinkUpdate:  fake_lan.LanUpdate(lan, link, now_ms)
// on p2p events: PEER_CONNECTED -> LanPeerConnected (host), PEER_LOST -> LanPeerLost
```

Demo: `odin run demo_raylib` or `odin run demo_karl2d`. Type a **LAN user name** (the label of your connection in the room, not a game name), give the room a **room name** (what guests see), pick a **game preset** (it fills in the fields below it: TCP ports, UDP ports and the optional announcement with its multicast group; every field stays editable, an optional part has an enable toggle), then **Host LAN** (copy the code, paste the friend's reply) or **Join LAN** (paste the host's code, send the reply back). Only the host sets up the ports and the preset: a guest fills in nothing but the LAN user name, the host sends the settings. The connected page lists the members of the room; the host adds more guests there with the same invite code (copy it, paste each guest's reply, up to 8). **Learn from game** (next to the announcement field) listens for 30 s on about 12000 UDP ports for a broadcast while you start the game as the host, lists where something arrived (port, count, sender, first bytes) and fills the announcement field from the entry you pick; it hears broadcasts on those ports and the group Minecraft Java uses (224.0.2.60, port 4445), and "Use" then switches the multicast group on too; other multicast groups are not listened on. When the heard packet names the game's TCP port the way Terraria or Minecraft do, "Use" also switches on the matching toggle. Each member row shows the address to use: the host answers on every guest's computer at `127.0.0.1`, with a "Copy IP" button to paste it as the server address in a game. With **Relay** on (the default) the host connects to a free DERP relay (Tailscale's public ones, no account) and its code names it: a guest joins through the relay, so no reply code has to be pasted back, and two strict NATs still connect (the relay carries the traffic until a direct path works). Off, the demo uses only the codes and the direct path. When something goes wrong a red message appears with **Copy debug info**, which copies the state, the peers, the counters and the log for a bug report. The host's game is started as usual: Minecraft "Open to LAN" shows up in the guests' game list; for the other presets the guest connects to `localhost`. Terraria announces on UDP 8888 (measured: magic, the TCP port, the world name; the profile takes the TCP port from the packet, `a8888!tr`, so a host on another port than 7777 works too), so its list of local games can show the room, and Join via IP with 127.0.0.1 port 7777 always works.

**Linux with a firewall** (`ufw` with its default of dropping incoming traffic, as on Omarchy): such a computer does not receive its own broadcasts. fake_lan notices it. A guest needs nothing: the announcements are also delivered to the local addresses. A host has to let the game's announcement in, or it is not caught (`sudo ufw allow 8888/udp` for Terraria; the log names the port. Not tried with the rule in place). Friends who connect to `127.0.0.1` by hand are not affected.

Real network check without a game (`tool/check`): the host runs a stand in game (TCP server that answers in upper case, UDP server, a game that announces itself) and prints a code; `odin run tool/check -- join <code or @file>` on another computer (or the same one with `--shift 1000`, and `--shift 2000` for a second guest on it) talks to it through the fake LAN and exits 0 when the TCP answer, the UDP answer and the announcement arrived. `host --guests 2` waits for two guests (one code serves all), `--relay-only` makes the code carry only the DERP relay, `--no-relay` leaves the relay out. `odin run tool/check -- sniff 8888 4445 224.0.2.60@4445` prints every datagram that arrives on those UDP ports (a multicast group as `group@port`): a way to learn what a game announces for a preset (the port has to be guessed; Wireshark finds it). Measured 2026-12-06 on one computer over the real relay (Tailscale DERP, code with the relay only): one guest and two guests with the same code, all three results passed, the path started relayed and the guests ended direct. Measured 2026-12-07 between two computers on different networks (Windows and Linux with `ufw`, each as host once): all three results passed, direct at about 18 ms and through the relay alone at about 100 ms, no UDP of 500 lost.

Limits: guests reach the host, not each other; games that put the host's IP inside packets, or find servers some other way than the profile lists, are not served; the profile's ports must be free on the guests' computers; the built in profiles are from documentation, use "Custom ports" when a game differs. Guests connect to `localhost` when the game has no LAN list.
