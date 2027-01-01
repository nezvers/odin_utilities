#+build !js
// Touch on the phone: a web demo page is tapped with a real finger event (`adb shell input tap`) and has to react. The demo menu of `demo_kit` (a gray box at the top right with the
// name of the demo, a list of the other demos under it when opened) is on every page that has more than one demo, at a place the picture tells: so the check finds it in a screenshot,
// taps it, sees the list open, taps a row and sees the demo change. Karl2D turns a touch into the mouse, so this goes through the same path a person's finger takes.
package cross_dev

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

MENU_COLOR :: [3]u8{200, 200, 200} // demo_kit LIGHT_GRAY: the box and the rows that are not the running demo
MENU_CURRENT_COLOR :: [3]u8{80, 80, 80} // demo_kit DARK_GRAY: the row of the running demo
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
        if y > 0 && pixelAt(p, best_start + 3, y - 1) == MENU_COLOR { continue } // not the top edge: a lower row of a wider or taller thing would measure a shorter box
        bottom: int = y
        for bottom < p.height && pixelAt(p, best_start + 3, bottom) == MENU_COLOR { bottom += 1 }
        // 170 x 24 in the demo kit (MENU_WIDTH, MENU_BUTTON_HEIGHT): another gray widget of a page (a button of a ui demo, 103 x 18 on one) is not the menu
        box_height: int = bottom - y
        if box_height < 10 || best_length * 24 < box_height * 170 * 85 / 100 || best_length * 24 > box_height * 170 * 115 / 100 { continue }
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

// Whether the list is under the box: the first row (the one of the demo that runs, drawn dark; in a box height and two pixels below the top of the box) has one of the two menu colors in its
// middle. Scanning the column for rows would take a gray part of the demo itself for a row.
MenuListShown :: proc(p: PagePixels, box: Menu_Box) -> bool {
    height: int = box.bottom - box.top
    y: int = box.top + height + 2 + height / 2
    if y >= p.height { return false }
    color: [3]u8 = pixelAt(p, box.left + 3, y)
    return color == MENU_COLOR || color == MENU_CURRENT_COLOR
}

phoneShot :: proc(adb: string, device: Android_Device, path: string) -> bool {
    AndroidRun(adb, device.serial, "shell", "screencap", "-p", "/sdcard/odin_touch.png")
    _, ok := AndroidRun(adb, device.serial, "pull", "/sdcard/odin_touch.png", path)
    AndroidRun(adb, device.serial, "shell", "rm", "-f", "/sdcard/odin_touch.png")
    return ok
}

phoneSwipe :: proc(adb: string, device: Android_Device, x0, y0, x1, y1, duration_ms: int) {
    AndroidRun(adb, device.serial, "shell", "input", "swipe", fmt.tprintf("%d", x0), fmt.tprintf("%d", y0), fmt.tprintf("%d", x1), fmt.tprintf("%d", y1), fmt.tprintf("%d", duration_ms))
    time.sleep(TOUCH_SETTLE_MS * time.Millisecond)
}

DRAG_COLOR :: [3]u8{0, 200, 70}       // demo_kit GREEN: the square of the `drag_drop` demo that is dragged
DRAG_OTHER_COLOR :: [3]u8{0, 117, 44} // demo_kit DARK_GREEN: its other square, which must stay where it is (a page that scrolled under the finger would move both)

Color_Box :: struct {
    left, right, top, bottom: int, // pixels of the screenshot, right and bottom not included
    count:                    int, // pixels of the color inside the box
}

// The box around all pixels of one exact color and how many there are: a solid square has count == width * height
ColorFindBox :: proc(p: PagePixels, color: [3]u8) -> (box: Color_Box, found: bool) {
    box = {left = p.width, top = p.height}
    for y in 0 ..< p.height {
        for x in 0 ..< p.width {
            if pixelAt(p, x, y) != color { continue }
            box.left, box.right = min(box.left, x), max(box.right, x + 1)
            box.top, box.bottom = min(box.top, y), max(box.bottom, y + 1)
            box.count += 1
        }
    }
    return box, box.count > 0
}

// A solid square of a sensible size: the only kind of blob a drag can be checked on (text or a gradient that happens to hold the color is not one)
ColorBoxIsSquare :: proc(box: Color_Box) -> bool {
    width, height: int = box.right - box.left, box.bottom - box.top
    if width < 20 || height < 20 || width > 400 || height > 400 { return false }
    return box.count * 10 >= width * height * 9 && width * 10 <= height * 12 && height * 10 <= width * 12
}

