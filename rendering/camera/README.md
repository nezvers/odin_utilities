# render_camera

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/camera
```

`Camera` (target, yaw, pitch, distance, field of view), `CameraFrame` (see a whole box), `CameraOrbit`, `CameraZoom`, `CameraPan`, `CameraEye` and `CameraBasis` (eye, forward, right, up), `CameraProject` (world point to pixels and depth for a screen size) and `CameraPickRay`.

Part of the [rendering](../README.md) collection.
