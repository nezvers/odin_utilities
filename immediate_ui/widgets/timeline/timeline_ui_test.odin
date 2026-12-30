#+build !js

package ui_timeline

import "core:testing"
import th "../../harness"
import ui "../.."

@(private = "file")
timelineFrame :: proc(harness: ^th.Harness, timeline: ^Timeline, view: ^TimelineView, input: ui.Input) -> bool {
    th.frame(harness, input)
    changed := UiTimeline(&harness.ctx, "T", timeline, view, {ui.Fixed(400), ui.Fixed(200)})
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(private = "file")
timelineDrag :: proc(harness: ^th.Harness, timeline: ^Timeline, view: ^TimelineView, from: ui.Vec2, to: ui.Vec2, modifiers: ui.Modifiers = {}) {
    start: ui.Input = th.pointerAt(from)
    start.modifiers = modifiers
    timelineFrame(harness, timeline, view, start)
    press: ui.Input = th.pointerAt(from, true, true)
    press.modifiers = modifiers
    timelineFrame(harness, timeline, view, press)
    for i in 1 ..= 8 {
        step: ui.Input = th.pointerAt(from + (to - from) * (f32(i) / 8), true)
        step.modifiers = modifiers
        timelineFrame(harness, timeline, view, step)
    }
    timelineFrame(harness, timeline, view, th.pointerAt(to, false, false, true))
}

@(private = "file")
timelineClick :: proc(harness: ^th.Harness, timeline: ^Timeline, view: ^TimelineView, at: ui.Vec2, modifiers: ui.Modifiers) {
    move: ui.Input = th.pointerAt(at)
    move.modifiers = modifiers
    timelineFrame(harness, timeline, view, move)
    press: ui.Input = th.pointerAt(at, true, true)
    press.modifiers = modifiers
    timelineFrame(harness, timeline, view, press)
    release: ui.Input = th.pointerAt(at, false, false, true)
    release.modifiers = modifiers
    timelineFrame(harness, timeline, view, release)
}

@(private = "file")
timelineDrain :: proc(timeline: ^Timeline) {
    for {
        _, has := TimelinePollEvent(timeline)
        if !has { break }
    }
}

@(private = "file")
timelineSetup :: proc(harness: ^th.Harness) -> (timeline: ^Timeline, view: ^TimelineView, first: TrackHandle, second: TrackHandle, clip: ClipHandle) {
    th.harnessInit(harness)
    timeline = new(Timeline)
    TimelineInit(timeline)
    view = new(TimelineView)
    view.zoom = 100
    view.snap = 0.5
    first, _ = TimelineTrackAdd(timeline, "one")
    second, _ = TimelineTrackAdd(timeline, "two")
    clip, _ = TimelineClipAdd(timeline, first, 1, 2, "clip")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrain(timeline)
    return
}

@(test)
test_a_clip_is_dragged_to_another_start_and_another_track_with_the_pointer :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineDrag(harness, timeline, view, {200, 40}, {300, 88})
    moved: ^TimelineClip = TimelineClipGet(timeline, clip)
    testing.expect_value(t, moved.start, 2)
    testing.expect_value(t, moved.track, second)
    testing.expect(t, moved.selected, "a press selects it")
    changed_track: bool
    for {
        event, has := TimelinePollEvent(timeline)
        if !has { break }
        testing.expect_value(t, event.kind, TimelineEventKind.CLIP_MOVED)
        if event.previous_track == first && event.track == second { changed_track = true }
    }
    testing.expect(t, changed_track, "one of the moves went from the first track to the second")
    timelineDrag(harness, timeline, view, {300, 88}, {-300, 88})
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 0)
}

@(test)
test_the_edges_of_a_clip_resize_it_and_the_playhead_follows_the_ruler :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineDrag(harness, timeline, view, {297, 40}, {397, 40})
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, 3)
    event, _ := TimelinePollEvent(timeline)
    testing.expect_value(t, event.kind, TimelineEventKind.CLIP_RESIZED)
    timelineDrag(harness, timeline, view, {103, 40}, {153, 40})
    resized: ^TimelineClip = TimelineClipGet(timeline, clip)
    testing.expect(t, resized.start == 1.5 && resized.start + resized.length == 4)
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {250, 10}, {350, 10})
    testing.expect_value(t, view.playhead, 3.5)
    seen_playhead: bool
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .PLAYHEAD { seen_playhead = true }
    }
    testing.expect(t, seen_playhead)
}

@(test)
test_a_locked_clip_is_selected_and_copied_but_the_pointer_and_the_keys_leave_it :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipGet(timeline, clip).locked = true
    unmoved :: proc(t: ^testing.T, timeline: ^Timeline, clip: ClipHandle, track: TrackHandle, what: string) {
        held: ^TimelineClip = TimelineClipGet(timeline, clip)
        testing.expectf(t, held != nil && held.start == 1 && held.length == 2 && held.track == track && !held.muted && held.gain_db == 0, "%s changed the locked clip", what)
    }
    timelineDrag(harness, timeline, view, {200, 40}, {300, 88})
    unmoved(t, timeline, clip, first, "a drag of the body")
    testing.expect(t, TimelineClipGet(timeline, clip).selected, "a press still selects it")
    timelineDrag(harness, timeline, view, {297, 40}, {397, 40})
    unmoved(t, timeline, clip, first, "a drag of the right edge")
    timelineDrag(harness, timeline, view, {103, 40}, {153, 40})
    unmoved(t, timeline, clip, first, "a drag of the left edge")
    timelineDrag(harness, timeline, view, {200, 40}, {300, 40}, {.SHIFT})
    unmoved(t, timeline, clip, first, "a Shift drag")
    testing.expect_value(t, TimelineTrackGet(timeline, first).clip_count, 1)
    TimelineClipSelect(timeline, clip)
    TimelineClipsSnapshot(timeline)
    testing.expect_value(t, TimelineClipsStretch(timeline, 0, 2), 0)
    erase: ui.Input = th.pointerAt({200, 40})
    erase.keys = {.DELETE}
    timelineFrame(harness, timeline, view, erase)
    unmoved(t, timeline, clip, first, "Delete")
    // a copy is locked too
    testing.expect_value(t, TimelineCopy(timeline), 1)
    testing.expect_value(t, TimelinePaste(timeline, 3), 1)
    copies: [4]ClipHandle
    testing.expect_value(t, TimelineTrackClips(timeline, first, copies[:]), 2)
    testing.expect(t, TimelineClipGet(timeline, copies[1]).locked)
    // an unlocked clip dragged with it goes alone
    TimelineClipGet(timeline, copies[1]).locked = false
    TimelineClipSelect(timeline, clip)
    TimelineClipSelect(timeline, copies[1])
    timelineDrag(harness, timeline, view, {350, 40}, {350, 88})
    testing.expect_value(t, TimelineClipGet(timeline, copies[1]).track != first, true)
    unmoved(t, timeline, clip, first, "a drag of another selected clip")
}

@(test)
test_the_wheel_zooms_around_the_pointer_and_an_empty_lane_pans :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    wheel: ui.Input = th.pointerAt({200, 150})
    wheel.wheel = {0, 1}
    timelineFrame(harness, timeline, view, th.pointerAt({200, 150}))
    timelineFrame(harness, timeline, view, wheel)
    zoom: f32 = TimelineViewZoom(view)
    testing.expect(t, abs(zoom - 100 * TIMELINE_ZOOM_STEP) < 0.01)
    testing.expect(t, abs(TimelineTime(view, 200) - 2) < 0.001, "the time under the pointer did not move")
    TimelineClipSelect(timeline, TimelineClipAt(timeline, timeline.order[0], 1.5))
    timelineDrag(harness, timeline, view, {350, 150}, {250, 150})
    testing.expect(t, view.origin > 0.5)
    testing.expect_value(t, TimelineSelectedCount(timeline), 0)
}

