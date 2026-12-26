# demo_kit TODO

- (medium) `tool/test --browser` loads each page but never plays its script: the rendering page failed a check (a parity check after the model drop, which a page cannot do) and nothing noticed until `odin run demo_kit/tool/web -- rendering --scripts` was run by hand (2026-12-26). Play the scripts of the changed libraries' pages in the browser stage (`--scripts`, about 20 to 60 s a page), slow ones in `SLOW_SCRIPTS`.

- (low) The focus order of the gui widgets is the call order; a demo with a different reading order cannot change it, and `TextField` is not part of the Tab walk.
