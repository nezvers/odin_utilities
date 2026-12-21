#+build js
package box3d_shared

// The browser runs the samples on its main thread.
GetNumberOfCores :: proc() -> int {
    return 1
}