@(test)
test_the_rules_the_lock_shift_and_delete_decide_what_the_pointer_may_do :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timeline.rules.can_place = TimelineRuleNoOverlap
    other, _ := TimelineClipAdd(timeline, first, 3, 2, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {200, 40}, {350, 40})
    testing.expect(t, TimelineClipGet(timeline, clip).start + TimelineClipGet(timeline, clip).length <= 3, "it did not overlap")
    TimelineTrackGet(timeline, second).flags += {.LOCKED}
    TimelineClipPlace(timeline, other, second, 3, 2)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    before: f64 = TimelineClipGet(timeline, other).start
    timelineDrag(harness, timeline, view, {390, 88}, {500, 88})
    testing.expect_value(t, TimelineClipGet(timeline, other).start, before)
    TimelineTrackGet(timeline, second).flags -= {.LOCKED}
    TimelineSelectClear(timeline)
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect_value(t, TimelineSelectedCount(timeline), 1)
    timelineClick(harness, timeline, view, {390, 88}, {.SHIFT})
    testing.expect_value(t, TimelineSelectedCount(timeline), 2)
    timelineClick(harness, timeline, view, {390, 88}, {.SHIFT})
    testing.expect_value(t, TimelineSelectedCount(timeline), 1)
    deleting: ui.Input = th.pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    timelineDrain(timeline)
    changed: bool = timelineFrame(harness, timeline, view, deleting)
    testing.expect(t, changed, "the widget says that the person changed something")
    testing.expect_value(t, TimelineClipCount(timeline), 1)
    event, _ := TimelinePollEvent(timeline)
    testing.expect_value(t, event.kind, TimelineEventKind.CLIP_REMOVED)
}

@(test)
test_a_double_click_on_an_empty_lane_is_told_to_the_program :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, second, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    at: ui.Vec2 = {230, 100}
    timelineFrame(harness, timeline, view, th.pointerAt(at))
    timelineFrame(harness, timeline, view, th.pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, th.pointerAt(at, false, false, true))
    timelineFrame(harness, timeline, view, th.pointerAt(at, true, true))
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has)
    testing.expect_value(t, event.kind, TimelineEventKind.EMPTY_DOUBLE_CLICK)
    testing.expect_value(t, event.track, second)
    testing.expect_value(t, event.time, 2.5)
}

@(test)
test_the_ruler_step_is_one_two_or_five_times_a_power_of_ten :: proc(t: ^testing.T) {
    testing.expect_value(t, TimelineRulerStep(100), 1)
    testing.expect_value(t, TimelineRulerStep(10), 10)
    testing.expect_value(t, TimelineRulerStep(30), 5)
    testing.expect_value(t, TimelineRulerStep(1000), 0.1)
    testing.expect_value(t, TimelineRulerStep(0.5), 200)
}

@(test)
test_a_box_selects_the_clips_it_touches_by_the_tool_or_by_ctrl_and_shift_keeps_the_others :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    other, _ := TimelineClipAdd(timeline, second, 1, 1, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    _ = first
    // Ctrl and a drag over an empty place (x 50, left of the clips): a box over both clips
    timelineDrag(harness, timeline, view, {50, 30}, {150, 100}, {.CTRL})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && TimelineClipGet(timeline, other).selected)
    testing.expect_value(t, view.gesture, TimelineGesture.NONE)
    // a smaller box: only the first one (the selection is replaced)
    timelineDrag(harness, timeline, view, {50, 30}, {120, 60}, {.CTRL})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && !TimelineClipGet(timeline, other).selected)
    // Shift adds to what is selected
    timelineDrag(harness, timeline, view, {50, 80}, {120, 110}, {.CTRL, .SHIFT})
    testing.expect(t, TimelineClipGet(timeline, clip).selected && TimelineClipGet(timeline, other).selected)
    // the tool does the same without Ctrl, and a box on nothing clears the selection
    view.tool = .BOX
    timelineDrag(harness, timeline, view, {20, 150}, {60, 190})
    testing.expect_value(t, TimelineSelectedCount(timeline), 0)
    // the clips that were moved by the box are not moved: the press on a clip is a move, not a box
    timelineDrag(harness, timeline, view, {200, 40}, {200, 40})
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 1)
}

@(test)
test_a_loop_range_is_made_with_shift_on_the_ruler_and_its_edges_are_dragged :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    testing.expect(t, !view.loop_enabled)
    timelineDrag(harness, timeline, view, {150, 10}, {350, 10}, {.SHIFT})
    testing.expect(t, view.loop_enabled && view.loop_start == 1.5 && view.loop_end == 3.5)
    event: TimelineEvent
    count: int
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .LOOP_CHANGED {
            event = e
            count += 1
        }
    }
    testing.expect(t, count > 0 && event.start == 1.5 && event.length == 2, "the program is told the range")
    testing.expect_value(t, view.playhead, 0)                           // a Shift drag is a loop, not a playhead
    // a press on the ruler away from the edges is the playhead again
    timelineDrag(harness, timeline, view, {250, 10}, {250, 10})
    testing.expect_value(t, view.playhead, 2.5)
    testing.expect(t, view.loop_start == 1.5 && view.loop_end == 3.5)
    // the left edge (x 150) to x 50, the right edge (x 350) to x 450
    timelineDrag(harness, timeline, view, {152, 10}, {52, 10})
    testing.expect_value(t, view.loop_start, 0.5)
    timelineDrag(harness, timeline, view, {348, 10}, {448, 10})
    testing.expect_value(t, view.loop_end, 4.5)
    // the left edge cannot go past the right one: the least length is kept
    timelineDrag(harness, timeline, view, {52, 10}, {390, 10})
    testing.expect(t, view.loop_start < view.loop_end && view.loop_end == 4.5)
}

@(private = "file", thread_local)
drawn_loop: RulerDraw
@(private = "file", thread_local)
drawn_box: BoxDraw
@(private = "file", thread_local)
boxes_drawn: int

@(test)
test_the_style_gets_the_loop_range_and_the_box_to_draw :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    harness.style.procs[.TIMELINE] = proc(ctx: ^ui.Context, info: ^ui.DrawInfo) { TimelineDraw(ctx, info) }
    TimelineStyleOf(&harness.style).draw_ruler = proc(ctx: ^ui.Context, ruler: ^RulerDraw) { drawn_loop = ruler^ }
    TimelineStyleOf(&harness.style).draw_box = proc(ctx: ^ui.Context, box: ^BoxDraw) {
        drawn_box = box^
        boxes_drawn += 1
    }
    view.loop_start, view.loop_end, view.loop_enabled = 1, 3, true
    timelineFrame(harness, timeline, view, th.pointerAt({-10, -10}))
    testing.expect(t, drawn_loop.loop_enabled && drawn_loop.loop_x == 100 && drawn_loop.loop_end_x == 300)
    // while a box is dragged it is drawn: from the press to the pointer
    boxes_drawn = 0
    timelineFrame(harness, timeline, view, th.pointerAt({50, 30}))
    press: ui.Input = th.pointerAt({50, 30}, true, true)
    press.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, press)
    move: ui.Input = th.pointerAt({150, 100}, true)
    move.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, move)
    timelineFrame(harness, timeline, view, move)
    testing.expect(t, boxes_drawn > 0)
    testing.expect(t, abs(drawn_box.rect.x - 50) < 0.5 && abs(drawn_box.rect.y - 30) < 0.5 && abs(drawn_box.rect.z - 100) < 0.5 && abs(drawn_box.rect.w - 70) < 0.5)
}

@(test)
test_a_marker_is_dragged_on_the_ruler_and_removed_with_delete_and_the_ruler_has_a_double_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, _ := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    marker, _ := TimelineMarkerAdd(timeline, 2, "Drop")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrain(timeline)
    // the flag is at x 200 and to the right, in the upper half of the ruler (24 high)
    timelineDrag(harness, timeline, view, {210, 5}, {310, 5})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 3)
    testing.expect(t, TimelineMarkerGet(timeline, marker).selected)
    testing.expect_value(t, view.playhead, 0)                            // the press was for the marker
    moved: int
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .MARKER_MOVED { moved += 1 }
    }
    testing.expect(t, moved > 0)
    // the lower half of the ruler is the playhead, and a double click there is told
    timelineDrag(harness, timeline, view, {150, 18}, {150, 18})
    testing.expect_value(t, view.playhead, 1.5)
    timelineDrain(timeline)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineFrame(harness, timeline, view, th.pointerAt({390, 18}))
    timelineFrame(harness, timeline, view, th.pointerAt({390, 18}, true, true))
    timelineFrame(harness, timeline, view, th.pointerAt({390, 18}, false, false, true))
    timelineFrame(harness, timeline, view, th.pointerAt({390, 18}, true, true))
    double: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .RULER_DOUBLE_CLICK { double = e }
    }
    testing.expect_value(t, double.kind, TimelineEventKind.RULER_DOUBLE_CLICK)
    testing.expect_value(t, double.time, 4)                               // x 390 is 3.9: rounded to the grid
    // delete removes the selected marker
    TimelineSelectClear(timeline)
    TimelineMarkerGet(timeline, marker).selected = true
    timelineDrain(timeline)
    deleting: ui.Input = th.pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    testing.expect(t, timelineFrame(harness, timeline, view, deleting))
    testing.expect_value(t, TimelineMarkerCount(timeline), 0)
}

