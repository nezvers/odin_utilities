# box3d_physics TODO

- (medium) The web page does not start (2026-12-25, `odin run demo_kit/tool/web -- box3d_physics --check`): `LinkError: WebAssembly.instantiate(): Import #91 "env" "puts": function import requires a callable`, the C library of the wasm build calls `puts`, which the page's imports do not have. Found by `--all --check`; not caused by the page tool (box3d's desktop demo has no files beside `main.odin` to copy).
- (low) `SetGroundShape`: the C++ draws the ground with a procedural grid material; the ground here is a plain shaded box.
