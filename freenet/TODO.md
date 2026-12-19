# freenet TODO

## Next
- [x] Bearer token and a node on another computer (`RoomOpen` endpoint and token). Open (low): try it against a real hosted node or a node of another computer on the network, TLS included.
- [x] (medium) `tool/room` starts nodes for the live tests. Still open: running it from `tool/test` (needs a node program on every machine).
- [ ] (low) Streamed answers (`StreamHeader`/`StreamChunk`) for states over 64 kB, if a contract ever needs it.
- [ ] (low) Web build: a WebSocket from the page (the node is on the computer, the page is not).