@(test)
test_with_snap_to_edges_clips_markers_and_the_playhead_snap_to_each_other :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    view.snap = 0                                                        // no grid: only the edges
    other, _ := TimelineClipAdd(timeline, second, 3.2, 0.7, "other")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    // "other" (x 320 .. 390 in the second lane) is dragged 14 pixels to the left: 3.06, 6 pixels from the end of the first clip (3)
    timelineDrag(harness, timeline, view, {350, 90}, {336, 90})
    testing.expect(t, abs(TimelineClipGet(timeline, other).start - 3.06) < 0.001, "without it the clip is where the pointer put it")
    view.snap_to_edges = true
    TimelineClipPlace(timeline, other, second, 3.2, 0.7)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {350, 90}, {336, 90})
    testing.expect_value(t, TimelineClipGet(timeline, other).start, 3)    // it snapped to the end of the first one
    // the end of a clip snaps too: its end (start + 0.7) 4 pixels from the start of the first clip (1)
    TimelineClipPlace(timeline, other, second, 3.2, 0.7)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {350, 90}, {64, 90})
    testing.expect(t, abs(TimelineClipGet(timeline, other).start + TimelineClipGet(timeline, other).length - 1) < 0.001, "its end is at the start of the other clip")
    // a marker: the playhead pressed 4 pixels from it goes to it
    marker, _ := TimelineMarkerAdd(timeline, 3.5, "m")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {354, 18}, {354, 18})
    testing.expect_value(t, view.playhead, 3.5)
    testing.expect(t, TimelineMarkerGet(timeline, marker) != nil && clip != {})
    // a long way from every edge: no snapping
    timelineDrag(harness, timeline, view, {380, 18}, {380, 18})
    testing.expect_value(t, view.playhead, 3.8)
}

@(private = "file")
timelineActions :: proc(harness: ^th.Harness, timeline: ^Timeline, view: ^TimelineView, at: ui.Vec2, actions: ui.Actions) {
    input: ui.Input = th.pointerAt(at)
    input.actions = actions
    timelineFrame(harness, timeline, view, input)
}

@(test)
test_a_timeline_that_has_the_focus_copies_cuts_pastes_and_selects_all_with_the_actions :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // a click on the clip gives the timeline the focus and selects the clip
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect(t, TimelineClipGet(timeline, clip).selected)
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    testing.expect_value(t, timeline.copy_count, 1)
    // paste at the playhead (2 after the snap) on the lane under the pointer: the second one
    view.playhead = 2.2
    timelineActions(harness, timeline, view, {300, 100}, {.PASTE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    pasted: ClipHandle = TimelineClipAt(timeline, second, 2)
    testing.expect(t, pasted != {} && TimelineClipGet(timeline, pasted).selected && TimelineClipGet(timeline, pasted).length == 2)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected)
    // with the pointer outside of the lanes the copy goes where it was
    timelineActions(harness, timeline, view, {390, 10}, {.PASTE})
    newest: ClipHandle = TimelineClipAt(timeline, first, 2.5)
    testing.expect(t, newest != clip && TimelineClipGet(timeline, newest).start == 2 && TimelineClipGet(timeline, newest).selected)
    // cut: the selected clips (the newest) are gone and in the copy, the others stay
    timelineActions(harness, timeline, view, {300, 100}, {.CUT})
    testing.expect(t, TimelineClipGet(timeline, newest) == nil && TimelineClipGet(timeline, pasted) != nil)
    testing.expect_value(t, timeline.copy_count, 1)
    // select all
    timelineActions(harness, timeline, view, {300, 100}, {.SELECT_ALL})
    testing.expect_value(t, TimelineSelectedCount(timeline), TimelineClipCount(timeline))
    testing.expect(t, TimelineSelectedCount(timeline) >= 1)
}

@(test)
test_ctrl_and_the_wheel_make_the_tracks_taller_around_the_pointer :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, second, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipAdd(timeline, second, 1, 1, "low")
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    _ = first
    testing.expect_value(t, TimelineViewTrackZoom(view), 1)
    wheel: ui.Input = th.pointerAt({200, 60})
    wheel.wheel = {0, 2}
    wheel.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, th.pointerAt({200, 60}))
    timelineFrame(harness, timeline, view, wheel)
    zoom: f32 = TimelineViewTrackZoom(view)
    testing.expect(t, abs(zoom - TIMELINE_ZOOM_STEP * TIMELINE_ZOOM_STEP) < 0.001, "two notches")
    testing.expect_value(t, TimelineViewZoom(view), 100)                  // the time zoom did not change
    // the rows are taller: a clip is as high as the track (48 times the zoom) less its margins
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = zoom
    rect: ui.Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    testing.expect(t, abs(rect.w - (48 * zoom - 4)) < 0.01)
    // and the pointer finds the track by the taller rows: what was the second lane (y 72 .. 120) is lower now
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    lane_two: f32 = 24 + 48 * zoom
    timelineDrag(harness, timeline, view, {150, lane_two + 10}, {150, lane_two + 10})
    testing.expect(t, TimelineClipGet(timeline, TimelineClipAt(timeline, second, 1.5)).selected, "a click at the new place of the second lane is on the clip that is there")
    // never beyond the limits
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, wheel) }
    testing.expect_value(t, TimelineViewTrackZoom(view), TIMELINE_TRACK_ZOOM_MAX)
    down: ui.Input = th.pointerAt({200, 60})
    down.wheel = {0, -40}
    down.modifiers = {.CTRL}
    timelineFrame(harness, timeline, view, down)
    testing.expect_value(t, TimelineViewTrackZoom(view), TIMELINE_TRACK_ZOOM_MIN)
}

@(test)
test_duplicate_puts_a_copy_of_the_selected_clips_right_after_them :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineClick(harness, timeline, view, {200, 40}, {})
    testing.expect(t, TimelineClipGet(timeline, clip).selected)
    timelineDrain(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    copy: ClipHandle = TimelineClipAt(timeline, first, 3.5)
    testing.expect(t, copy != clip && copy != {})
    testing.expect(t, TimelineClipGet(timeline, copy).start == 3 && TimelineClipGet(timeline, copy).length == 2 && TimelineClipGet(timeline, copy).selected)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected, "the copy is the selection now")
    added: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .CLIP_ADDED { added = e }
    }
    testing.expect_value(t, added.copied_from, clip)
    // again: after the copy
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 3)
    testing.expect(t, TimelineClipAt(timeline, first, 5.5) != {})
    // nothing selected: nothing happens
    TimelineSelectClear(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 3)
}

@(private = "file")
automationSetup :: proc(harness: ^th.Harness) -> (timeline: ^Timeline, view: ^TimelineView, lane: TrackHandle, first: PointHandle, second: PointHandle) {
    th.harnessInit(harness)
    timeline = new(Timeline)
    TimelineInit(timeline)
    view = new(TimelineView)
    view.zoom = 100
    view.snap = 0.5
    lane, _ = TimelineAutomationAdd(timeline, "Cutoff", 0, 100)
    first, _ = TimelinePointAdd(timeline, lane, 1, 50)
    second, _ = TimelinePointAdd(timeline, lane, 3, 100)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrain(timeline)
    return
}

@(test)
test_a_point_of_an_automation_lane_is_dragged_in_time_and_value_and_a_double_click_adds_one :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // the lane is at y 24 .. 72, its values from y 29 (100) down to y 67 (0): the first point (time 1, value 50) is at (100, 48)
    timelineDrag(harness, timeline, view, {100, 48}, {200, 38})
    moved: ^TimelinePoint = TimelinePointGet(timeline, first)
    testing.expect_value(t, moved.time, 2)
    testing.expect(t, abs(moved.value - (50 + 100 * 10.0 / 38)) < 0.5, "ten pixels up in a lane of 38 pixels of values is 10 / 38 of the range more")
    testing.expect(t, moved.selected)
    first_move: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .POINT_MOVED && first_move.kind == .NONE { first_move = e }
    }
    testing.expect(t, first_move.point == first && first_move.track == lane && first_move.previous_start == 1 && first_move.previous_value == 50, "told with where it was")
    // the other point did not move, and a value cannot leave the range
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
    timelineDrag(harness, timeline, view, {300, 29}, {300, -60})
    testing.expect_value(t, TimelinePointGet(timeline, second).value, 100)
    // a double click on the empty lane puts a point there: at the time (to the grid) and the value of the place
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    at: ui.Vec2 = {240, 60}
    timelineFrame(harness, timeline, view, th.pointerAt(at))
    timelineFrame(harness, timeline, view, th.pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, th.pointerAt(at, false, false, true))
    timelineFrame(harness, timeline, view, th.pointerAt(at, true, true))
    timelineFrame(harness, timeline, view, th.pointerAt(at, false, false, true))
    testing.expect_value(t, TimelinePointCount(timeline), 3)
    out: [8]PointHandle
    count: int = TimelineTrackPoints(timeline, lane, out[:])
    added: ^TimelinePoint
    for i in 0 ..< count {
        if out[i] != first && out[i] != second { added = TimelinePointGet(timeline, out[i]) }
    }
    testing.expect(t, added != nil && added.time == 2.5 && abs(added.value - 18.4) < 0.5 && added.selected)
}

