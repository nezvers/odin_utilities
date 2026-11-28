# demo_kit TODO

- (medium) The simple gui widgets (`Button`, `Toggle`, `Slider`, in `gui.odin`) are mouse only: no Tab focus, no Space or Enter. The options page of the Shorts extension is made of them, so its toggles cannot be used from the keyboard (found when a keyboard check for it failed). Add a focus order to the kit gui, or move such pages to `ui` (which has Tab, Shift+Tab and Space; the file_browser click-through checks that), then add the keyboard check to `youtube_shorts/options_drive`.
