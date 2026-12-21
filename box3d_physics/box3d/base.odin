package box3d

// Prototype for user allocation function.
//	@param size the allocation size in bytes
//	@param alignment the required alignment, guaranteed to be a power of 2
AllocFcn :: #type proc "c" (size: uint, alignment: i32) -> rawptr

// Prototype for user free function.
//	@param mem the memory previously allocated through `AllocFcn`
//	@param size the size of the allocation in bytes.
FreeFcn :: #type proc "c" (mem: rawptr, size: uint)

// Prototype for the user assert callback. Return 0 to skip the debugger break.
AssertFcn :: #type proc "c" (condition: cstring, fileName: cstring, lineNumber: i32) -> i32

// Prototype for user log callback. Used to log warnings.
LogFcn :: #type proc "c" (message: cstring)

// Version numbering scheme.
// See https://semver.org/
Version :: struct {
	// Significant changes
	major: i32,

	// Incremental changes
	minor: i32,

	// Bug fixes
	revision: i32,
}