@(test)
test_delete_removes_the_selected_points_and_a_box_selects_them :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // a box (Ctrl and a drag over the empty lane) around both points: from the left of the first one to the right of the second one
    timelineDrag(harness, timeline, view, {50, 26}, {350, 70}, {.CTRL})
    testing.expect_value(t, TimelineSelectedPoints(timeline), 2)
    // a smaller one: only the first
    timelineDrag(harness, timeline, view, {50, 26}, {150, 70}, {.CTRL})
    testing.expect(t, TimelinePointGet(timeline, first).selected && !TimelinePointGet(timeline, second).selected)
    deleting: ui.Input = th.pointerAt({-10, -10})
    deleting.keys = {.DELETE}
    testing.expect(t, timelineFrame(harness, timeline, view, deleting))
    testing.expect_value(t, TimelinePointCount(timeline), 1)
    testing.expect(t, TimelinePointGet(timeline, first) == nil && TimelinePointGet(timeline, second) != nil)
    _ = lane
}

@(test)
test_points_that_are_moved_together_keep_their_distance_and_each_lanes_own_range :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    big, _ := TimelineAutomationAdd(timeline, "Big", 0, 1000)
    other, _ := TimelinePointAdd(timeline, big, 1, 500)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    _ = lane
    TimelinePointGet(timeline, first).selected = true
    TimelinePointGet(timeline, other).selected = true
    // dragged by the first point: 100 pixels to the right and 19 pixels up (half of the height of the lane): both move a whole unit later and half of their own range up
    timelineDrag(harness, timeline, view, {100, 48}, {200, 29})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 2)
    testing.expect_value(t, TimelinePointGet(timeline, other).time, 2)
    testing.expect_value(t, TimelinePointGet(timeline, first).value, 100)
    testing.expect_value(t, TimelinePointGet(timeline, other).value, 1000)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
}

@(private = "file", thread_local)
curve_points: int
@(private = "file", thread_local)
curve_first: CurvePoint

@(test)
test_the_curve_of_a_lane_gets_the_points_in_view_and_one_on_each_side_in_order :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    harness.style.procs[.TIMELINE] = proc(ctx: ^ui.Context, info: ^ui.DrawInfo) { TimelineDraw(ctx, info) }
    TimelineStyleOf(&harness.style).draw_lane = proc(ctx: ^ui.Context, lane: ^LaneDraw) {}
    TimelineStyleOf(&harness.style).draw_curve = proc(ctx: ^ui.Context, curve: ^CurveDraw) {
        curve_points = len(curve.points)
        if len(curve.points) > 0 { curve_first = curve.points[0] }
    }
    // later points, far away on both sides: only the ones next to the view come along
    TimelinePointAdd(timeline, lane, 20, 10)
    TimelinePointAdd(timeline, lane, 30, 20)
    TimelinePointAdd(timeline, lane, 0.1, 5)
    view.origin = 1.5                                                    // the view shows the times 1.5 .. 5.5: the point at 3 is in it
    timelineFrame(harness, timeline, view, th.pointerAt({-10, -10}))
    testing.expect_value(t, curve_points, 3)                             // 1 (the one before), 3 (in view), 20 (the one after)
    testing.expect_value(t, curve_first.time, 1)
    testing.expect(t, abs(curve_first.x - (TimelineX(view, 1))) < 0.01)
    view.origin = 0
    timelineFrame(harness, timeline, view, th.pointerAt({-10, -10}))
    testing.expect_value(t, curve_points, 4)                             // 0.1, 1, 3 and the one after (20)
    testing.expect_value(t, curve_first.time, 0.1)
    _, _ = first, second
}

@(test)
test_ctrl_and_a_click_on_a_point_cycles_the_shape_of_its_curve :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.LINEAR)
    timelineClick(harness, timeline, view, {100, 48}, {.CTRL})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.SMOOTH)
    event: TimelineEvent
    for {
        e, has := TimelinePollEvent(timeline)
        if !has { break }
        if e.kind == .POINT_SHAPED { event = e }
    }
    testing.expect(t, event.point == first && event.track == lane && event.shape == .SMOOTH && event.previous_shape == .LINEAR)
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)   // the click did not move it
    testing.expect(t, TimelinePointGet(timeline, first).selected && !TimelinePointGet(timeline, second).selected)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineClick(harness, timeline, view, {100, 48}, {.CTRL})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.CURVE)
}

@(test)
test_the_handle_of_a_segment_bends_it_and_a_held_segment_has_none :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, first, _ := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    // the segment from (100, 48) to (300, 29): its handle is where half of the change is done, in the middle at (200, 38.5), and it is pulled ALONG the segment
    timelineDrag(harness, timeline, view, {200, 38}, {240, 38})
    bent: ^TimelinePoint = TimelinePointGet(timeline, first)
    along: f32 = (240.0 - 100.0) / (300.0 - 100.0)
    testing.expect_value(t, bent.shape, CurveShape.CURVE)
    testing.expect(t, abs(bent.curve - (1 - 2 * along)) < 0.03, "the handle is where half of the change is done")
    testing.expect(t, bent.curve < 0, "pulled to the right: slow first, fast at the end")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)   // the points did not move
    // the half way of the bent line is now under the pointer: at 70 percent of the time half of the change is done
    value, _ := TimelineAutomationValue(timeline, TimelinePointGet(timeline, first).track, 2.4)
    testing.expect(t, abs(value - (50 + 50 * 0.5)) < 4, "half of the change is done where the handle is")
    // pulled the other way (left): fast at the start
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {240, 38}, {160, 38})
    testing.expect(t, TimelinePointGet(timeline, first).curve > 0, "pulled to the left: fast at the start")
    // a held segment has no handle: the same drag in the middle pans instead and the shape stays
    TimelinePointShape(timeline, first, .HOLD)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {200, 38}, {200, 33})
    testing.expect_value(t, TimelinePointGet(timeline, first).shape, CurveShape.HOLD)
}

@(test)
test_alt_and_a_drag_of_the_last_selected_point_stretches_the_selection :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    // the points are at 1 and 3 (100 and 300 pixels): the right one dragged with Alt to 380 pixels, the left one stays: the span of 2 becomes 2.8
    timelineDrag(harness, timeline, view, {300, 29}, {380, 29}, {.ALT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)
    testing.expect(t, abs(TimelinePointGet(timeline, second).time - 3.8) < 0.1, "the span grew from the left end")
    _ = lane
}

@(test)
test_undo_and_redo_of_the_widget_step_back_through_finished_edits :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    history: ^TimelineHistory = new(TimelineHistory)
    states: []TimelineState = make([]TimelineState, 8)
    defer { free(timeline); free(view); free(harness); free(history); delete(states) }
    TimelineHistoryInit(history, states, timeline)
    view.history = history
    timelineClick(harness, timeline, view, {200, 40}, {})
    timelineActions(harness, timeline, view, {200, 40}, {.DUPLICATE})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
    timelineDrag(harness, timeline, view, {250, 40}, {330, 40})              // moves the copy (selected, on top)
    moved: bool = TimelineHistoryCanUndo(history)
    testing.expect(t, moved)
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipCount(timeline), 2)                  // the move is gone, the copy is not
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipCount(timeline), 1)                  // the copy is gone
    testing.expect(t, TimelineClipGet(timeline, clip) != nil && TimelineClipAt(timeline, first, 1.5) == clip)
    timelineActions(harness, timeline, view, {200, 40}, {.REDO})
    testing.expect_value(t, TimelineClipCount(timeline), 2)
}

