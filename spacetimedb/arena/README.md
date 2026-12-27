# arena

A small multiplayer game for trying `odin_utilities/spacetimedb`: everybody moves a coloured circle on one field and picks up coins. The whole world lives in a SpacetimeDB database; the clients only send which way they hold the stick and draw the rows they subscribed to. Players find each other with `odin_utilities/p2p`: no server of anybody's, no account.

```
odin run ../tool/setup                      # once: the server and the game module (also builds the Rust fixture when cargo is there)
odin run demo_raylib               # solo: starts a server and a game, nobody else can join
odin run demo_raylib -- host --derp      # host: prints and draws an invite code, friends join with this one code (free relay, works behind strict NATs)
odin run demo_raylib -- join <code>      # a friend: the code is all that is needed
```
<img src="docs/solo_field.png" alt="A solo game: the player (cyan, white ring) on the field with walls and coins, the Players and Connection windows on the right" width="480">

`demo_karl2d` is the same on Karl2D. Move with WASD or the arrows; the grey blocks are walls that nobody walks through, and a cyan boost that shows up now and then makes you twice as fast for five seconds. Options: `host` without `--derp` makes a code that needs a reply: the friend's program prints a reply code, paste it into the console of the host and press Enter. `--internet` adds the public address (STUN) so that a friend on another network can connect directly. `--port N` is the port of the server (3000). The last argument is your name.

**A machine that only hosts** (no window, no player): `odin run tool/server -- --derp` (or `--room NAME`, `--internet`, `--port N`, `--root FOLDER`, `--invite-file FILE`) starts the server and prints the code; without `--derp` paste each friend's reply code into its console. Friends join as usual. **A bot guest without a window** (to try the connection between two computers): `odin run tool/join -- CODE [--room] [--seconds N] [--internet]` joins the code of a server (`--relay-only` on both programs sends everything through the relay, to see what the fallback costs), walks to the coins and prints, every two seconds, the path (same network, direct, relay), the round trip and the coins taken; exit code 0 when it took a coin. Console commands of the server: `stop` ends it cleanly (the game server too, exit code 0), `status` prints the stage, the friends connected and the uptime, `help` lists them; any other line is taken as a reply code.

The host keeps the world in `arena_server/` (a persistent database, owned by the identity in `arena_server/owner.token`), so the next start continues it.

## How it works
```
 friend's computer                                         host's computer
 arena window ── websocket/HTTP ──► 127.0.0.1:port         arena window ── websocket ──► SpacetimeDB server (module: arena/module)
                     tunnel guest ══ p2p Link (UDP) ══ tunnel host ──► 127.0.0.1:3000   ▲ the same server, scheduled step every 50 ms
```
- `module/`: the game, written in Odin and run by the database: tables `player` and `coin`, reducers `join(name)` and `set_input(dx, dy)`, and a scheduled reducer `tick` (every 50 ms) that moves players, lets them pick up coins and puts new coins on the field. A player who disconnects leaves the field.
- `schema/`: generated from the module (`odin run tool/schema`): the row structs, readers and writers, `CallJoin`, `CallSetInput`, the tables for the cache.
- `game/`: the client without a window (`Game`): connection, cache of the two tables, the input, smoothing of the 20 steps per second. Used by every front end.
- `session/`: the p2p side: `HostStart` (server, published module, invite code), `GuestJoin` (the codes, the tunnel to the host's database). It is the generic `spacetimedb/session` with the arena's database and module filled in: another game uses that package (or its `Lobby`) with its own module.
- `../tunnel/`: TCP over a p2p Link, so a client reaches a server that is on another computer behind NATs.
- `demo_common/`, `demo_raylib/`, `demo_karl2d/`: the window (one demo written against `odin_utilities/demo_kit`): the start screen, the game, and two scripts (the start screen with its buttons, paste and copy; a solo game) that play headless.

## Tests
- `odin test session`: the whole chain on one computer (host, guest, codes, tunnel, two clients that play); `ARENA_LIVE=1` also joins through a real DERP relay with one code.
- `odin test demo_common`: the demo's script headless; `odin run demo_raylib -define:DEMO_TEST=true` plays it in a window (same for karl2d).
- Needs the server and the module: `odin run ../tool/setup`; the tests are skipped without them.

What to try next: TODO.md.

## Signing in
**Sign in** on the start screen opens a page of your account (Google, Discord or SpacetimeAuth, the ones with a client id in `openid_connect/providers/providers.local.txt`, see `openid_connect/README.md`, "Getting a client id"). The game never sees a password. When you are back, the name of the account is your name in the game and your identity in the database is the one of your account: the same player in every game, on every computer. Without signing in you get a new anonymous identity each time. The server that runs the game has to reach the provider to check your token (internet).

**Remembered:** after you sign in, the game keeps the refresh token of your account so that you sign in once. It is **encrypted by Windows** (DPAPI) before it is written to `%LOCALAPPDATA%\odin_utilities_arena\signin.txt`: the file is useless on another computer or under another account, and holds no readable token, name or provider. A program running as you on this computer can still ask Windows to decrypt it, like the saved passwords of a browser. On macOS and Linux nothing is kept yet and you sign in at every start (the Keychain and the Secret Service are not written). **Sign out** deletes the file; to end the session at the provider revoke the app in your account settings.

You can run two windows on one computer, also with different accounts (one signed in with Discord, another with Google): each account has its own stored sign in, and the next start restores the one you used last. The same account in two windows is one player (the second window takes it over).

**Codes are copied and pasted, never typed.** On the host press **Copy the invite code** (or **Copy the room name**), send it to your friend in any chat, and on the friend's computer press **Paste** in *Join a game*: a colored label says what was pasted (an invite code of Ada, a room, a reply code that is the wrong kind, or something that is not a code) and **Connect** works only for a right one. Without the relay the friend then sees **Copy the reply code**; the host presses **Paste** and **Accept the reply** in the Connection window and watches "Waiting for Friend to connect..." turn into the friend in the list.
