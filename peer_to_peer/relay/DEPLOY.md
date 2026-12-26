# Running the relay

One program (`tool/relay`), one process, two ports: clients (raw TCP and WebSocket on the same port, default 7777) and the HTTP API (default 7778). It keeps everything in memory:
rooms and connections are gone when it stops. It has no TLS of its own: a proxy in front serves `https://` and `wss://`.

What the pieces are and why: [../RELAY.md](../RELAY.md). The page side: [relay_client.js](relay_client.js).

## 1. Build and settings

```
odin build tool/relay -o:speed -out:relay            (from peer_to_peer)
```

Settings come from, last wins: the environment (`RELAY_ADMIN_KEY`), the config file (`--config FILE`), the flags. One file holds all of them:

```
# relay.conf
address = 127.0.0.1        # where it listens; behind a proxy keep the loopback address
port = 7777                # clients (TCP and WebSocket)
http-port = 7778           # HTTP API
admin-key = <a long random string>
trust-proxy = true         # take the client's address from the proxy (section 3)
```

`relay serve --config relay.conf`. Without an admin key `drain` and `retire` are refused. Keep the file readable by the relay's user only (it holds the key).

Capacities and limits that are build settings (`-define:NAME=value` when building; defaults in the files named):

| Define | Default | What |
|---|---|---|
| `RELAY_CONNECTIONS` | 1024 | open client connections (about 20 MB of memory at this size, 18 kB each) |
| `RELAY_ROOMS` | 256 | rooms |
| `RELAY_GUESTS` | 64 | guests of one room |
| `RELAY_RATE` | 262144 | bytes a second one connection may send (burst twice that) |

Not settings, fixed in `relay/tcp_server.odin` and `relay/http_server.odin`: an address with 5 failed logins in a minute is refused for a minute; 10 answers of 403 or 30 rooms made
in a minute give 429 for a minute; a connection that does not log in within 10 s is closed; an empty room lives 5 minutes.

## 2. Ports and firewall

Open to the internet: only the proxy's 443. The relay's two ports stay on the loopback address. If raw TCP clients (games, not pages) should connect, publish the client port (7777) or
put a TLS stream proxy in front of it; a raw client on the open port has no encryption, so keep real secrets off it unless the link is trusted.

## 3. TLS proxy (`https://` and `wss://`)

The pages use one host name: `https://relay.example.org/api` for the API and `wss://relay.example.org/ws` for the sockets, so the client is

```js
const http = 'https://relay.example.org/api', ws = 'wss://relay.example.org/ws';
```

The relay ignores the path of a WebSocket request, and the API is mounted at `/`, so the proxy strips `/api`.

**Caddy** (gets and renews the certificate by itself):

```
relay.example.org {
    handle_path /api/* {
        reverse_proxy 127.0.0.1:7778
    }
    handle /ws {
        reverse_proxy 127.0.0.1:7777
    }
}
```

**nginx** (certificates from your own tool, here the paths of a Let's Encrypt client):

```
server {
    listen 443 ssl;
    server_name relay.example.org;
    ssl_certificate     /etc/letsencrypt/live/relay.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/relay.example.org/privkey.pem;

    location /api/ {
        proxy_pass http://127.0.0.1:7778/;
        proxy_set_header X-Forwarded-For $remote_addr;
    }
    location /ws {
        proxy_pass http://127.0.0.1:7777;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_read_timeout 1h;                # the host sends a keepalive every 15 s; a game is quiet for less than this
    }
}
```

**Why `trust-proxy`:** every request then comes from the proxy's address, and the limits (failed logins, rooms made, bans) are per address: one bad client would get everybody banned.
With `trust-proxy = true` a connection from the loopback address is counted under the address in its `X-Forwarded-For` (the last entry, the one the proxy added). Only the loopback
address is believed, so listen on it (`address = 127.0.0.1`): a relay that listens on a public address and trusts the header would let a client write its own address. A proxy on
another computer is not supported.

The API answers with `Access-Control-Allow-Origin: *` itself; do not add the header in the proxy, a page would get it twice and the browser refuses that.

## 4. Running it as a service

**Linux (systemd)**, `/etc/systemd/system/relay.service`:

```
[Unit]
Description=relay
After=network.target

[Service]
User=relay
ExecStart=/usr/local/bin/relay serve --config /etc/relay/relay.conf
# stop = drain: no new rooms, wait for the running games (up to 5 minutes), then it exits by itself
ExecStop=/usr/local/bin/relay drain --config /etc/relay/relay.conf --wait 300
TimeoutStopSec=330
Restart=on-failure
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
```

`systemctl restart relay` is then a drain followed by a start: players in a game finish it, but nobody can open a room while it drains. Its output (the status line each minute) is in
`journalctl -u relay`.

**Windows:** run `relay serve --config relay.conf` under a service wrapper or the task scheduler (start at boot, restart on failure), and stop it with `relay drain --config relay.conf`
first. There is no service control code in the program itself.

## 5. Checking and watching

- Is it up: `curl https://relay.example.org/api/status` gives `{"rooms":..,"players":..,"connections":..,"joins":..,"failures":..,"refused":..,"rate_limited":..,"room_full":..,"draining":false}`.
  Rising `failures` or `refused` means somebody is guessing secrets or hammering it (the limits above already hold them back); `rate_limited` counts connections that sent too much.
- A whole round trip without a browser: `relay check --port 7777 --http-port 7778` on the server (it makes a room, connects a host and a guest and sends a message each way).
- The program also prints one line a minute with the same numbers and the bytes relayed.

## 6. Upgrading and what is lost

A restart loses every room: hosts make new ones, pages call `createRoom` again. With one relay a drain is the polite way (above); the time without new rooms is the length of the games that
run. Rolling upgrades with several relays need the directory that sends a new room to a relay that is not draining; it is not written (RELAY.md, step 7), so a second relay is a second
address that the page picks.

## 7. What this does not give you yet

- A TLS server inside the program (the proxy does it), a directory of relays, persistent rooms, metrics export (only the status endpoint and the minute line), a log file (stdout goes to
  the service manager), limits per room beyond the guest count, a per address limit on raw TCP connections that have not logged in (only failed logins count).