@(test)
test_alt_keys_edit_the_selected_points_and_alt_and_the_wheel_bends_the_lane :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    before: f32 = TimelinePointGet(timeline, second).value
    timelineClick(harness, timeline, view, {100, 48}, {.SHIFT})                      // the focus, and shift toggles the first point off
    TimelinePointGet(timeline, first).selected = true
    timelineActions(harness, timeline, view, {200, 40}, {.INVERT})
    testing.expect(t, TimelinePointGet(timeline, second).value != before, "the values are upside down")
    count: int = TimelinePointCount(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.REPEAT})
    testing.expect_value(t, TimelinePointCount(timeline), count + 2)
    timelineActions(harness, timeline, view, {200, 40}, {.REVERSE})
    // the wheel with Alt over the lane
    input: ui.Input = th.pointerAt({200, 40})
    input.modifiers = {.ALT}
    input.wheel = {0, 1}
    timelineFrame(harness, timeline, view, input)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_rise, TIMELINE_BEND_STEP)
    input.modifiers = {.ALT, .SHIFT}
    timelineFrame(harness, timeline, view, input)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_fall, TIMELINE_BEND_STEP)
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_rise, TIMELINE_BEND_STEP)
}

@(test)
test_the_widget_copies_and_pastes_selected_points_and_snaps_their_values :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    timelineClick(harness, timeline, view, {100, 48}, {})                        // selects the first point and focuses the timeline
    testing.expect(t, TimelinePointGet(timeline, first).selected)
    count: int = TimelinePointCount(timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    timeline_view_playhead: f64 = 6
    view.playhead = timeline_view_playhead
    timelineActions(harness, timeline, view, {200, 40}, {.PASTE})
    testing.expect_value(t, TimelinePointCount(timeline), count + 1)
    testing.expect(t, !TimelinePointGet(timeline, first).selected && TimelineSelectedPoints(timeline) == 1)
    timelineActions(harness, timeline, view, {200, 40}, {.CUT})
    testing.expect_value(t, TimelinePointCount(timeline), count)
    // value grid: the lane runs 0 .. 100, a drag lands on a multiple of 25
    view.value_snap = 25
    TimelineSelectClear(timeline)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {300, 29}, {300, 37})
    value: f32 = TimelinePointGet(timeline, second).value
    testing.expect(t, abs(value - 25 * f32(int(value / 25 + 0.5))) < 0.001, "the value is on the grid")
    _ = lane
}

@(test)
test_the_two_handles_of_a_hermite_segment_set_the_tangents_of_its_points :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelinePointShape(timeline, first, .HERMITE)
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    // the segment is from (100, 48) to (300, 29): the handles are a third of the way along, at the height of the slope (0 now: the heights of the points)
    timelineDrag(harness, timeline, view, {167, 48}, {167, 38.5})
    testing.expect(t, abs(TimelinePointGet(timeline, first).tangent_out - 1.5) < 0.1, "the first handle set the slope that leaves the first point")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)                    // nothing moved
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {233, 29}, {233, 38.5})
    testing.expect(t, abs(TimelinePointGet(timeline, second).tangent_in - 1.5) < 0.1, "the second one the slope that arrives at the second point")
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
    // pulled far past the limit: it stops there
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {167, 38}, {167, 5})
    testing.expect_value(t, TimelinePointGet(timeline, first).tangent_out, TANGENT_LIMIT)
}

@(test)
test_the_bend_control_of_a_lane_is_dragged_and_alt_and_the_arrows_rotate_the_points :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, lane, first, second := automationSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    // the control is in the top right corner of the lane: the lane runs from y 28 (below the ruler) and is 400 wide: its left half is at x 362 .. 378, y 32 .. 48
    timelineDrag(harness, timeline, view, {370, 40}, {370, 10})
    testing.expect(t, abs(TimelineTrackGet(timeline, lane).bend_rise - 0.5) < 0.05, "up bends the rising segments: 30 pixels are half")
    testing.expect_value(t, TimelineTrackGet(timeline, lane).bend_fall, 0)
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {386, 40}, {386, 64})
    testing.expect(t, abs(TimelineTrackGet(timeline, lane).bend_fall - -0.4) < 0.05, "down on the right half bends the falling ones the other way")
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)                         // no point was grabbed
    // rotate: the points move by the snap step around the whole timeline and a step (0 .. 3.5)
    view.snap = 0.5
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    timelineClick(harness, timeline, view, {200, 150}, {})                                      // the focus (an empty place of the widget)
    TimelinePointGet(timeline, first).selected, TimelinePointGet(timeline, second).selected = true, true
    timelineActions(harness, timeline, view, {200, 150}, {.ROTATE_RIGHT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1.5)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 0)                         // 3 + 0.5 wraps around 3.5 (the end and a step)
    timelineActions(harness, timeline, view, {200, 150}, {.ROTATE_LEFT})
    testing.expect_value(t, TimelinePointGet(timeline, first).time, 1)
    testing.expect_value(t, TimelinePointGet(timeline, second).time, 3)
}

@(test)
test_alt_and_a_drag_stretches_the_selected_clips_and_markers_from_the_far_end :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipPlace(timeline, clip, first, 2, 1)                              // 2 .. 3
    early, _ := TimelineClipAdd(timeline, first, 0.5, 1, "early")               // 0.5 .. 1.5
    marker, _ := TimelineMarkerAdd(timeline, 1, "m")
    TimelineClipGet(timeline, clip).selected, TimelineClipGet(timeline, early).selected = true, true
    TimelineMarkerGet(timeline, marker).selected = true
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    // the right clip dragged from its middle (x 250) to x 350 with Alt: the pointer is in the right half of the selection, so the left end (0.5) stays: the right end 3 follows to 3.5, a scale of 1.2
    timelineDrag(harness, timeline, view, {250, 40}, {350, 40}, {.ALT})
    right, left: ^TimelineClip = TimelineClipGet(timeline, clip), TimelineClipGet(timeline, early)
    testing.expect_value(t, left.start, 0.5)
    testing.expect(t, abs(left.length - 1.2) < 0.001 && abs(right.start - 2.3) < 0.001 && abs(right.length - 1.2) < 0.001, "everything is 1.2 times as wide around the left end")
    testing.expect(t, abs(TimelineMarkerGet(timeline, marker).time - 1.1) < 0.001, "the marker too")
    // without Alt it is a move, and the same drag keeps the lengths
    for _ in 0 ..< 30 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, {300, 40}, {250, 40})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).length - 1.2) < 0.001)
}

@(test)
test_a_stretch_and_a_marker_move_are_steps_of_the_history :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    history: ^TimelineHistory = new(TimelineHistory)
    states: []TimelineState = make([]TimelineState, 6)
    defer { free(timeline); free(view); free(harness); free(history); delete(states) }
    TimelineClipPlace(timeline, clip, first, 2, 1)
    early, _ := TimelineClipAdd(timeline, first, 0.5, 1, "early")
    marker, _ := TimelineMarkerAdd(timeline, 1, "m")
    TimelineClipGet(timeline, clip).selected, TimelineClipGet(timeline, early).selected = true, true
    for _ in 0 ..< 3 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    TimelineHistoryInit(history, states, timeline)
    view.history = history
    timelineDrag(harness, timeline, view, {250, 40}, {350, 40}, {.ALT})                     // the stretch
    testing.expect(t, abs(TimelineClipGet(timeline, clip).length - 1.2) < 0.001)
    testing.expect(t, TimelineHistoryCanUndo(history), "the finished stretch is one step")
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, 1)
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, 2)
    testing.expect_value(t, TimelineClipGet(timeline, early).length, 1)
    // the marker is moved by the program: a step when it commits, and an undo brings the old time back
    TimelineMarkerMove(timeline, marker, 2)
    TimelineHistoryCommit(history, timeline)
    timelineActions(harness, timeline, view, {200, 40}, {.UNDO})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 1)
    timelineActions(harness, timeline, view, {200, 40}, {.REDO})
    testing.expect_value(t, TimelineMarkerGet(timeline, marker).time, 2)
}

