# Task

## Build and run

Run from this folder (`cd project_automation`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin check . -strict-style -vet -no-entry-point  # compile check, the library has no tests
odin run demo
```

Utility functions to do project automatizations.    
    
- Call process with arguments
- download file
- extract TAR & ZIP
- clone git repository

`odin run demo` - showcase these functions on raylib repository

The library has nothing to draw, so `demo/` is a console program (it downloads and clones raylib) and there is no `demo_common`.
