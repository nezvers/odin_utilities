package widgets

import "core:mem"
import "core:strconv"
import "core:testing"
import "core:time"
import "core:time/datetime"
import "core:time/timezone"
import tui ".."

// A calendar to pick a day from, a date picker field that opens one, and the date arithmetic they need.

// A day: year, month 1 to 12, day 1 to 31. The zero value is no day.
Date :: datetime.Date

CALENDAR_WIDTH :: 21                                     // 7 days of 3 cells
CALENDAR_HEIGHT :: 8                                     // the title, the day names and 6 weeks
CALENDAR_YEAR_MIN :: 1
CALENDAR_YEAR_MAX :: 9999

CalendarState :: struct {
    selected: Date,                                      // the chosen day; zero until one is chosen
    cursor: Date,                                        // the day the keys move; its month is the one shown. Zero: the selected day, or today
    open: bool,                                          // DatePicker: the calendar is showing
    // Today as found by the clock, kept for a minute (finding the local time zone reads the system).
    today: Date,
    today_at: time.Tick,
    // What the overlay of a date picker needs, kept from the frame it was asked for.
    popup: tui.Rect,
    grid: tui.Rect,
    options: CalendarOptions,
    shown_today: Date,
    shown_text: [16]u8,                                  // DatePicker: the chosen day as the field lists it (the list points here)
    // A press on a day: the cursor follows a drag over the days, the release on one chooses it. The grid stays the one of the press.
    pressing: bool,
    press_first: Date,
}

CalendarOptions :: struct {
    sunday_first: bool,                                  // weeks start on Sunday instead of Monday
    today: Date,                                         // the day marked as today; zero: the local date
    marked: []Date,                                      // days with something on them: a dot after the number
    months: [12]string,                                  // the names of the months, January first; "" keeps the English one
    weekdays: [7]string,                                 // two cell names of the days, Monday first; "" keeps "Mo" to "Su"
    placeholder: string,                                 // DatePicker: shown while no day is chosen (markup)
}

// A month to pick a day from:
//
//   ‹  December 2026  ›
//   Mo Tu We Th Fr Sa Su
//   30  1  2  3  4  5  6
//    7  8  9 10 11 12 13
//   ...
//
// Today is in the accent color, the chosen day in the selected style and marked days have a dot. While focused: Left Right (h l) move the cursor
// a day, Up Down (k j) a week, PageUp PageDown a month, Shift with them a year, Home End to the first and last day of the month, t to today;
// Enter or Space choose the day of the cursor. A click on a day chooses it (on the release: a drag over the days moves the cursor, a release
// off them chooses nothing), on ‹ or › (or the wheel) changes the month. A bigger area keeps the grid at its top, centered. Returns true when
// `state.selected` changed.
//
//   if Calendar(&ui, area, &day, {marked = event_days}) { ... day.selected ... }
Calendar :: proc(ui: ^Ui, area: tui.Rect, state: ^CalendarState, options: CalendarOptions = {}) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    old: Date = state.selected
    today: Date = CalendarToday(ui, state, options)
    CalendarEnsureCursor(state, today)
    grid: tui.Rect = CalendarGrid(area)

    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        if CalendarKey(state, key, today) != .IGNORED {
            UiConsume(ui, index)
        }
    }
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, state, grid, &mouse_it) {
        if mouse.kind == .PRESS && mouse.button == .LEFT && tui.TuiRectContains(grid, mouse.x, mouse.y) {
            UiFocus(ui, state)
        }
        if CalendarMouse(state, mouse, grid, options.sunday_first) != .IGNORED {
            UiConsume(ui, index)
        }
        // a press on a day takes the pointer until its release, which may come from anywhere
        if state.pressing {
            ui.active = state
        } else if ui.active == state {
            ui.active = nil
        }
    }

    x, y, over := UiHover(ui, state, grid)
    CalendarDraw(ui, grid, state, options, today, UiFocused(ui, state), x, y, over)
    return state.selected != old
}

