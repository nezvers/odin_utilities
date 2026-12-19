# freenet TODO

## Next
- [x] Bearer token and a node on another computer (`RoomOpen` endpoint and token). TLS tried 2026-12-19 (throw away TLS 1.3 proxy with a self signed certificate in front of two real nodes of `tool/room up`): the client refuses the certificate by default with a clear text, `P2P_CA_FILE=<cert>` trusts it and both rooms were ready (put and subscribe through TLS), `P2P_TLS_VERIFY=off` works too. Open (low): a hosted node with a certificate of a public authority and a token (needs an account at a host).
- [x] (medium) `tool/room` starts nodes for the live tests. Still open: running it from `tool/test` (needs a node program on every machine).
- [ ] (low) Streamed answers (`StreamHeader`/`StreamChunk`) for states over 64 kB, if a contract ever needs it.
- [ ] (low) Web build: a WebSocket from the page (the node is on the computer, the page is not).
