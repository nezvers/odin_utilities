# mic_meter TODO

- [ ] (medium) Refresh the device list when a microphone is plugged in or removed (`MicUpdateDeviceInfo` is only called at `MicInit`; a changed list can leave `current_idx` pointing at another device).
- [ ] (medium) A simulated capture device (miniaudio's null backend or a loopback feed) so the demo script can check that the bar follows a known sound and that switching devices keeps working with two devices.
- [ ] (low) Read the peak with an atomic load for a target where a 32 bit read is not one instruction.
- [ ] (low) A `demo_raylib` once raylib and `vendor:miniaudio` can link together (they define the same symbols today).