// A field showing the chosen day ("2026-12-08", or the placeholder) that opens a calendar under it (above it when there is more room there),
// over every other widget. Enter or Space (while focused) or a click open it. While open it takes every event of the frame, with the keys and
// clicks of `Calendar`; choosing a day closes it, and so do Esc and a click anywhere else. Returns true when `state.selected` changed.
DatePicker :: proc(ui: ^Ui, area: tui.Rect, state: ^CalendarState, options: CalendarOptions = {}) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 {
        state.open = false
        return false
    }
    old: Date = state.selected
    today: Date = CalendarToday(ui, state, options)
    popup: tui.Rect = SelectPlace(tui.TuiScreenRect(ui.t), area, CALENDAR_WIDTH + 2, CALENDAR_HEIGHT + 2)
    grid: tui.Rect = CalendarGrid(SelectInside(ui, popup))

    if SelectHeld(ui, &state.open) {
        CalendarEnsureCursor(state, today)
        for event, index in ui.popup_events {
            defer ui.handled_store[index] = true
            if !state.open {
                continue
            }
            #partial switch value in event {
            case tui.Key:
                #partial switch CalendarKey(state, value, today) {
                case .CHOSE:
                    state.open = false
                case .IGNORED:
                    if value.code == .ESCAPE {
                        state.open = false
                    }
                }
            case tui.Mouse:
                switch {
                case CalendarMouse(state, value, grid, options.sunday_first) == .CHOSE:
                    state.open = false
                case value.kind == .PRESS && !tui.TuiRectContains(popup, value.x, value.y):
                    state.open = false                   // a click anywhere else
                }
            }
        }
    } else {
        was_open: bool = state.open
        key_it: EventIter
        for key, index in UiNextKey(ui, state, &key_it) {
            if key.code == .ENTER || (key.code == .CHARACTER && key.character == ' ' && key.modifiers == {}) {
                state.open = true
                UiConsume(ui, index)
            }
        }
        mouse_it: EventIter
        for mouse, index in UiNextMouse(ui, nil, area, &mouse_it) {
            if mouse.kind == .PRESS && mouse.button == .LEFT {
                UiFocus(ui, state)
                state.open = !state.open
                UiConsume(ui, index)
            }
        }
        if state.open && !was_open {
            state.cursor = state.selected if DateValid(state.selected) else today
            state.pressing = false                       // the release of the press that opened it chooses nothing
        }
    }

    _, _, hot := UiHover(ui, state, area)
    style: tui.Style = ui.theme.button
    switch {
    case state.open || UiFocused(ui, state):
        style = ui.theme.button_focused
    case hot:
        style = StylePatch(style, ui.theme.hover)
    }
    tui.TuiFill(ui.t, area, ' ', style)
    UiAccess(ui, {role = .COMBO_BOX, name = options.placeholder, text = DateString(state.shown_text[:], state.selected) if DateValid(state.selected) else "", rect = area, focusable = true, focused = UiFocused(ui, state), open = state.open})
    y: int = area.y + (area.height - 1) / 2
    pen: Pen = PenBegin(ui.t, {area.x + 1, y, max(area.width - 3, 0), 1}, ui.glyphs[:], .ELLIPSIS, .LEFT, style)
    if DateValid(state.selected) {
        text: [16]u8
        PenWrite(&pen, DateString(text[:], state.selected))
    } else {
        PenMarkup(&pen, options.placeholder, StylePatch(style, ui.theme.muted))
    }
    PenFinish(&pen)
    if area.width >= 3 {
        tui.TuiPut(ui.t, area.x + area.width - 2, y, '▴' if state.open else '▾', style)
    }

    if state.open {
        CalendarEnsureCursor(state, today)
        UiPopup(ui, &state.open)
        state.popup, state.grid, state.options, state.shown_today = popup, grid, options, today
        UiOverlay(ui, CalendarOverlay, state, &state.open)
    }
    return state.selected != old
}

// ---- dates ------------------------------------------------------------------------------------------------------------------------------------------------------------

// Whether `date` is a real day (the zero day is not).
DateValid :: proc(date: Date) -> bool {
    return datetime.validate(date) == .None
}

// Whether `year` has a 29th of February.
DateLeapYear :: proc(year: int) -> bool {
    return datetime.is_leap_year(i64(year))
}

// How many days the month has (0 for a month that does not exist).
DateDaysInMonth :: proc(year: int, month: int) -> int {
    if month < 1 || month > 12 {
        return 0
    }
    last, _ := datetime.last_day_of_month(i64(year), i8(month))
    return int(last)
}

// The day as "2006-01-02" in `into` ("" for no day or a buffer under 10 bytes).
DateString :: proc(into: []u8, date: Date) -> string {
    if !DateValid(date) || len(into) < 10 || date.year > CALENDAR_YEAR_MAX {
        return ""
    }
    DateDigits(into[0:4], int(date.year))
    into[4] = '-'
    DateDigits(into[5:7], int(date.month))
    into[7] = '-'
    DateDigits(into[8:10], int(date.day))
    return string(into[:10])
}

@(private)
DateDigits :: proc(into: []u8, value: int) {
    remaining: int = value
    for index: int = len(into) - 1; index >= 0; index -= 1 {
        into[index] = u8('0' + remaining % 10)
        remaining /= 10
    }
}

// `date` moved by `days` (back when negative). A result outside the years 1 to 9999 leaves it where it is.
DateAddDays :: proc(date: Date, days: int) -> Date {
    if !DateValid(date) {
        return date
    }
    result: Date = datetime.unsafe_ordinal_to_date(datetime.unsafe_date_to_ordinal(date) + i64(days))
    return result if DateValid(result) && result.year >= CALENDAR_YEAR_MIN && result.year <= CALENDAR_YEAR_MAX else date
}

// The days from `a` to `b`: negative when `b` is earlier, 0 when one of them is no day.
DateDiff :: proc(a: Date, b: Date) -> int {
    if !DateValid(a) || !DateValid(b) {
        return 0
    }
    return int(datetime.unsafe_date_to_ordinal(b) - datetime.unsafe_date_to_ordinal(a))
}

