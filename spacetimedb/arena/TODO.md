# arena: what is left

A task starts with `(high)`, `(medium)` (the default) or `(low)`; `(later)` is parked. `odin run tool/todo -- arena` prints the open ones.

- [x] A playable game on the database: move, coins, scoreboard, join and leave; the module in Odin, the client from the generated schema
- [x] p2p: a host with an invite (and a reply, or one code through a free DERP relay), a guest through a tunnel; tested on one machine and live through a relay
- [x] A window on raylib and Karl2D (demo_kit), a script that plays a solo game headless and in both windows
- [ ] (high) Try it between two real computers on different networks (`host --derp --internet`, `join <code>`) and write down what happened (NAT types, relay or direct, latency)
- [x] In-window start screen: name, Play solo / Host a game / Join a game, paste and copy of the codes (kit clipboard and TextField), Escape leaves a game
- [x] More than one guest: `test_three_guests_play_through_one_host` (a host and three guests in one process, port 3156: all connect with one invite, everybody sees four players, all three guests' players move on the host's screen, one leaving leaves three; 5.7 s). Still open (medium): the host's stepping while its window is minimised (a host frame rate below 17 a second slows guests, `test_how_the_host_frame_rate_changes_the_time_to_the_field` measures it), and guests that join late into a running game with many players.
- [x] Rounds: a minute each (`ROUND_TICKS`), the public `round` row (number, steps left, last winner; written once a second), the most coins wins and gets `wins` in the record, everybody starts at 0 (`test_a_round_ends_with_a_winner_and_only_the_owner_sets_its_length`, port 3158); the timer and the last winner are drawn above the field.
- [x] A second reducer with a cost: `dash` (Space): 120 units in the held direction for a coin of the round, refused without a direction or a coin (`test_a_dash_costs_a_coin_and_jumps`, port 3159)
- [x] Obstacles: five walls in `field/`, the module and the prediction move with the same `field.Move`. Speed boost done: a second pickup, the `effect` table keyed by identity and a one shot scheduled end (`boost_expiry`). Open (low): the Godot sample shows no boosts; a countdown of the boost in the window
- [x] Client side prediction for the own player (`GameSmooth`: drawn at its row plus what was held during the measured input delay; no slide back after a tap, `REST_SLACK`; found stale 2026-12-19, it was done in 617b38a6 and b1643da6). Not done: rollback of a wrong guess against the 50 ms steps (a collision with another player is only seen when the row arrives).
- [x] The same game from Godot (`godot_extension/godot_spacetimedb`: the class `ArenaClient` with host and join, the project `arena_project/`; tested headless with a host and a guest)
- [x] A dedicated server mode: `tool/server` (a program of its own, no window, no player; tested by `server_test.odin`). Console commands `stop`, `status` and `help` are done (`stop` is tested: exit code 0, the game server is gone). Still open (low): `status` shows the number of friends, not their names (the host has no names of guests)
- [x] Join by a room name through the relay (no code to paste)
- [x] Sign in with an account in the game (`openid_connect`, `immediate_ui`): the name from the claims and the identity of the person in the database (tested with a provider of our own and real servers)
- [x] The sign in is remembered between runs (refresh token in a file of the user, `offline_access`)
- [x] A module that keeps scores per person: table `record` (key = identity: name, coins ever, best in one session, sessions) written by `join` and by every pickup of `tick`, kept when the player leaves; `GameMyRecord`, an "All time" window (button in Players, off at the start so the pictures do not depend on old records); test `test_a_person_keeps_a_record_over_sessions` (port 3157)
- [ ] (low) A module that only lets in a trusted provider (`module/example/auth` shows how)