@(test)
test_timeline_counts_bars_and_beats_and_snaps_to_music :: proc(t: ^testing.T) {
    view: TimelineView = {tempo = 120, zoom = 100}
    testing.expect(t, th.near(f32(TimelineBeatSeconds(&view)), 0.5))
    bar, beat, sixteenth := TimelineBarsBeats(&view, 0)
    testing.expect(t, bar == 1 && beat == 1 && sixteenth == 1)
    bar, beat, sixteenth = TimelineBarsBeats(&view, 2.0)
    testing.expect(t, bar == 2 && beat == 1 && sixteenth == 1, "four beats of 0.5 s are a bar")
    bar, beat, sixteenth = TimelineBarsBeats(&view, 3.375)
    testing.expect(t, bar == 2 && beat == 3 && sixteenth == 4, "bar 2 beat 3 and three sixteenths")
    view.beats_per_bar = 3
    bar, beat, _ = TimelineBarsBeats(&view, 1.5)
    testing.expect(t, bar == 2 && beat == 1, "a bar of three beats")
    buffer: [24]u8
    testing.expect_value(t, TimelineBarsBeatsText(buffer[:], &view, 1.75), "2.1.3")
    view.tempo = 0
    testing.expect_value(t, TimelineBarsBeatsText(buffer[:], &view, 1.5), "1.50 s")
    testing.expect_value(t, TimelineSnapSeconds(&view, .BEAT), 0.0)

    view = {tempo = 120, zoom = 100}
    testing.expect(t, th.near(f32(TimelineSnapSeconds(&view, .BAR)), 2) && th.near(f32(TimelineSnapSeconds(&view, .QUARTER_BEAT)), 0.125))
    TimelineApplySnap(&view, .HALF_BEAT)
    testing.expect(t, th.near(f32(view.snap), 0.25))
    TimelineApplySnap(&view, .OFF)
    testing.expect_value(t, view.snap, 0.0)
    // AUTO: the finest step that is 14 pixels wide: at 100 px per second a 1/32 (0.0625 s) is 6, a 1/16 (0.125 s) is 12.5, a 1/8 is 25
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, th.near(f32(view.snap), 0.25))
    view.zoom = 1000
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, th.near(f32(view.snap), 0.0625), "zoomed in it gets finer")
    view.zoom = 5
    TimelineApplySnap(&view, .AUTO)
    testing.expect(t, th.near(f32(view.snap), 2), "zoomed out it is a bar")
}

@(private = "file")
overviewFrame :: proc(harness: ^th.Harness, input: ui.Input, overview: ^Overview) -> bool {
    th.frame(harness, input)
    changed: bool = UiOverview(&harness.ctx, "ov", overview, {ui.Fixed(300), ui.Fixed(40)})
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(test)
test_overview_frame_scrolls_zooms_and_centres :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    a, _ := TimelineTrackAdd(timeline, "A")
    b, _ := TimelineTrackAdd(timeline, "B")
    TimelineClipAdd(timeline, a, 10, 20, "one")
    two, _ := TimelineClipAdd(timeline, b, 50, 10, "two")
    view: TimelineView = {zoom = 10, origin = 0}
    view.rect = {0, 0, 200, 100}                 // 200 pixels at 10 per second: a window of 20 seconds
    sections: [1]OverviewSection = {{0, 40, "Verse", {}}}
    overview: Overview = {timeline = timeline, view = &view, total = 100, sections = sections[:]}
    start, length := OverviewWindow(&overview)
    testing.expect(t, th.near(f32(start), 0) && th.near(f32(length), 20))
    overviewFrame(harness, th.pointerAt({-100, -100}), &overview)
    overviewFrame(harness, th.pointerAt({-100, -100}), &overview)
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiId(&harness.ctx, "ov"))
    testing.expect(t, found)
    // the window is the first fifth of the strip: a drag from inside of it moves it by the distance (300 px = 100 s)
    from: ui.Vec2 = {rect.x + 30, rect.y + 20}
    overviewFrame(harness, th.pointerAt(from), &overview)
    overviewFrame(harness, th.pointerAt(from, down = true, pressed = true), &overview)
    overviewFrame(harness, th.pointerAt(from + {90, 0}, down = true), &overview)
    overviewFrame(harness, th.pointerAt(from + {90, 0}, released = true), &overview)
    testing.expect(t, abs(view.origin - 30) < 0.5 && th.near(view.zoom, 10), "moved 90 px = 30 s, same zoom")
    for _ in 0 ..< 30 { overviewFrame(harness, th.pointerAt({-100, -100}), &overview) }
    // the right edge zooms out: the origin stays
    right: f32 = rect.x + f32((view.origin + 20) / 100) * rect.z
    overviewFrame(harness, th.pointerAt({right - 2, rect.y + 20}), &overview)
    overviewFrame(harness, th.pointerAt({right - 2, rect.y + 20}, down = true, pressed = true), &overview)
    overviewFrame(harness, th.pointerAt({right + 28, rect.y + 20}, down = true), &overview)
    overviewFrame(harness, th.pointerAt({right + 28, rect.y + 20}, released = true), &overview)
    _, length = OverviewWindow(&overview)
    testing.expect(t, abs(view.origin - 30) < 0.5 && abs(f32(length) - 30) < 1, "the right edge made the window longer")
    for _ in 0 ..< 30 { overviewFrame(harness, th.pointerAt({-100, -100}), &overview) }
    // a press outside centres the window there
    far: ui.Vec2 = {rect.x + rect.z * 0.8, rect.y + 20}
    overviewFrame(harness, th.pointerAt(far), &overview)
    overviewFrame(harness, th.pointerAt(far, down = true, pressed = true), &overview)
    overviewFrame(harness, th.pointerAt(far, released = true), &overview)
    start, length = OverviewWindow(&overview)
    testing.expect(t, abs(f32(start + length * 0.5) - 80) < 1, "centred on 80 s")
    // the clips are blocks in their rows
    block, ok := OverviewClipRect(&overview, {0, 0, 300, 40}, TimelineClipGet(timeline, two))
    testing.expect(t, ok && th.near(block.x, 150) && th.near(block.y, 20) && th.near(block.z, 30), "a clip of 10 s at 50 s: 30 px at 150, in the second row")
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}

@(test)
test_clip_body_places_notes_peaks_and_cells :: proc(t: ^testing.T) {
    notes: [2]ClipBodyNote = {{0, 1, 60}, {2, 1, 64}}
    body: ClipBody = {kind = .NOTES, notes = notes[:], content_length = 4}
    low, high := ClipBodyPitchRange(&body)
    testing.expect(t, low == 60 && high == 64)
    testing.expect_value(t, ClipBodyRepeats(&body, 10), 3)
    area: ui.Rect = {0, 0, 100, 50}
    // a clip of 10: the content of 4 repeats; the note at 2 of the second repeat starts at 6
    rect, ok := ClipBodyNoteRect(&body, area, 10, notes[1], 1, low, high)
    testing.expect(t, ok && th.near(rect.x, 60) && th.near(rect.z, 10) && th.near(rect.y + rect.w * 0.5, 5), "the high note is on the top row")
    _, ok = ClipBodyNoteRect(&body, area, 10, notes[1], 2, low, high)
    testing.expect(t, !ok, "a note after the end of the clip is not shown (8 + 2 = 10)")
    rect, ok = ClipBodyNoteRect(&body, area, 9, notes[1], 2, low, high)
    testing.expect(t, !ok)
    rect, ok = ClipBodyNoteRect(&body, area, 10.5, notes[1], 2, low, high)
    testing.expect(t, ok && rect.x + rect.z <= 100.001, "the note is cut at the end of the clip")
    testing.expect_value(t, ClipBodyArea({0, 0, 100, 40}, 18), ui.Rect{2, 18, 96, 20})
    // trimmed by 1: the note at 0..1 is gone, the one at 2 starts at 1; a note that is half cut starts at the edge
    trimmed: ClipBody = {kind = .NOTES, notes = notes[:], content_length = 4, offset = 1}
    _, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[0], 0, low, high)
    testing.expect(t, !ok, "a note that ended before the trim is not shown")
    rect, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && th.near(rect.x, 10), "starts at 2 - 1")
    trimmed.offset = 2.5
    rect, ok = ClipBodyNoteRect(&trimmed, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && th.near(rect.x, 0) && th.near(rect.z, 5), "cut at the left edge: 0.5 of its 1 left")
    stretched: ClipBody = {kind = .NOTES, notes = notes[:], offset = 3}
    rect, ok = ClipBodyNoteRect(&stretched, area, 10, notes[1], 0, low, high)
    testing.expect(t, ok && th.near(rect.x, 20), "no content length: no trim")

    peaks: [4]f32 = {0.1, 0.9, 0.2, 0.3}
    wave: ClipBody = {kind = .WAVEFORM, peaks = peaks[:]}
    testing.expect(t, th.near(ClipBodyPeak(&wave, 8, 0, 2), 0.9), "the first half has the high peak")
    testing.expect(t, th.near(ClipBodyPeak(&wave, 8, 1, 2), 0.3))
    loop: ClipBody = {kind = .WAVEFORM, peaks = peaks[:], content_length = 4}
    testing.expect(t, th.near(ClipBodyPeak(&loop, 8, 4, 8), 0.1), "the second repeat starts the content again")

    cells: [8]f32 = {1, 0, 0, 1, 0, 1, 0, 0}
    steps: ClipBody = {kind = .STEPS, steps = cells[:], rows = 2, content_length = 4}
    cell, found := ClipBodyStepRect(&steps, {0, 0, 80, 20}, 8, 1, 1, 1)
    testing.expect(t, found && th.near(cell.x, 50 + 0.5) && th.near(cell.y, 10.5), "row 1, step 1 of the second repeat: 5 s of 8")
    _, found = ClipBodyStepRect(&steps, {0, 0, 80, 20}, 8, 2, 0, 0)
    testing.expect(t, !found)

    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    track, _ := TimelineTrackAdd(timeline, "A")
    clip, _ := TimelineClipAdd(timeline, track, 0, 8, "c")
    testing.expect(t, TimelineClipSetBody(timeline, clip, body))
    testing.expect_value(t, TimelineClipGet(timeline, clip).body.kind, ClipBodyKind.NOTES)
}