// `date` moved by `months`, on the same day or the last of the month when that is shorter: January 31 plus a month is February 28 (29). The
// year stays within 1 to 9999.
DateAddMonths :: proc(date: Date, months: int) -> Date {
    if !DateValid(date) {
        return date
    }
    total: int = int(date.month) - 1 + months
    year: int = int(date.year) + DateFloorDiv(total, 12)
    month: int = total - DateFloorDiv(total, 12) * 12 + 1
    if year < CALENDAR_YEAR_MIN || year > CALENDAR_YEAR_MAX {
        return date
    }
    return {i64(year), i8(month), i8(min(int(date.day), DateDaysInMonth(year, month)))}
}

// The day of the week (Sunday is 0).
DateWeekday :: proc(date: Date) -> datetime.Weekday {
    return datetime.day_of_week(datetime.unsafe_date_to_ordinal(date))
}

@(private)
DateFloorDiv :: proc(a: int, b: int) -> int {
    quotient: int = a / b
    if a % b != 0 && (a < 0) != (b < 0) {
        quotient -= 1
    }
    return quotient
}

// How far the local time of this machine is ahead of UTC at `moment` (0 when the system does not tell). Reading the time zone takes about a
// millisecond and uses a small stack buffer; keep the answer instead of asking for every frame.
DateLocalOffset :: proc(moment: time.Time) -> time.Duration {
    memory: [16384]u8
    arena: mem.Arena
    mem.arena_init(&arena, memory[:])
    region, found := timezone.region_load("local", mem.arena_allocator(&arena))
    if !found || region == nil {
        return 0
    }
    utc, converted := time.time_to_datetime(moment)
    if !converted {
        return 0
    }
    local, ok := timezone.datetime_to_tz(utc, region)
    if !ok {
        return 0
    }
    shifted, valid := time.datetime_to_time(local)
    return time.diff(moment, shifted) if valid else 0
}

// The day of `moment` on this machine's clock.
DateLocal :: proc(moment: time.Time) -> Date {
    shifted: time.Time = time.time_add(moment, DateLocalOffset(moment))
    result, _ := time.time_to_datetime(shifted)
    return result.date
}

// Today where the program runs.
DateToday :: proc() -> Date {
    return DateLocal(time.now())
}

// ---- the calendar ---------------------------------------------------------------------------------------------------------------------------------------------------

// Today, from the options or the clock (kept in the state for a minute).
@(private)
CalendarToday :: proc(ui: ^Ui, state: ^CalendarState, options: CalendarOptions) -> Date {
    if DateValid(options.today) {
        return options.today
    }
    if !DateValid(state.today) || time.tick_diff(state.today_at, ui.now) > time.Minute {
        state.today, state.today_at = DateToday(), ui.now
    }
    return state.today
}

@(private)
CalendarEnsureCursor :: proc(state: ^CalendarState, today: Date) {
    if !DateValid(state.cursor) {
        state.cursor = state.selected if DateValid(state.selected) else today
    }
}

// The place of the grid in `area`: at the top, centered across.
@(private)
CalendarGrid :: proc(area: tui.Rect) -> tui.Rect {
    width: int = min(area.width, CALENDAR_WIDTH)
    return {area.x + (area.width - width) / 2, area.y, width, min(area.height, CALENDAR_HEIGHT)}
}

@(private)
CalendarAction :: enum u8 {
    IGNORED,
    MOVED,                                               // the cursor, or the month shown
    CHOSE,                                               // a day
}

@(private)
CalendarKey :: proc(state: ^CalendarState, key: tui.Key, today: Date) -> CalendarAction {
    date: Date = state.cursor
    year_step: bool = .SHIFT in key.modifiers
    #partial switch key.code {
    case .LEFT:
        date = DateAddDays(date, -1)
    case .RIGHT:
        date = DateAddDays(date, 1)
    case .UP:
        date = DateAddDays(date, -7)
    case .DOWN:
        date = DateAddDays(date, 7)
    case .PAGE_UP:
        date = DateAddMonths(date, -12 if year_step else -1)
    case .PAGE_DOWN:
        date = DateAddMonths(date, 12 if year_step else 1)
    case .HOME:
        date.day = 1
    case .END:
        date.day = i8(DateDaysInMonth(int(date.year), int(date.month)))
    case .ENTER:
        state.selected = date
        return .CHOSE
    case .CHARACTER:
        if key.modifiers != {} {
            return .IGNORED
        }
        switch key.character {
        case 'h':
            date = DateAddDays(date, -1)
        case 'l':
            date = DateAddDays(date, 1)
        case 'k':
            date = DateAddDays(date, -7)
        case 'j':
            date = DateAddDays(date, 7)
        case 't':
            date = today
        case ' ':
            state.selected = date
            return .CHOSE
        case:
            return .IGNORED
        }
    case:
        return .IGNORED
    }
    state.cursor = date
    return .MOVED
}

