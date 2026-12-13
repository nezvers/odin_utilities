# microphone_meter TODO

- [x] (medium) Refresh the device list when a microphone is plugged in or removed (`MicRefresh`; unplugging a real one is not tried yet, a human check `(later)`).
- [x] (low) Read the peak with an atomic load for a target where a 32 bit read is not one instruction.
- [ ] (low) A `demo_raylib` once raylib and `vendor:miniaudio` can link together (they define the same symbols today).
