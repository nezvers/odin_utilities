#+build !js
// Touch on the phone: a web demo page is tapped with a real finger event (`adb shell input tap`) and has to react. The demo menu of `demo_kit` (a gray box at the top right with the
// name of the demo, a list of the other demos under it when opened) is on every page that has more than one demo, at a place the picture tells: so the check finds it in a screenshot,
// taps it, sees the list open, taps a row and sees the demo change. Karl2D turns a touch into the mouse, so this goes through the same path a person's finger takes.
package cross_dev

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:testing"
import "core:time"

MENU_COLOR :: [3]u8{200, 200, 200} // demo_kit LIGHT_GRAY: the box and the rows that are not the running demo
TOUCH_SETTLE_MS :: 2000            // a frame of a page in software GL can take a third of a second

Menu_Box :: struct {
    left, right, top, bottom: int, // pixels of the screenshot, right and bottom not included
}

// The pixels of a picture: a temp allocated copy owned by the image library
PagePixels :: struct {
    data:                   []u8,
    width, height, channels: int,
}

pixelAt :: proc(p: PagePixels, x, y: int) -> [3]u8 {
    at: int = (y * p.width + x) * p.channels
    return {p.data[at], p.data[at + 1], p.data[at + 2]}
}

PagePixelsLoad :: proc(path: string) -> (pixels: PagePixels, ok: bool) {
    picture, error := png.load_from_file(path, allocator = context.temp_allocator)
    if error != nil || picture == nil || picture.channels < 3 { return {}, false }
    return {picture.pixels[:], picture.width, picture.height, picture.channels}, true
}

// The closed demo menu: the highest row of the upper third of the page area that has a long run of the menu color in its right part (the top edge of the box has no text in it), then
// down along the left edge of the run while it stays that color.
MenuFindBox :: proc(p: PagePixels) -> (box: Menu_Box, found: bool) {
    // from the top of the screenshot: the canvas starts under the browser's toolbar, which is higher than the part of the page area the ink share skips (the box measured at rows 272 to 295 of 1920,
    // the skipped part ends at 288); the toolbar has no pixel of exactly the menu color
    for y in 0 ..< p.height / 3 {
        run_start, best_start, best_length: int
        in_run: bool
        for x in p.width * 3 / 10 ..< p.width {
            if pixelAt(p, x, y) == MENU_COLOR {
                if !in_run { run_start, in_run = x, true }
                if x + 1 - run_start > best_length { best_start, best_length = run_start, x + 1 - run_start }
            } else {
                in_run = false
            }
        }
        // the box is 170 pixels wide on a page that draws one pixel per pixel (the phone's: 1080 wide), so an eighth of the width is the least
        if best_length * 12 < p.width { continue }
        bottom: int = y
        for bottom < p.height && pixelAt(p, best_start + 3, bottom) == MENU_COLOR { bottom += 1 }
        if bottom - y < 10 { continue }
        return {best_start, best_start + best_length, y, bottom}, true
    }
    return
}

// The runs of the menu color down one pixel column from `from_y`, a gap of up to `max_gap` rows between them allowed (the rows of the open list are two pixels apart, and the row of the running demo in between is dark gray: a gap as high as a row):
// the closed menu has none under its box, an open one has a row for every demo that is not running.
MenuRows :: proc(p: PagePixels, column, from_y, max_gap: int, rows: ^[16][2]int) -> int {
    count, gap, start: int
    inside: bool
    for y in from_y ..< p.height {
        if pixelAt(p, column, y) == MENU_COLOR {
            if !inside { start, inside = y, true }
            gap = 0
        } else {
            if inside {
                if count < len(rows) { rows[count] = {start, y} }
                count += 1
                inside = false
            }
            gap += 1
            if gap > max_gap { break }
        }
    }
    if inside && count < len(rows) {
        rows[count] = {start, p.height}
        count += 1
    }
    return min(count, len(rows))
}

// How many pixels of the rectangle differ between two pictures of the same size
PixelsDiffer :: proc(a, b: PagePixels, box: Menu_Box) -> int {
    if a.width != b.width || a.height != b.height { return 0 }
    count: int
    for y in box.top ..< box.bottom {
        for x in box.left ..< box.right {
            if pixelAt(a, x, y) != pixelAt(b, x, y) { count += 1 }
        }
    }
    return count
}