@(private)
CalendarMouse :: proc(state: ^CalendarState, mouse: tui.Mouse, grid: tui.Rect, sunday_first: bool) -> CalendarAction {
    // the drag and the release of a press on a day count anywhere: off the days they choose nothing
    #partial switch mouse.kind {
    case .DRAG:
        if !state.pressing {
            return .IGNORED
        }
        // the cursor follows within the month shown only: a day of the next month would turn the page under the pointer
        if date, on := CalendarDayAt(state.press_first, grid, mouse.x, mouse.y); on && date.month == state.cursor.month {
            state.cursor = date
        }
        return .MOVED
    case .RELEASE:
        if !state.pressing {
            return .IGNORED
        }
        state.pressing = false
        if date, on := CalendarDayAt(state.press_first, grid, mouse.x, mouse.y); on {
            state.cursor, state.selected = date, date
            return .CHOSE
        }
        return .MOVED
    }
    if !tui.TuiRectContains(grid, mouse.x, mouse.y) {
        return .IGNORED
    }
    #partial switch mouse.kind {
    case .WHEEL_UP:
        state.cursor = DateAddMonths(state.cursor, -1)
        return .MOVED
    case .WHEEL_DOWN:
        state.cursor = DateAddMonths(state.cursor, 1)
        return .MOVED
    case .PRESS:
        if mouse.button != .LEFT {
            return .IGNORED
        }
        x: int = mouse.x - grid.x
        y: int = mouse.y - grid.y
        first: Date = CalendarFirstShown(state.cursor, sunday_first)
        switch {
        case y == 0 && x < 2:
            state.cursor = DateAddMonths(state.cursor, -1)
        case y == 0 && x >= CALENDAR_WIDTH - 2:
            state.cursor = DateAddMonths(state.cursor, 1)
        case:
            if date, on := CalendarDayAt(first, grid, mouse.x, mouse.y); on {
                state.pressing, state.press_first = true, first
                if date.month == state.cursor.month {
                    state.cursor = date
                }
            }
        }
        return .MOVED
    }
    return .IGNORED
}

// The day under a cell of the grid whose first day is `first`.
@(private)
CalendarDayAt :: proc(first: Date, grid: tui.Rect, x: int, y: int) -> (date: Date, on: bool) {
    column: int = x - grid.x
    row: int = y - grid.y - 2
    if !tui.TuiRectContains(grid, x, y) || row < 0 || row >= 6 || column >= CALENDAR_WIDTH {
        return
    }
    return DateAddDays(first, row * 7 + column / 3), true
}

// The first day of the grid of the month of `cursor`: the first day of the week on or before the 1st.
@(private)
CalendarFirstShown :: proc(cursor: Date, sunday_first: bool) -> Date {
    first: Date = {cursor.year, cursor.month, 1}
    return DateAddDays(first, -CalendarColumn(first, sunday_first))
}

// The column of the weekday of `date`: 0 is the first day of the week.
@(private)
CalendarColumn :: proc(date: Date, sunday_first: bool) -> int {
    weekday: int = int(DateWeekday(date))
    return weekday if sunday_first else (weekday + 6) % 7
}

@(private, rodata)
CALENDAR_MONTHS := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}

@(private, rodata)
CALENDAR_WEEKDAYS := [7]string{"Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"}