@(private = "file")
HistoryTest :: struct {
    timeline: Timeline,
    history: TimelineHistory,
    states: [6]TimelineState,
}

@(private = "file")
historyFrame :: proc(harness: ^th.Harness, input: ui.Input, h: ^HistoryTest) -> bool {
    th.frame(harness, input, {400, 400})
    jumped: bool = UiTimelineHistory(&harness.ctx, "History", &h.history, &h.timeline, 4)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return jumped
}

@(test)
test_history_view_names_the_steps_and_jumps_on_a_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    h: ^HistoryTest = new(HistoryTest)
    defer { free(harness); free(h) }
    th.harnessInit(harness)
    TimelineInit(&h.timeline)
    track, _ := TimelineTrackAdd(&h.timeline, "a")
    TimelineHistoryInit(&h.history, h.states[:], &h.timeline)
    clip, _ := TimelineClipAdd(&h.timeline, track, 0, 1, "x")
    TimelineHistoryCommit(&h.history, &h.timeline)
    TimelineClipPlace(&h.timeline, clip, track, 3, 1)
    TimelineHistoryCommit(&h.history, &h.timeline)
    TimelineClipPlace(&h.timeline, clip, track, 4, 2)
    TimelineHistoryCommit(&h.history, &h.timeline, "Nudge")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 0), "Start")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 1), "Add clip")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 2), "Move clip")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 3), "Nudge")
    testing.expect_value(t, TimelineHistoryLabel(&h.history, 4), "")
    for _ in 0 ..< 3 { historyFrame(harness, th.pointerAt({-100, -100}), h) }
    testing.expect_value(t, h.history.current, 3)
    // a click on the second step goes back there: the clip is at its first place, the later steps stay for a redo
    row, found := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(1, ui.UiId(&harness.ctx, "History")))
    testing.expect(t, found)
    at: ui.Vec2 = {row.x + row.z * 0.5, row.y + row.w * 0.5}
    historyFrame(harness, th.pointerAt(at), h)
    historyFrame(harness, th.pointerAt(at, down = true, pressed = true), h)
    testing.expect(t, historyFrame(harness, th.pointerAt(at, released = true), h))
    testing.expect_value(t, h.history.current, 1)
    testing.expect_value(t, TimelineClipGet(&h.timeline, clip).start, 0)
    testing.expect_value(t, h.history.count, 4)
    // and forward again by the last row
    for _ in 0 ..< 30 { historyFrame(harness, th.pointerAt({-100, -100}), h) }
    testing.expect(t, TimelineHistoryJump(&h.history, &h.timeline, 3))
    testing.expect_value(t, TimelineClipGet(&h.timeline, clip).start, 4)
    testing.expect(t, !TimelineHistoryJump(&h.history, &h.timeline, 9))
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}

@(test)
test_a_left_trim_moves_the_body_offset_and_wraps_it :: proc(t: ^testing.T) {
    clip: TimelineClip = {start = 4, length = 8, drag_start = 4, drag_length = 8, drag_offset = 1}
    clip.body = {kind = .NOTES, content_length = 4, offset = 1}
    ClipBodyTrimLeft(&clip, 5.5)                                        // 1.5 cut: 1 + 1.5
    testing.expect_value(t, clip.body.offset, 2.5)
    ClipBodyTrimLeft(&clip, 7)                                          // 3 cut: 1 + 3 = 4, wraps to 0
    testing.expect_value(t, clip.body.offset, 0)
    ClipBodyTrimLeft(&clip, 3)                                          // dragged back out to the left: 1 - 1 = 0
    testing.expect_value(t, clip.body.offset, 0)
    stretched: TimelineClip = {drag_start = 0, body = {kind = .WAVEFORM, offset = 0.5}}
    ClipBodyTrimLeft(&stretched, 2)
    testing.expect_value(t, stretched.body.offset, 0.5)
}

@(test)
test_sections_are_marked_with_shift_drag_and_removed_with_ctrl_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    timeline: ^Timeline = new(Timeline)
    defer free(timeline)
    TimelineInit(timeline)
    TimelineTrackAdd(timeline, "A")
    view: TimelineView = {zoom = 10, origin = 0}
    view.rect = {0, 0, 200, 100}
    buffer: [2]OverviewSection
    overview: Overview = {timeline = timeline, view = &view, total = 100, sections_buffer = buffer[:], snap = 5}
    overviewFrame(harness, th.pointerAt({-100, -100}), &overview)
    overviewFrame(harness, th.pointerAt({-100, -100}), &overview)
    rect, _ := ui.UiElementRect(&harness.ctx, ui.UiId(&harness.ctx, "ov"))
    x :: proc(rect: ui.Rect, time: f32) -> ui.Vec2 { return {rect.x + rect.z * time / 100, rect.y + 20} }
    shift :: proc(harness: ^th.Harness, overview: ^Overview, from: ui.Vec2, to: ui.Vec2, modifiers: ui.Modifiers) {
        down: ui.Input = th.pointerAt(from, down = true, pressed = true)
        move: ui.Input = th.pointerAt(to, down = true)
        up: ui.Input = th.pointerAt(to, released = true)
        down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
        overviewFrame(harness, th.pointerAt(from), overview)
        overviewFrame(harness, down, overview)
        overviewFrame(harness, move, overview)
        overviewFrame(harness, up, overview)
        for _ in 0 ..< 30 { overviewFrame(harness, th.pointerAt({-100, -100}), overview) }
    }
    // Shift + drag from 21 to 58: a section from 20 to 60 (snapped to 5), and the window did not move
    shift(harness, &overview, x(rect, 21), x(rect, 58), {.SHIFT})
    testing.expect_value(t, overview.section_count, 1)
    testing.expect(t, abs(buffer[0].start - 20) < 1e-6 && abs(buffer[0].length - 40) < 1e-6)
    testing.expect_value(t, overview.last_section, 0)
    testing.expect_value(t, overview.sections_serial, 1)
    testing.expect(t, view.origin == 0, "marking does not scroll the view")
    // a second one, from right to left; a third finds no room
    shift(harness, &overview, x(rect, 90), x(rect, 70), {.SHIFT})
    testing.expect_value(t, overview.section_count, 2)
    testing.expect(t, abs(buffer[1].start - 70) < 1e-6 && abs(buffer[1].length - 20) < 1e-6)
    shift(harness, &overview, x(rect, 5), x(rect, 15), {.SHIFT})
    testing.expect_value(t, overview.section_count, 2)
    // a Shift click without a drag makes nothing; Ctrl + click on a section takes it away
    shift(harness, &overview, x(rect, 30), x(rect, 30), {.CTRL})
    testing.expect_value(t, overview.section_count, 1)
    testing.expect(t, abs(buffer[0].start - 70) < 1e-6, "the later one moved up")
    testing.expect_value(t, overview.last_section, -1)
    // an ordinary press after marking works as before (the frame centres there)
    shift(harness, &overview, x(rect, 80), x(rect, 80), {})
    testing.expect(t, view.origin > 0, "a plain press still moves the window")
    // without a buffer nothing is edited
    plain: Overview = {timeline = timeline, view = &view, total = 100}
    shift(harness, &plain, x(rect, 21), x(rect, 58), {.SHIFT})
    testing.expect_value(t, plain.section_count, 0)
}

