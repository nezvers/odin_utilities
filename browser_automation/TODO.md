# browser_automation TODO

- (low) Drag (press, move, release with steps) and touch input.
- (low) A `DriverWaitStable` that looks at the canvas element only (or a region), so a blinking cursor elsewhere does not matter.
- (medium) Several tabs, and the background worker of an extension as a target; Firefox extension pages (`webExtension.install` gives the add-on id, the moz-extension address is a random uuid).
- (medium) Chrome (branded, 137+) cannot load an extension from the command line: try `Extensions.loadUnpacked` over a pipe with `--enable-unsafe-extension-debugging`.
- (low) Safari (safaridriver speaks WebDriver classic over HTTP, not BiDi): not planned unless needed.
- (low) Mobile viewport emulation (touch, device pixel ratio) for CDP and BiDi.