// The days as the list names them (a name must outlive the frame, so no formatting).
@(private, rodata)
CALENDAR_DAY_NAMES := [32]string{"", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19", "20", "21", "22", "23", "24", "25", "26", "27", "28", "29", "30", "31"}

@(private)
CalendarOverlay :: proc(ui: ^Ui, data: rawptr) {
    state: ^CalendarState = (^CalendarState)(data)
    Box(ui, state.popup, "", {focused = true, fill = ui.theme.modal})
    over: bool = UiPointerFree(ui)
    CalendarDraw(ui, state.grid, state, state.options, state.shown_today, true, ui.pointer.x, ui.pointer.y, over)
}

@(private)
CalendarDraw :: proc(ui: ^Ui, grid: tui.Rect, state: ^CalendarState, options: CalendarOptions, today: Date, has_focus: bool, pointer_x: int, pointer_y: int, pointer_on: bool) {
    cursor: Date = state.cursor
    lit: bool = pointer_on && tui.TuiRectContains(grid, pointer_x, pointer_y)
    hover_x: int = pointer_x - grid.x
    hover_y: int = pointer_y - grid.y

    // ‹  December 2026  ›
    name: string = options.months[cursor.month - 1]
    if name == "" {
        name = CALENDAR_MONTHS[cursor.month - 1]
    }
    title: [96]u8
    length: int = min(len(name), len(title) - 6)
    copy(title[:], name[:length])
    title[length] = ' '
    year: string = strconv.write_int(title[length + 1:], i64(cursor.year), 10)
    length += 1 + len(year)
    title_text: string = string(title[:length])
    UiAccess(ui, {role = .TABLE, name = name, rect = grid, focusable = true, focused = has_focus})
    TextDraw(ui.t, grid.x + max((CALENDAR_WIDTH - TextCells(title_text)) / 2, 0), grid.y, title_text, ui.theme.title, grid.width)
    arrow_left: tui.Style = ui.theme.muted
    arrow_right: tui.Style = ui.theme.muted
    if lit && hover_y == 0 && hover_x < 2 {
        arrow_left = StylePatch(arrow_left, ui.theme.hover)
    }
    if lit && hover_y == 0 && hover_x >= CALENDAR_WIDTH - 2 {
        arrow_right = StylePatch(arrow_right, ui.theme.hover)
    }
    tui.TuiPut(ui.t, grid.x, grid.y, '‹', arrow_left)
    if grid.width >= CALENDAR_WIDTH {
        tui.TuiPut(ui.t, grid.x + CALENDAR_WIDTH - 1, grid.y, '›', arrow_right)
    }
    if grid.height < 2 {
        return
    }

    // Mo Tu We Th Fr Sa Su
    for column in 0 ..< 7 {
        weekday: int = (column + 6) % 7 if options.sunday_first else column   // into the Monday first names
        label: string = options.weekdays[weekday]
        if label == "" {
            label = CALENDAR_WEEKDAYS[weekday]
        }
        TextDraw(ui.t, grid.x + column * 3, grid.y + 1, label, ui.theme.muted, max(grid.width - column * 3, 0))
    }

    date: Date = CalendarFirstShown(cursor, options.sunday_first)
    for row in 0 ..< 6 {
        y: int = grid.y + 2 + row
        for column in 0 ..< 7 {
            current: Date = date
            date = DateAddDays(date, 1)
            x: int = grid.x + column * 3
            if y >= grid.y + grid.height || x + 2 > grid.x + grid.width {
                continue
            }
            style: tui.Style = ui.theme.text
            if current.month != cursor.month {
                style = ui.theme.muted
            }
            if current == today {
                style = StylePatch(StylePatch(style, ui.theme.accent), {attrs = {.BOLD}})
            }
            switch {
            case has_focus && current == cursor:
                style = ui.theme.selected
            case current == state.selected:
                style = ui.theme.selected_unfocused
            }
            if lit && hover_y == row + 2 && hover_x / 3 == column {
                style = StylePatch(style, ui.theme.hover)
            }
            digits: [2]u8 = {' ', ' '}
            if current.day < 10 {
                digits[1] = u8('0' + current.day)
            } else {
                digits = {u8('0' + current.day / 10), u8('0' + current.day % 10)}
            }
            TextDraw(ui.t, x, y, string(digits[:]), style)
            if current.month == cursor.month {
                UiAccess(ui, {role = .LIST_ITEM, name = CALENDAR_DAY_NAMES[current.day], rect = {x, y, 2, 1}, selected = current == state.selected, focused = has_focus && current == cursor})
            }
            if x + 3 <= grid.x + grid.width {
                for marked in options.marked {
                    if marked == current {
                        tui.TuiPut(ui.t, x + 2, y, '•', ui.theme.warning)
                        break
                    }
                }
            }
        }
    }
}

@(test)
DateTest :: proc(t: ^testing.T) {
    // leap years: every fourth, not every hundredth, but every four hundredth
    testing.expect(t, DateLeapYear(2024))
    testing.expect(t, !DateLeapYear(2023))
    testing.expect(t, !DateLeapYear(1900))
    testing.expect(t, DateLeapYear(2000))
    testing.expect_value(t, DateDaysInMonth(2024, 2), 29)
    testing.expect_value(t, DateDaysInMonth(2023, 2), 28)
    testing.expect_value(t, DateDaysInMonth(2026, 12), 31)
    testing.expect_value(t, DateDaysInMonth(2026, 4), 30)
    testing.expect_value(t, DateDaysInMonth(2026, 13), 0)
    testing.expect(t, DateValid({2024, 2, 29}))
    testing.expect(t, !DateValid({2023, 2, 29}))
    testing.expect(t, !DateValid({}))

    // months: the day is kept or cut to the last of the month; years roll over both ways
    testing.expect_value(t, DateAddMonths({2024, 1, 31}, 1), Date{2024, 2, 29})
    testing.expect_value(t, DateAddMonths({2023, 1, 31}, 1), Date{2023, 2, 28})
    testing.expect_value(t, DateAddMonths({2024, 2, 29}, 12), Date{2025, 2, 28})
    testing.expect_value(t, DateAddMonths({2026, 1, 15}, -1), Date{2025, 12, 15})
    testing.expect_value(t, DateAddMonths({2026, 1, 15}, -13), Date{2024, 12, 15})
    testing.expect_value(t, DateAddMonths({2026, 12, 15}, 1), Date{2027, 1, 15})
    testing.expect_value(t, DateAddMonths({2026, 12, 15}, 25), Date{2029, 1, 15})
    testing.expect_value(t, DateAddMonths({1, 1, 15}, -1), Date{1, 1, 15})              // before year 1: stays
    testing.expect_value(t, DateAddMonths({9999, 12, 31}, 1), Date{9999, 12, 31})
    testing.expect_value(t, DateAddMonths({}, 3), Date{})

    // days
    testing.expect_value(t, DateAddDays({2026, 12, 31}, 1), Date{2027, 1, 1})
    testing.expect_value(t, DateAddDays({2024, 2, 28}, 1), Date{2024, 2, 29})
    testing.expect_value(t, DateAddDays({2023, 2, 28}, 1), Date{2023, 3, 1})
    testing.expect_value(t, DateAddDays({2026, 3, 1}, -1), Date{2026, 2, 28})
    testing.expect_value(t, DateAddDays({2026, 1, 1}, -365), Date{2025, 1, 1})
    testing.expect_value(t, DateAddDays({1, 1, 1}, -1), Date{1, 1, 1})
    testing.expect_value(t, DateAddDays({9999, 12, 31}, 1), Date{9999, 12, 31})
    testing.expect_value(t, DateDiff({2026, 1, 1}, {2027, 1, 1}), 365)
    testing.expect_value(t, DateDiff({2024, 1, 1}, {2025, 1, 1}), 366)
    testing.expect_value(t, DateDiff({2026, 12, 8}, {2026, 12, 1}), -7)
    testing.expect_value(t, DateDiff({}, {2026, 12, 1}), 0)

    // weekdays: Sunday is 0
    testing.expect_value(t, DateWeekday({2026, 12, 8}), datetime.Weekday.Tuesday)
    testing.expect_value(t, DateWeekday({2000, 1, 1}), datetime.Weekday.Saturday)
    testing.expect_value(t, DateWeekday({2024, 2, 29}), datetime.Weekday.Thursday)

    // text
    buffer: [10]u8
    testing.expect_value(t, DateString(buffer[:], {2026, 12, 8}), "2026-12-08")
    testing.expect_value(t, DateString(buffer[:], {45, 1, 31}), "0045-01-31")
    testing.expect_value(t, DateString(buffer[:], {}), "")
    testing.expect_value(t, DateString(buffer[:9], {2026, 12, 8}), "")

    // the clock: a real day, and the local time zone is within a day of UTC
    today: Date = DateToday()
    testing.expect(t, DateValid(today))
    testing.expect(t, today.year >= 2025)
    offset: time.Duration = DateLocalOffset(time.now())
    testing.expect(t, offset > -15 * time.Hour && offset < 15 * time.Hour)
}

@(test)
CalendarTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 14)
    defer UiRigDestroy(rig)

    state: CalendarState
    options: CalendarOptions = {today = {2026, 12, 8}}
    area: tui.Rect = {1, 1, 21, 8}
    frame :: proc(rig: ^UiRig, area: tui.Rect, state: ^CalendarState, options: CalendarOptions) -> bool {
        UiRigBegin(rig)
        changed: bool = Calendar(&rig.ui, area, state, options)
        UiRigEnd(rig)
        return changed
    }

    // the month of today, weeks from Monday, the first row starts in November
    frame(rig, area, &state, options)
    testing.expect_value(t, UiRigRow(rig, 1), " ‹   December 2026   ›")
    testing.expect_value(t, UiRigRow(rig, 2), " Mo Tu We Th Fr Sa Su")
    testing.expect_value(t, UiRigRow(rig, 3), " 30  1  2  3  4  5  6")
    testing.expect_value(t, UiRigRow(rig, 4), "  7  8  9 10 11 12 13")
    testing.expect_value(t, UiRigRow(rig, 7), " 28 29 30 31  1  2  3")
    testing.expect_value(t, UiRigRow(rig, 8), "  4  5  6  7  8  9 10")
    testing.expect_value(t, UiRigRow(rig, 9), "")
    testing.expect_value(t, state.cursor, Date{2026, 12, 8})
    testing.expect_value(t, UiRigCell(rig, 2, 3).style.fg, tui.COLOR_GRAY)       // the 30th of November is outside the month
    testing.expect(t, .BOLD in UiRigCell(rig, 4, 4).style.attrs)                 // today
    testing.expect_value(t, UiRigCell(rig, 4, 4).style.fg, tui.COLOR_CYAN)

    // sunday first, names of the user
    names: [7]string
    names[0] = "L"
    frame(rig, area, &state, {today = {2026, 12, 8}, sunday_first = true, weekdays = names, months = {11 = "Dec"}})
    testing.expect_value(t, UiRigRow(rig, 1), " ‹     Dec 2026      ›")
    testing.expect_value(t, UiRigRow(rig, 2), " Su L  Tu We Th Fr Sa")
    testing.expect_value(t, UiRigRow(rig, 3), " 29 30  1  2  3  4  5")

    // keys move the cursor when focused; PageDown changes the month and keeps the day
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .DOWN)
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 12, 16})
    testing.expect_value(t, UiRigCell(rig, 7, 5).style.bg, tui.COLOR_CYAN)       // the cursor
    UiRigType(rig, "hk")
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 12, 8})
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2027, 1, 8})
    testing.expect_value(t, UiRigRow(rig, 1), " ‹   January 2027    ›")
    UiRigKey(rig, .PAGE_UP, modifiers = {.SHIFT})
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 1, 8})
    UiRigKey(rig, .END)
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 1, 31})
    UiRigKey(rig, .HOME)
    UiRigType(rig, "t")
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 12, 8})

    // Enter chooses; the chosen day shows quietly when the cursor is elsewhere
    UiRigKey(rig, .ENTER)
    testing.expect(t, frame(rig, area, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 8})
    UiRigKey(rig, .RIGHT)
    frame(rig, area, &state, options)
    testing.expect_value(t, UiRigCell(rig, 4, 4).style.bg, tui.COLOR_GRAY)
    testing.expect(t, !frame(rig, area, &state, options))

    // clicks: a day chooses it, the arrows and the wheel change the month, a click outside is not ours
    UiRigMouse(rig, .PRESS, 8, 5)
    UiRigMouse(rig, .RELEASE, 8, 5)
    testing.expect(t, frame(rig, area, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 16})
    testing.expect(t, rig.ui.active == nil)

    // a press, a drag over the days: the cursor follows and nothing is chosen until the release; a release off the days chooses nothing
    UiRigMouse(rig, .PRESS, 2, 4)
    UiRigMouse(rig, .DRAG, 11, 6)
    testing.expect(t, !frame(rig, area, &state, options))
    testing.expect_value(t, state.cursor, Date{2026, 12, 24})
    testing.expect(t, rig.ui.active == &state)
    UiRigMouse(rig, .DRAG, 17, 6)
    UiRigMouse(rig, .RELEASE, 17, 6)
    testing.expect(t, frame(rig, area, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 26})
    UiRigMouse(rig, .PRESS, 2, 4)
    UiRigMouse(rig, .DRAG, 30, 12)
    UiRigMouse(rig, .RELEASE, 30, 12)
    testing.expect(t, !frame(rig, area, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 26})
    testing.expect_value(t, state.cursor, Date{2026, 12, 7})
    testing.expect(t, rig.ui.active == nil)
    state.cursor = {2026, 12, 16}
    UiRigMouse(rig, .PRESS, 1, 1)
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 11, 16})
    UiRigMouse(rig, .PRESS, 21, 1)
    UiRigMouse(rig, .WHEEL_DOWN, 5, 5)
    frame(rig, area, &state, options)
    testing.expect_value(t, state.cursor, Date{2027, 1, 16})
    UiRigMouse(rig, .PRESS, 30, 10)
    testing.expect(t, !frame(rig, area, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 26})

    // marked days get a dot after the number
    state.cursor = {2026, 12, 16}
    frame(rig, area, &state, {today = {2026, 12, 8}, marked = {{2026, 12, 8}, {2026, 12, 20}}})
    testing.expect_value(t, UiRigCell(rig, 6, 4).character, '•')
    testing.expect_value(t, UiRigCell(rig, 21, 5).character, '•')
    testing.expect_value(t, UiRigCell(rig, 6, 5).character, ' ')

    // a narrow area cuts the grid; no room draws nothing
    state = {}
    frame(rig, {0, 0, 8, 3}, &state, options)
    testing.expect_value(t, UiRigRow(rig, 1), "Mo Tu We")
    testing.expect(t, !frame(rig, {0, 0, 0, 3}, &state, options))
    testing.expect(t, !frame(rig, {0, 0, 21, 0}, &state, options))
    // February of a leap year shows its 29th
    state = {cursor = {2024, 2, 10}}
    frame(rig, {0, 0, 21, 8}, &state, options)
    testing.expect_value(t, UiRigRow(rig, 6), "26 27 28 29  1  2  3")
}

