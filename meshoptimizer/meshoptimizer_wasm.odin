#+build wasm32, wasm64p32
package meshopt

// the C++ object of the web build calls malloc, free and memcmp: Odin's libc shim provides them
@(require) import _ "vendor:libc-shim"