phoneShot :: proc(adb: string, device: Android_Device, path: string) -> bool {
    AndroidRun(adb, device.serial, "shell", "screencap", "-p", "/sdcard/odin_touch.png")
    _, ok := AndroidRun(adb, device.serial, "pull", "/sdcard/odin_touch.png", path)
    AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_touch.png")
    return ok
}

phoneTap :: proc(adb: string, device: Android_Device, x, y: int) {
    AndroidRun(adb, device.serial, "shell", "input", "tap", fmt.tprintf("%d", x), fmt.tprintf("%d", y))
    time.sleep(TOUCH_SETTLE_MS * time.Millisecond)
}

// Taps the demo menu of the page that is on the screen (`first` is a screenshot of it): the list has to open, a tap on its first row has to close it and show another demo's name.
// A page without a menu (one demo only) passes with a note.
AndroidTouchMenu :: proc(adb: string, device: Android_Device, first: string) -> (passed: bool, report: string) {
    before, loaded := PagePixelsLoad(first)
    if !loaded { return false, "touch: the first picture could not be read" }
    box, found := MenuFindBox(before)
    if !found { return true, "no demo menu on the page (one demo): no touch check" }
    height: int = box.bottom - box.top
    shot: string = fmt.tprintf("%s/odin_touch_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    defer os.remove(shot)

    phoneTap(adb, device, (box.left + box.right) / 2, (box.top + box.bottom) / 2)
    if !phoneShot(adb, device, shot) { return false, "touch: no screenshot after the first tap" }
    opened, _ := PagePixelsLoad(shot)
    rows: [16][2]int
    count: int = MenuRows(opened, box.left + 3, box.bottom, height + 4, &rows) if opened.data != nil else 0
    if count == 0 { return false, "touch: a tap on the demo menu did not open its list" }

    phoneTap(adb, device, (box.left + box.right) / 2, (rows[0][0] + rows[0][1]) / 2)
    if !phoneShot(adb, device, shot) { return false, "touch: no screenshot after the second tap" }
    after, _ := PagePixelsLoad(shot)
    if after.data == nil { return false, "touch: the last picture could not be read" }
    still: [16][2]int
    if MenuRows(after, box.left + 3, box.bottom, height + 4, &still) > 0 { return false, "touch: a tap on a row of the list left the list open" }
    changed: int = PixelsDiffer(before, after, box)
    if changed < TOUCH_MIN_CHANGED { return false, fmt.tprintf("touch: the name of the demo did not change (%d pixels of the menu box differ, %d needed)", changed, TOUCH_MIN_CHANGED) }
    return true, fmt.tprintf("touch: the menu opened with %d more rows and a tap on the first changed the demo", count)
}

TOUCH_MIN_CHANGED :: 20

@(test)
test_the_menu_is_found_and_its_rows_counted :: proc(t: ^testing.T) {
    // 100 x 100, three channels, background black; page area starts at row 15; the box is 40 wide, 6 high at x 55..95, y 20..26; a row below it at y 28..34
    width, height: int = 100, 100
    data: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    fill :: proc(data: []u8, width, x0, x1, y0, y1: int) {
        for y in y0 ..< y1 {
            for x in x0 ..< x1 {
                at: int = (y * width + x) * 3
                data[at], data[at + 1], data[at + 2] = 200, 200, 200
            }
        }
    }
    fill(data, width, 55, 95, 20, 32)
    pixels: PagePixels = {data, width, height, 3}
    box, found := MenuFindBox(pixels)
    testing.expect(t, found)
    testing.expect_value(t, box, Menu_Box{55, 95, 20, 32})
    rows: [16][2]int
    testing.expect_value(t, MenuRows(pixels, box.left + 3, box.bottom, 4, &rows), 0)
    fill(data, width, 55, 95, 34, 40)
    testing.expect_value(t, MenuRows(pixels, box.left + 3, box.bottom, 4, &rows), 1)
    testing.expect_value(t, rows[0], [2]int{34, 40})
    fill(data, width, 55, 95, 42, 48)
    testing.expect_value(t, MenuRows(pixels, box.left + 3, box.bottom, 4, &rows), 2)
    // a gray area that is not a box of the right size is not the menu
    blank: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    fill(blank, width, 0, 10, 20, 32)
    _, other := MenuFindBox({blank, width, height, 3})
    testing.expect(t, !other)
    testing.expect_value(t, PixelsDiffer(pixels, {blank, width, height, 3}, box), 40 * 12)
}
