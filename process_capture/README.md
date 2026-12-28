# process_capture

## Build and run

Run from this folder (`cd process_capture`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet  # tests
```

Runs a program and keeps its output, like `os.process_exec`, but without its busy loop: the Odin standard library polls the two pipes without sleeping, so a quiet child (a build, a download) holds one core of the computer at 100 % until it ends. `Exec` writes the output to two temporary files and blocks in `os.process_wait`.

```odin
import capture "../process_capture"

state, stdout, stderr, err := capture.Exec({command = {"git", "status", "--short"}}, context.temp_allocator)
```

| | |
|---|---|
| `Exec(desc, allocator)` | same arguments and results as `os.process_exec` (`desc.stdout` and `desc.stderr` stay nil) |

## Known limits
- The output is read when the child has ended: not for lines that a person must see while it runs.
- Not for the web (`#+build !js`).

Tests: `odin test .`