@(test)
DatePickerTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 16)
    defer UiRigDestroy(rig)

    state: CalendarState
    options: CalendarOptions = {today = {2026, 12, 8}, placeholder = "[i]pick a day[/]"}
    field: tui.Rect = {2, 1, 14, 1}
    frame :: proc(rig: ^UiRig, field: tui.Rect, state: ^CalendarState, options: CalendarOptions) -> bool {
        UiRigBegin(rig)
        tui.TuiText(&rig.screen, 0, 3, "text below the field", {})
        changed: bool = DatePicker(&rig.ui, field, state, options)
        UiRigEnd(rig)
        return changed
    }

    frame(rig, field, &state, options)
    testing.expect_value(t, UiRigRow(rig, 1), "   pick a day ▾")
    testing.expect(t, .ITALIC in UiRigCell(rig, 4, 1).style.attrs)

    // a click opens the calendar over the text below
    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, field, &state, options)
    testing.expect(t, state.open)
    testing.expect_value(t, state.cursor, Date{2026, 12, 8})
    testing.expect_value(t, UiRigRow(rig, 2), "  ╭─────────────────────╮")
    testing.expect_value(t, UiRigRow(rig, 3), "te│‹   December 2026   ›│")
    testing.expect_value(t, UiRigRow(rig, 6), "  │ 7  8  9 10 11 12 13 │")

    // keys go to the calendar; Enter chooses and closes
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .RIGHT)
    frame(rig, field, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 12, 16})
    UiRigKey(rig, .ENTER)
    testing.expect(t, frame(rig, field, &state, options))
    testing.expect(t, !state.open)
    testing.expect_value(t, state.selected, Date{2026, 12, 16})
    testing.expect_value(t, UiRigRow(rig, 1), "   2026-12-16 ▾")
    testing.expect_value(t, UiRigRow(rig, 3), "text below the field")

    // Esc closes without a choice; the picker opens on the chosen day; a click on a day chooses it
    UiRigKey(rig, .ENTER)
    frame(rig, field, &state, options)
    testing.expect_value(t, state.cursor, Date{2026, 12, 16})
    UiRigKey(rig, .ESCAPE)
    testing.expect(t, !frame(rig, field, &state, options))
    testing.expect(t, !state.open)
    UiRigKey(rig, .CHARACTER, ' ')
    frame(rig, field, &state, options)
    testing.expect(t, state.open)
    UiRigMouse(rig, .PRESS, 6, 5)
    UiRigMouse(rig, .RELEASE, 6, 5)
    testing.expect(t, frame(rig, field, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 1})
    testing.expect(t, !state.open)

    // in the popup a drag over the days moves the cursor, the release chooses; the release of the click that opened it chooses nothing
    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, field, &state, options)
    UiRigMouse(rig, .RELEASE, 6, 5)
    frame(rig, field, &state, options)
    testing.expect(t, state.open)
    UiRigMouse(rig, .PRESS, 6, 6)
    UiRigMouse(rig, .DRAG, 9, 7)
    testing.expect(t, !frame(rig, field, &state, options))
    testing.expect_value(t, state.cursor, Date{2026, 12, 16})
    UiRigMouse(rig, .RELEASE, 12, 7)
    testing.expect(t, frame(rig, field, &state, options))
    testing.expect_value(t, state.selected, Date{2026, 12, 17})
    testing.expect(t, !state.open)

    // a click outside closes it and is not used by anything else
    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, field, &state, options)
    UiRigMouse(rig, .PRESS, 35, 14)
    UiRigBegin(rig)
    DatePicker(&rig.ui, field, &state, options)
    it: EventIter
    _, left := UiUnhandled(&rig.ui, &it)
    testing.expect(t, !left)
    UiRigEnd(rig)
    testing.expect(t, !state.open)

    // at the bottom of the screen it opens upwards; no room closes it
    low: tui.Rect = {2, 14, 14, 1}
    state.open = true
    UiRigBegin(rig)
    DatePicker(&rig.ui, low, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, state.popup, tui.Rect{2, 4, 23, 10})
    frame(rig, {0, 0, 0, 1}, &state, options)
    testing.expect(t, !state.open)
}

