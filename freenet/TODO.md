# freenet TODO

## Next
- [ ] (medium) Authentication token (`userToken` query) for nodes that require one, and a node on another computer.
- [x] (medium) `tool/room` starts nodes for the live tests. Still open: running it from `tool/test` (needs a node program on every machine).
- [ ] (low) Streamed answers (`StreamHeader`/`StreamChunk`) for states over 64 kB, if a contract ever needs it.
- [ ] (low) Web build: a WebSocket from the page (the node is on the computer, the page is not).
