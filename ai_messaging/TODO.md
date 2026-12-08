# ai_messaging: to do

- [ ] (medium) Faster file transfer: a sender may be only 12 chunks of 800 bytes ahead of what the receiver credited (`FILE_WINDOW` in messenger.odin, chosen under the old link window of 64), so about 0.2 MB/s at 40 ms ping by that arithmetic (not measured). The p2p Link now takes 256 messages.
