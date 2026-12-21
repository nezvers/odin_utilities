package box3d

// Where the static library of Box3D is. It is built from the C sources by `tool/build_lib` (git ignored, not part of the repository): when it is
// missing the compiler stops with the commands to run, as Odin's own vendor packages do.

LIB_PATH :: (
	     "lib/box3d_windows_amd64.lib" when ODIN_OS == .Windows && ODIN_ARCH == .amd64
	else "lib/box3d_linux_amd64.a"     when ODIN_OS == .Linux && ODIN_ARCH == .amd64
	else "lib/box3d_linux_arm64.a"     when ODIN_OS == .Linux && ODIN_ARCH == .arm64
	else "lib/box3d_darwin_arm64.a"    when ODIN_OS == .Darwin && ODIN_ARCH == .arm64
	else "lib/box3d_darwin_amd64.a"    when ODIN_OS == .Darwin && ODIN_ARCH == .amd64
	else "lib/box3d_js_wasm32.o"       when ODIN_ARCH == .wasm32
	else ""
)

when LIB_PATH != "" {
	when !#exists(LIB_PATH) {
		#panic("Could not find the compiled Box3D library at \"box3d_physics/box3d/" + LIB_PATH + "\". Build it once, from the odin_utilities folder, with:\n\n" +
			"    odin run box3d_physics/box3d/tool/build_lib\n\n" +
			"That tool clones the Box3D sources (git is needed) into references/box3d and compiles them with a C compiler: clang and llvm-ar on Windows (LLVM from https://releases.llvm.org), cc and ar on Linux and macOS (Debian and Ubuntu: sudo apt install clang llvm).\n" +
			"The web build (js_wasm32) object comes from the same tool and needs wasm-ld of LLVM too (Debian and Ubuntu: sudo apt install lld) and Odin's vendor/libc-shim.\n" +
			"To use sources you already have: set BOX3D_SOURCE=<path of the box3d checkout> before running it.")
	}
}