@(test)
CalendarScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        calendar: CalendarState,
        picker: CalendarState,
        picker_phase: bool,                              // the plain calendar goes away, so the day names are the picker's alone
    }
    program: ^Program = new(Program)
    defer free(program)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        options: CalendarOptions = {today = {2026, 12, 8}, placeholder = "Pick a day"}
        if !program.picker_phase {
            Calendar(ui, {1, 1, 21, 8}, &program.calendar, options)
        }
        DatePicker(ui, {1, 10, 24, 1}, &program.picker, options)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 24)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .TABLE, "December") && ThingShown(c, .COMBO_BOX, "Pick a day") }, "the month and the field list themselves"),
        ClickOn(.LIST_ITEM, "15"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).calendar.selected == Date{2026, 12, 15} }, "a click on the day chose it"),
        Expect(proc(c: ^ScriptContext) -> bool { node, _ := UiAccessFind(c.ui, .LIST_ITEM, "15"); return node.selected }, "the day is listed as selected"),
        Key(.RIGHT), Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).calendar.selected == Date{2026, 12, 16} }, "arrow and Enter chose the next day"),
        Expect(proc(c: ^ScriptContext) -> bool { (cast(^Program)c.data).picker_phase = true; return true }, "next phase"),
        ClickOn(.COMBO_BOX, "Pick a day"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { node, ok := UiAccessFind(c.ui, .COMBO_BOX, ""); return ok && node.open }, "the field opened its calendar"),
        ClickOn(.LIST_ITEM, "20"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).picker.selected == Date{2026, 12, 20} }, "the picker chose the day"),
        Expect(proc(c: ^ScriptContext) -> bool { node, _ := UiAccessFind(c.ui, .COMBO_BOX, ""); return !node.open && node.text == "2026-12-20" }, "the field closed and shows the date"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