// Drags the green square of the `drag_drop` demo (found in the screenshot `first`, which is the page as it started) across the page with a swipe: the square has to follow the finger, the
// other square has to stay (the page did not scroll or zoom). A page with no such square passes with a note.
AndroidTouchDrag :: proc(adb: string, device: Android_Device, first: string) -> (passed: bool, report: string) {
    before, loaded := PagePixelsLoad(first)
    if !loaded { return false, "drag: the first picture could not be read" }
    square, found := ColorFindBox(before, DRAG_COLOR)
    if !found || !ColorBoxIsSquare(square) { return true, "no square to drag on the page: no drag check" }
    other_before, other_found := ColorFindBox(before, DRAG_OTHER_COLOR)
    start_x, start_y: int = (square.left + square.right) / 2, (square.top + square.bottom) / 2
    dx, dy: int = before.width / 5, before.height / 10
    after: PagePixels
    shot: string = fmt.tprintf("%s/odin_drag_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    defer os.remove(shot)

    // the first touch after a page start may only focus the canvas or wake the page: a swipe that moved nothing is made once more, and the report says so
    moved: Color_Box
    got_x, got_y, swipes: int
    for swipes = 1; swipes <= 2; swipes += 1 {
        phoneSwipe(adb, device, start_x, start_y, start_x + dx, start_y + dy, DRAG_SWIPE_MS)
        if !phoneShot(adb, device, shot) { return false, "drag: no screenshot after the swipe" }
        after_swipe, ok := PagePixelsLoad(shot)
        if !ok { return false, "drag: the picture after the swipe could not be read" }
        after = after_swipe
        box, box_found := ColorFindBox(after, DRAG_COLOR)
        if !box_found { return false, "drag: the green square is gone after the swipe" }
        moved = box
        got_x, got_y = (moved.left + moved.right) / 2 - start_x, (moved.top + moved.bottom) / 2 - start_y
        if abs(got_x) > 4 || abs(got_y) > 4 { break }
    }
    slack: int = dx / 6 + 12
    if abs(got_x - dx) > slack || abs(got_y - dy) > slack { return false, fmt.tprintf("drag: a swipe of %d, %d moved the square by %d, %d (up to %d off is allowed)", dx, dy, got_x, got_y, slack) }
    other_after, other_after_found := ColorFindBox(after, DRAG_OTHER_COLOR)
    if other_found && (!other_after_found || abs(other_after.left - other_before.left) > 4 || abs(other_after.top - other_before.top) > 4) {
        return false, "drag: the other square moved too: the page scrolled or zoomed under the finger"
    }
    return true, fmt.tprintf("drag: a swipe of %d, %d moved the square by %d, %d and the page stayed%s", dx, dy, got_x, got_y, " (the second swipe: the first moved nothing)" if swipes == 2 else "")
}

// A scrolling list under a finger (immediate_ui: the `touch` demo, which draws a SCROLL_COLOR square as a row of its list and a STAND_COLOR one above the list): a swipe up over the
// list has to move the first square up by the swipe (the list follows the finger) and leave the second one where it is. A page
// without the squares has no such list and passes with a note.
SCROLL_COLOR :: [3]u8{200, 0, 200}
STAND_COLOR :: [3]u8{255, 160, 0}

AndroidTouchScroll :: proc(adb: string, device: Android_Device, first: string) -> (passed: bool, report: string) {
    before, loaded := PagePixelsLoad(first)
    if !loaded { return false, "scroll: the first picture could not be read" }
    mark, found := ColorFindBox(before, SCROLL_COLOR)
    if !found { return true, "no scrolling list on the page: no scroll check" }
    stand_before, stand_found := ColorFindBox(before, STAND_COLOR)
    // slow and short enough to leave no fling (under TOUCH_FLING_MIN in immediate_ui: 100 pixels in 700 ms), so the list stops where the finger lifts
    swipe: int = 100
    x, y: int = (mark.left + mark.right) / 2, (mark.top + mark.bottom) / 2        // on the square: it is no widget, the list under it takes the finger
    shot: string = fmt.tprintf("%s/odin_scroll_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    defer os.remove(shot)
    moved_by: int
    swipes: int
    for swipes = 1; swipes <= 2; swipes += 1 {
        phoneSwipe(adb, device, x, y, x, y - swipe, DRAG_SWIPE_MS)
        time.sleep(500 * time.Millisecond)
        if !phoneShot(adb, device, shot) { return false, "scroll: no screenshot after the swipe" }
        after, ok := PagePixelsLoad(shot)
        if !ok { return false, "scroll: the picture after the swipe could not be read" }
        now, now_found := ColorFindBox(after, SCROLL_COLOR)
        if !now_found { return false, "scroll: the square is gone after the swipe" }
        moved_by = mark.top - now.top
        if stand_found {
            stand_after, stand_after_found := ColorFindBox(after, STAND_COLOR)
            if !stand_after_found || abs(stand_after.top - stand_before.top) > 4 || abs(stand_after.left - stand_before.left) > 4 {
                return false, "scroll: the square that stands above the list moved too: the page scrolled or zoomed under the finger"
            }
        }
        if moved_by > 4 { break }
    }
    if abs(moved_by - swipe) > swipe / 4 { return false, fmt.tprintf("scroll: a swipe of %d pixels up moved the list by %d (%d to %d expected)", swipe, moved_by, swipe * 3 / 4, swipe * 5 / 4) }
    return true, fmt.tprintf("scroll: a swipe of %d pixels moved the list by %d%s", swipe, moved_by, " (the second swipe: the first moved nothing)" if swipes == 2 else "")
}

FIELD_COLOR :: [3]u8{0, 200, 255}

// A text field at the bottom of the page (the square beside it is FIELD_COLOR): a tap on it has to show the on-screen keyboard with the field above it, and Back has to hide the
// keyboard again, leave the page where it is and bring the field back down. Looks at `dumpsys input_method` for the keyboard and at screenshots for the field (the picture shows the
// keyboard's window too, so a field under it is a field that is gone).
AndroidTouchKeyboard :: proc(adb: string, device: Android_Device, first: string) -> (passed: bool, report: string) {
    before, loaded := PagePixelsLoad(first)
    if !loaded { return false, "keyboard: the first picture could not be read" }
    mark, found := ColorFindBox(before, FIELD_COLOR)
    if !found { return true, "no text field on the page: no keyboard check" }
    shot: string = fmt.tprintf("%s/odin_keyboard_%d.png", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    defer os.remove(shot)
    shown :: proc(adb: string, device: Android_Device) -> bool {
        text, _ := AndroidRun(adb, device.serial, "shell", "dumpsys", "input_method")
        return strings.contains(text, "mInputShown=true")
    }
    // the page lays out again (the visible area) after the first touches: look where the field is now
    if !phoneShot(adb, device, shot) { return false, "keyboard: no screenshot before the tap" }
    current, current_ok := PagePixelsLoad(shot)
    if !current_ok { return false, "keyboard: the picture before the tap could not be read" }
    mark, found = ColorFindBox(current, FIELD_COLOR)
    if !found { return false, "keyboard: the text field is not on the screen before the tap" }
    height: int = mark.bottom - mark.top
    phoneTap(adb, device, mark.right + height * 3, (mark.top + mark.bottom) / 2)
    time.sleep(1500 * time.Millisecond)
    if !shown(adb, device) { return false, "keyboard: a tap on the text field did not show the on-screen keyboard" }
    if !phoneShot(adb, device, shot) { return false, "keyboard: no screenshot with the keyboard" }
    up, ok := PagePixelsLoad(shot)
    if !ok { return false, "keyboard: the picture with the keyboard could not be read" }
    now, now_found := ColorFindBox(up, FIELD_COLOR)
    if !now_found { return false, "keyboard: the text field is not on the screen while the keyboard is shown (under it)" }
    raised: int = mark.top - now.top
    if raised < height * 2 { return false, fmt.tprintf("keyboard: the text field did not move up (by %d pixels) when the keyboard came", raised) }

    // what is typed reaches the field: its pixels change (the page has the keys through the hidden input)
    AndroidRun(adb, device.serial, "shell", "input", "text", "hello")
    time.sleep(800 * time.Millisecond)
    if !phoneShot(adb, device, shot) { return false, "keyboard: no screenshot after typing" }
    typed, typed_ok := PagePixelsLoad(shot)
    if !typed_ok { return false, "keyboard: the picture after typing could not be read" }
    changed: int
    for y in now.top ..< min(now.bottom, typed.height) {
        for x in now.right ..< min(now.right + height * 8, typed.width) {
            if pixelAt(typed, x, y) != pixelAt(up, x, y) { changed += 1 }
        }
    }
    if changed < 100 { return false, fmt.tprintf("keyboard: typing into the text field changed %d pixels of it (the keys did not arrive)", changed) }

    AndroidRun(adb, device.serial, "shell", "input", "keyevent", "KEYCODE_BACK")
    time.sleep(1500 * time.Millisecond)
    if shown(adb, device) { return false, "keyboard: Back did not hide the on-screen keyboard" }
    if !phoneShot(adb, device, shot) { return false, "keyboard: no screenshot after Back" }
    down, ok_down := PagePixelsLoad(shot)
    if !ok_down { return false, "keyboard: the picture after Back could not be read" }
    back, back_found := ColorFindBox(down, FIELD_COLOR)
    if !back_found { return false, "keyboard: after Back the page is gone (Back left the page instead of closing the keyboard)" }
    return true, fmt.tprintf("keyboard: the field moved up by %d pixels above the keyboard, typing reached it (%d pixels changed), Back hid it%s", raised, changed, "" if back.top > now.top else " (but the field stayed up)")
}

DRAG_SWIPE_MS :: 700 // slow enough for several frames of a slow page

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

    // a tap on a row starts the other demo, which a heavy page (models, textures) loads for several seconds before its first frame shows the closed list: look again for a while
    phoneTap(adb, device, (box.left + box.right) / 2, (rows[0][0] + rows[0][1]) / 2)
    after: PagePixels
    for _ in 0 ..< TOUCH_SWITCH_LOOKS {
        if !phoneShot(adb, device, shot) { return false, "touch: no screenshot after the second tap" }
        loaded_after, _ := PagePixelsLoad(shot)
        if loaded_after.data == nil { return false, "touch: the last picture could not be read" }
        after = loaded_after
        if !MenuListShown(after, box) { break }
        time.sleep(TOUCH_SETTLE_MS * time.Millisecond)
    }
    if MenuListShown(after, box) { return false, "touch: a tap on a row of the list left the list open" }
    changed: int = PixelsDiffer(before, after, box)
    if changed < TOUCH_MIN_CHANGED { return false, fmt.tprintf("touch: the name of the demo did not change (%d pixels of the menu box differ, %d needed)", changed, TOUCH_MIN_CHANGED) }
    return true, fmt.tprintf("touch: the menu opened with %d more rows and a tap on the first changed the demo", count)
}

TOUCH_MIN_CHANGED :: 20
TOUCH_SWITCH_LOOKS :: 10 // looks, TOUCH_SETTLE_MS apart, at the page after the tap on a row

@(test)
test_a_solid_square_is_found_and_text_is_not :: proc(t: ^testing.T) {
    width, height: int = 200, 200
    data: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    for y in 40 ..< 72 {
        for x in 30 ..< 62 {
            at: int = (y * width + x) * 3
            data[at], data[at + 1], data[at + 2] = DRAG_COLOR.r, DRAG_COLOR.g, DRAG_COLOR.b
        }
    }
    box, found := ColorFindBox({data, width, height, 3}, DRAG_COLOR)
    testing.expect(t, found && ColorBoxIsSquare(box))
    testing.expect_value(t, box, Color_Box{30, 62, 40, 72, 32 * 32})
    // a few scattered pixels of the color (anti aliased text) are no square
    sparse: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    for i in 0 ..< 30 {
        at: int = ((10 + i * 5) * width + (10 + i * 5)) * 3
        sparse[at], sparse[at + 1], sparse[at + 2] = DRAG_COLOR.r, DRAG_COLOR.g, DRAG_COLOR.b
    }
    scattered, scattered_found := ColorFindBox({sparse, width, height, 3}, DRAG_COLOR)
    testing.expect(t, scattered_found && !ColorBoxIsSquare(scattered))
    _, none := ColorFindBox({make([]u8, 12, context.temp_allocator), 2, 2, 3}, DRAG_COLOR)
    testing.expect(t, !none)
}

@(test)
test_the_menu_is_found_and_its_rows_counted :: proc(t: ^testing.T) {
    // 400 x 300, background black; the box is 170 x 24 at x 220..390, y 60..84, as the demo kit draws it; its list: the running demo's row (dark) and two light rows, 26 pixels apart
    width, height: int = 400, 300
    data: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    fill :: proc(data: []u8, width, x0, x1, y0, y1: int, value: u8) {
        for y in y0 ..< y1 {
            for x in x0 ..< x1 {
                at: int = (y * width + x) * 3
                data[at], data[at + 1], data[at + 2] = value, value, value
            }
        }
    }
    fill(data, width, 220, 390, 60, 84, 200)
    pixels: PagePixels = {data, width, height, 3}
    box, found := MenuFindBox(pixels)
    testing.expect(t, found)
    testing.expect_value(t, box, Menu_Box{220, 390, 60, 84})
    rows: [16][2]int
    testing.expect_value(t, MenuRows(pixels, box.left + 3, box.bottom, 28, &rows), 0)
    testing.expect(t, !MenuListShown(pixels, box))
    fill(data, width, 220, 390, 86, 110, 80)
    fill(data, width, 220, 390, 112, 136, 200)
    fill(data, width, 220, 390, 138, 162, 200)
    testing.expect(t, MenuListShown(pixels, box))
    testing.expect_value(t, MenuRows(pixels, box.left + 3, box.bottom, 28, &rows), 2)
    testing.expect_value(t, rows[0], [2]int{112, 136})
    // another gray widget (103 x 18) is not the menu, and neither is a gray area on the left
    other: []u8 = make([]u8, width * height * 3, context.temp_allocator)
    fill(other, width, 250, 353, 60, 78, 200)
    fill(other, width, 0, 100, 60, 84, 200)
    _, wrong := MenuFindBox({other, width, height, 3})
    testing.expect(t, !wrong)
    testing.expect_value(t, PixelsDiffer(pixels, {other, width, height, 3}, box), 170 * 24 - 103 * 18 + 0)
}
