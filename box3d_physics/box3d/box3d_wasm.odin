#+build wasm32, wasm64p32
package box3d

// The C object of the web build calls libc (memcmp, strlen, vsnprintf, fopen, ...): Odin's libc shim provides them, as it does for vendor:box3d
@(require) import _ "vendor:libc-shim"
