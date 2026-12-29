# make_directories

## Build and run

Run from this folder (`cd make_directories`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet  # tests
```

`DirsMake(path)` makes a folder and the missing ones above it, like `os.make_directory_all`, but one level at a time and only the levels that are not there. The standard one opens `/` and every folder below it before it makes the next, and an Android app may not open `/data`, so on a phone it answers Permission_Denied (found with Termux, see `cross_platform_development`).

```odin
import dirs "../make_directories"

if error := dirs.DirsMake(folder); error != nil { ... }
```

Known limits: the mode is the one given or the system default (a folder that was there keeps its own), not for the web (`core:os`).