@(test)
test_paste_with_shift_and_a_shift_drag_make_linked_copies :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, first, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    linkedEvents :: proc(timeline: ^Timeline) -> (added: int, linked: int, from: ClipHandle) {
        for {
            e, has := TimelinePollEvent(timeline)
            if !has { break }
            if e.kind == .CLIP_ADDED {
                added += 1
                if e.linked { linked += 1 }
                from = e.copied_from
            }
        }
        return
    }
    timelineClick(harness, timeline, view, {200, 40}, {})
    timelineActions(harness, timeline, view, {200, 40}, {.COPY})
    timelineDrain(timeline)
    // an ordinary paste is not linked
    view.playhead = 4
    timelineActions(harness, timeline, view, {390, 10}, {.PASTE})
    added, linked, _ := linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 0)
    // with Shift it is
    shifted: ui.Input = th.pointerAt({390, 10})
    shifted.actions = {.PASTE}
    shifted.modifiers = {.SHIFT}
    view.playhead = 8
    timelineFrame(harness, timeline, view, shifted)
    added, linked, _ = linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 1)

    // Shift drag: the original moves, a linked copy stays
    TimelineSelectClear(timeline)
    TimelineClipSelect(timeline, clip)
    count: int = TimelineClipCount(timeline)
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {200, 40}, {300, 40}, {.SHIFT})
    testing.expect_value(t, TimelineClipCount(timeline), count + 1)
    from: ClipHandle
    added, linked, from = linkedEvents(timeline)
    testing.expect_value(t, added, 1)
    testing.expect_value(t, linked, 1)
    testing.expect_value(t, from, clip)
    testing.expect(t, TimelineClipGet(timeline, clip).start > 1, "the original moved")
    stayed: ClipHandle = TimelineClipAt(timeline, first, 1.5)
    testing.expect(t, stayed != {} && stayed != clip, "the copy is where it was")

    // Shift click without a drag: no copy, the clip leaves the selection
    TimelineSelectClear(timeline)
    TimelineClipSelect(timeline, stayed)
    count = TimelineClipCount(timeline)
    timelineClick(harness, timeline, view, {200, 40}, {.SHIFT})
    testing.expect_value(t, TimelineClipCount(timeline), count)
    testing.expect(t, !TimelineClipGet(timeline, stayed).selected)

    // no Shift: a drag moves without copies
    timelineDrain(timeline)
    timelineDrag(harness, timeline, view, {200, 40}, {250, 40})
    testing.expect_value(t, TimelineClipCount(timeline), count)
}

@(test)
test_the_clip_header_has_a_mute_button_and_a_gain_knob :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = TimelineViewTrackZoom(view)
    rect: ui.Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    mute, knob, ok := TimelineClipHeader(rect, style.edge)
    testing.expect(t, ok, "a clip of this size has a header")
    centre :: proc(r: ui.Rect) -> ui.Vec2 { return {r.x + r.z * 0.5, r.y + r.w * 0.5} }
    timelineDrain(timeline)

    // M: toggles, one event, does not select the clip
    timelineClick(harness, timeline, view, centre(mute), {})
    testing.expect(t, TimelineClipGet(timeline, clip).muted)
    testing.expect(t, !TimelineClipGet(timeline, clip).selected)
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has && event.kind == .CLIP_MUTED && event.value == 1)
    timelineClick(harness, timeline, view, centre(mute), {})
    testing.expect(t, !TimelineClipGet(timeline, clip).muted)
    timelineDrain(timeline)

    // the knob: a drag up raises the gain, one event at the release; the clip does not move
    for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }       // longer than a double click
    start: f64 = TimelineClipGet(timeline, clip).start
    timelineDrag(harness, timeline, view, centre(knob), centre(knob) + {0, -20})
    gain: f32 = TimelineClipGet(timeline, clip).gain_db
    testing.expect(t, gain > 5 && gain <= CLIP_GAIN_MAX_DB, "20 pixels up is about 10 dB, the top is 6")
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, start)
    changes: int
    for {
        e, more := TimelinePollEvent(timeline)
        if !more { break }
        if e.kind == .CLIP_GAIN { changes += 1 }
    }
    testing.expect_value(t, changes, 1)
    // down to the bottom: silence
    for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }
    timelineDrag(harness, timeline, view, centre(knob), centre(knob) + {0, 200})
    testing.expect_value(t, TimelineClipGet(timeline, clip).gain_db, f32(CLIP_GAIN_MIN_DB))
    testing.expect_value(t, TimelineClipGainLinear(CLIP_GAIN_MIN_DB), f32(0))
    testing.expect(t, abs(TimelineClipGainLinear(0) - 1) < 0.0001)
    testing.expect(t, abs(TimelineClipGainDb(TimelineClipGainLinear(-12)) + 12) < 0.001)
}

@(test)
test_the_fade_handles_of_an_audio_clip_are_dragged_and_reset :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    timeline, view, _, _, clip := timelineSetup(harness)
    defer { free(timeline); free(view); free(harness) }
    TimelineClipGet(timeline, clip).fadeable = true
    style: TimelineStyle = TimelineStyleResolved(&harness.style)
    style.track_scale = TimelineViewTrackZoom(view)
    rect: ui.Rect = TimelineClipRect(timeline, view, &style, TimelineClipGet(timeline, clip))
    fade_in, fade_out, ok := TimelineClipFadeHandles(rect, 0, 0)
    testing.expect(t, ok)
    centre :: proc(r: ui.Rect) -> ui.Vec2 { return {r.x + r.z * 0.5, r.y + r.w * 0.5} }
    idle :: proc(harness: ^th.Harness, timeline: ^Timeline, view: ^TimelineView) {
        for _ in 0 ..< 40 { timelineFrame(harness, timeline, view, th.pointerAt({-10, -10})) }       // longer than a double click
    }
    timelineDrain(timeline)

    // a drag of the left handle 50 pixels right is a fade of half a unit at 100 pixels a unit; the clip does not move or get another length
    start, length: f64 = TimelineClipGet(timeline, clip).start, TimelineClipGet(timeline, clip).length
    timelineDrag(harness, timeline, view, centre(fade_in), centre(fade_in) + {50, 0})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_in - 0.5) < 0.001)
    testing.expect_value(t, TimelineClipGet(timeline, clip).start, start)
    testing.expect_value(t, TimelineClipGet(timeline, clip).length, length)
    event, has := TimelinePollEvent(timeline)
    testing.expect(t, has && event.kind == .CLIP_FADE_IN && abs(event.value - 0.5) < 0.001)

    // the right handle: a drag to the left is a fade out; the two never add up to more than the clip (2 units)
    idle(harness, timeline, view)
    _, fade_out, _ = TimelineClipFadeHandles(rect, 0, 0)
    timelineDrag(harness, timeline, view, centre(fade_out), centre(fade_out) + {-1000, 0})
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_out - 1.5) < 0.001)
    testing.expect(t, abs(TimelineClipGet(timeline, clip).fade_in + TimelineClipGet(timeline, clip).fade_out - length) < 0.001)

    // a double click on the handle puts the fade back to none
    idle(harness, timeline, view)
    timelineDrain(timeline)
    fade_in, _, _ = TimelineClipFadeHandles(rect, f32(0.5 * 100), 0)
    timelineClick(harness, timeline, view, centre(fade_in), {})
    timelineClick(harness, timeline, view, centre(fade_in), {})
    testing.expect_value(t, TimelineClipGet(timeline, clip).fade_in, 0)

    // a clip that is not fadeable has no handles
    idle(harness, timeline, view)
    TimelineClipGet(timeline, clip).fadeable = false
    TimelineClipGet(timeline, clip).fade_out = 0
    timelineDrag(harness, timeline, view, centre(fade_out) + {1000, 0} * 0 + {0, 0}, centre(fade_out) + {-30, 0})
    testing.expect_value(t, TimelineClipGet(timeline, clip).fade_out, 0)
}

// Every curve starts silent, ends at unity and never goes down; they differ in the middle
@(test)
test_fade_shapes_run_from_silence_to_unity :: proc(t: ^testing.T) {
    for shape in TimelineFadeShape {
        testing.expectf(t, abs(TimelineFadeGain(shape, 0)) < 1e-6 && abs(TimelineFadeGain(shape, 1) - 1) < 1e-5, "%v ends", shape)
        previous: f32
        for i in 1 ..= 100 {
            gain: f32 = TimelineFadeGain(shape, f32(i) / 100)
            if gain < previous { testing.expectf(t, false, "%v goes down at %d", shape, i); break }
            previous = gain
        }
    }
    testing.expect_value(t, TimelineFadeGain(.LINEAR, 0.5), 0.5)
    testing.expect(t, TimelineFadeGain(.EQUAL_POWER, 0.5) > 0.7 && TimelineFadeGain(.EXPONENTIAL, 0.5) < 0.2 && TimelineFadeGain(.LOGARITHMIC, 0.5) > 0.8, "the middles differ")
    testing.expect(t, abs(TimelineFadeGain(.S_CURVE, 0.5) - 0.5) < 1e-6, "the S curve is symmetric")
}
