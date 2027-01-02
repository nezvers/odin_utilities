package ui

// The layout engine. A port of the layout of Clay (https://github.com/nicbarker/clay, MIT license, Nic Barker): elements are opened and
// closed in the order they are declared, a close adds up the size of the children, UiEnd then sizes every element along x, wraps the text,
// sizes along y, and walks the tree once more to give positions and to write the commands for the style.
//
// What differs from Clay: no macros (the open/close pair is `ElementOpen` / `ElementClose`, the widgets use a deferred close), the tree is
// walked by recursion instead of an explicit stack, no text measure cache (the words are measured when needed), no transitions, no
// debug view, and the output is not a list of rectangles but a list of DrawInfo for the style procs.

import "core:strings"

LAYOUT_EPSILON :: f32(0.01)

// ------------------------------------------------------------------------------------------------------------------------
// Declaring elements

// Opens an element: everything declared until the matching ElementClose is inside of it. False when a limit was hit (see UiProblems),
// the frame then shows nothing but the program carries on.
ElementOpen :: proc(ctx: ^Context, decl: Decl) -> bool {
    element: ^Element = elementTake(ctx)
    if element == nil { return false }
    element.decl = decl
    return elementOpened(ctx, element)
}

// The place of the next element, nil when a limit was hit. Its `decl` is what the last frame left: the caller writes all of it and calls elementOpened. For the containers of a layout
// function, which are most of the elements of a frame: a Decl is big, and one that is made first and copied then was half of what they cost.
@(private)
elementTake :: proc(ctx: ^Context) -> ^Element {
    if ctx.overflow { return nil }
    if ctx.element_count >= len(ctx.elements) || ctx.open_count >= UI_MAX_DEPTH - 1 || ctx.clip_count >= len(ctx.clip_stack) - 2 {
        ctx.problems += {.ELEMENTS_FULL}
        ctx.overflow = true
        return nil
    }
    element: ^Element = &ctx.elements[ctx.element_count]
    ctx.element_count += 1
    elementReset(element)
    return element
}

// Opens the element that elementTake gave, once its `decl` is written
@(private)
elementOpened :: proc(ctx: ^Context, element: ^Element) -> bool {
    decl: ^Decl = &element.decl
    index: i32 = i32(ctx.element_count - 1)
    parent: i32 = -1
    seed: Id = 0
    if ctx.open_count > 0 {
        parent = ctx.open_stack[ctx.open_count - 1]
        seed = ctx.seed_stack[ctx.open_count - 1]
    }
    element.id = decl.id
    element.parent = parent
    element.clip = elementClipTop(ctx)
    element.root = ctx.root_stack[ctx.root_stack_count - 1] if ctx.root_stack_count > 0 else 0
    // the tags that are pushed now, innermost first
    for i in 0 ..< min(ctx.tag_count, DRAW_TAGS) {
        element.decl.draw.tags[i] = ctx.tag_stack[ctx.tag_count - 1 - i]
    }
    element.decl.draw.section = ctx.section
    // inside of a UiDisabled scope nothing takes the pointer or the focus and everything is drawn disabled
    if ctx.disabled_depth > 0 {
        if .INTERACTIVE in element.decl.hit { element.decl.cursor = .NOT_ALLOWED }
        element.decl.hit -= {.INTERACTIVE}
        element.decl.draw.flags += {.DISABLED}
    }
    // the max of 0 means no limit: a number that is never reached makes the arithmetic of the layout simple
    limitSizing(&element.decl.layout.size.width)
    limitSizing(&element.decl.layout.size.height)
    ctx.open_stack[ctx.open_count] = index
    ctx.seed_stack[ctx.open_count] = decl.id if decl.id != 0 else seed
    ctx.open_count += 1
    if decl.id != 0 {
        elementRegister(ctx, decl.id, index)
    }

    floating: ^Floating = &element.decl.floating
    if floating.attach_to != .NONE {
        attached_to: i32 = parent
        clip: i32 = -1
        switch floating.attach_to {
        case .PARENT:
            clip = elementClipTop(ctx)
        case .ELEMENT_WITH_ID:
            found: i32 = elementFind(ctx, floating.parent)
            if found < 0 {
                ctx.problems += {.PARENT_NOT_FOUND}
                attached_to = 0
            } else {
                attached_to = found
                clip = ctx.elements[found].clip
            }
        case .ROOT:
            attached_to = 0
        case .NONE:
        }
        if attached_to < 0 { attached_to = 0 }
        if !floating.clip_to_parent { clip = -1 }
        element.clip = clip
        ctx.clip_stack[ctx.clip_count] = clip
        ctx.clip_count += 1
        if ctx.root_count >= UI_MAX_ROOTS {
            ctx.problems += {.ROOTS_FULL}
            ctx.overflow = true
            return false
        }
        // a floating element is drawn after the root that holds its parent, whatever its z index says
        parent_root: i32 = ctx.elements[attached_to].root
        effective_z: i16 = max(floating.z_index, ctx.roots[parent_root].effective_z)
        ctx.roots[ctx.root_count] = {element = index, parent = attached_to, clip = clip, z_index = floating.z_index, effective_z = effective_z}
        element.root = i32(ctx.root_count)
        ctx.root_stack[ctx.root_stack_count] = i32(ctx.root_count)
        ctx.root_stack_count += 1
        ctx.root_count += 1
    }
    if element.decl.clip.horizontal || element.decl.clip.vertical {
        ctx.clip_stack[ctx.clip_count] = index
        ctx.clip_count += 1
    }
    if decl.aspect_ratio != 0 { ctx.aspect_count += 1 }
    return true
}

// What the frame adds to an element, back to zero. Field by field: an element is big, and building a whole one to copy it over the old was a third of the cost of a declaration.
// The text is only read when `is_text`, which writes all of it.
@(private)
elementReset :: proc(element: ^Element) {
    element.is_text, element.breaks, element.line_start = false, false, false
    element.size, element.min_size, element.content_size = {}, {}, {}
    element.children_start, element.children_count, element.flow_count, element.floating_children = 0, 0, 0, 0
    element.rect, element.clip_rect = {}, {}
    element.transform, element.child_transform = {}, {}
}

@(private)
limitSizing :: proc(axis: ^SizingAxis) {
    if axis.kind != .PERCENT && axis.kind != .FIXED && axis.max <= 0 {
        axis.max = INFINITE
    }
}

@(private)
elementClipTop :: proc(ctx: ^Context) -> i32 {
    if ctx.clip_count > 0 { return ctx.clip_stack[ctx.clip_count - 1] }
    return -1
}

// Closes the element that was opened last: its size is the sum of its children
ElementClose :: proc(ctx: ^Context) {
    if ctx.overflow { return }
    if ctx.open_count <= 0 {
        ctx.problems += {.UNBALANCED}
        return
    }
    index: i32 = ctx.open_stack[ctx.open_count - 1]
    element: ^Element = &ctx.elements[index]
    layout: ^Layout = &element.decl.layout
    clip_horizontal: bool = element.decl.clip.horizontal
    clip_vertical: bool = element.decl.clip.vertical
    is_floating: bool = element.decl.floating.attach_to != .NONE
    if clip_horizontal || clip_vertical {
        ctx.clip_count -= 1
    }
    if is_floating {
        ctx.clip_count -= 1
        ctx.root_stack_count -= 1
    }

    padding_x: f32 = layout.padding.left + layout.padding.right
    padding_y: f32 = layout.padding.top + layout.padding.bottom

    // the children, in the order they were declared, move from the buffer of open parents to their own place
    element.children_start = i32(ctx.children_count)
    count: int = int(element.children_count)
    first: int = ctx.child_buffer_count - count
    flow_count: int = 0                         // the children that are in the flow: an absolute one takes no room
    aside_count: int = 0                        // the ones of them that the size does not count, only the smallest size
    if layout.direction == .LEFT_TO_RIGHT {
        element.size.x = padding_x
        element.min_size.x = padding_x
        for i in 0 ..< count {
            child_index: i32 = ctx.child_buffer[first + i]
            child: ^Element = &ctx.elements[child_index]
            ctx.children[ctx.children_count] = child_index
            ctx.children_count += 1
            if child.decl.absolute.enabled { continue }
            flow_count += 1
            margin: Vec2 = marginOf(child)
            if child.decl.layout.aside { aside_count += 1 } else { element.size.x += child.size.x + margin.x }
            element.size.y = larger(element.size.y, child.size.y + margin.y + padding_y)
            // a clipping container can shrink, so what its children need does not count
            // (and in a row that wraps the widest child is enough)
            if !clip_horizontal { element.min_size.x = larger(element.min_size.x, child.min_size.x + margin.x + padding_x) if layout.wrap else element.min_size.x + child.min_size.x + margin.x }
            if !clip_vertical { element.min_size.y = larger(element.min_size.y, child.min_size.y + margin.y + padding_y) }
        }
        gap: f32 = f32(max(flow_count - 1, 0)) * layout.gap
        element.size.x += gap if aside_count == 0 else f32(max(flow_count - aside_count - 1, 0)) * layout.gap
        if !clip_horizontal && !layout.wrap { element.min_size.x += gap }
    } else {
        element.size.y = padding_y
        element.min_size.y = padding_y
        for i in 0 ..< count {
            child_index: i32 = ctx.child_buffer[first + i]
            child: ^Element = &ctx.elements[child_index]
            ctx.children[ctx.children_count] = child_index
            ctx.children_count += 1
            if child.decl.absolute.enabled { continue }
            flow_count += 1
            margin: Vec2 = marginOf(child)
            if child.decl.layout.aside { aside_count += 1 } else { element.size.y += child.size.y + margin.y }
            element.size.x = larger(element.size.x, child.size.x + margin.x + padding_x)
            // (and in a column that wraps the highest child is enough)
            if !clip_vertical { element.min_size.y = larger(element.min_size.y, child.min_size.y + margin.y + padding_y) if layout.wrap else element.min_size.y + child.min_size.y + margin.y }
            if !clip_horizontal { element.min_size.x = larger(element.min_size.x, child.min_size.x + margin.x + padding_x) }
        }
        gap: f32 = f32(max(flow_count - 1, 0)) * layout.gap
        element.size.y += gap if aside_count == 0 else f32(max(flow_count - aside_count - 1, 0)) * layout.gap
        if !clip_vertical && !layout.wrap { element.min_size.y += gap }
        // a column that wraps at a height it knows is as wide as its lines are, as far as the heights are known before the texts break
        if layout.wrap && layout.size.height.kind != .PERCENT && layout.size.height.max < element.size.y {
            lines := columnsMeasure(ctx, layout, ctx.children[element.children_start:ctx.children_count], layout.size.height.max - padding_y)
            element.size.x = larger(element.size.x, lines.x + padding_x)
        }
    }
    ctx.child_buffer_count -= count
    element.flow_count = i32(flow_count)
    // what stands aside has to fit next to the others at their smallest
    if aside_count > 0 { element.size = {larger(element.size.x, element.min_size.x), larger(element.size.y, element.min_size.y)} }

    // the size limits of the declaration
    if layout.size.width.kind != .PERCENT {
        element.size.x = smaller(larger(element.size.x, layout.size.width.min), layout.size.width.max)
        element.min_size.x = smaller(larger(0 if layout.narrow else element.min_size.x, layout.size.width.min), layout.size.width.max)
    } else {
        element.size.x = 0
        if layout.narrow { element.min_size.x = 0 }
    }
    if layout.size.height.kind != .PERCENT {
        element.size.y = smaller(larger(element.size.y, layout.size.height.min), layout.size.height.max)
        element.min_size.y = smaller(larger(element.min_size.y, layout.size.height.min), layout.size.height.max)
    } else {
        element.size.y = 0
    }
    aspectUpdate(element)

    ctx.open_count -= 1
    if ctx.open_count > 0 {
        parent: ^Element = &ctx.elements[ctx.open_stack[ctx.open_count - 1]]
        if is_floating {
            parent.floating_children += 1
            return
        }
        parent.children_count += 1
        ctx.child_buffer[ctx.child_buffer_count] = index
        ctx.child_buffer_count += 1
    }
}

// A text as an element of its own, a child of the open element. It is wrapped to the width its parent gives it.
TextOpen :: proc(ctx: ^Context, text: string, config: TextConfig = {}) {
    if ctx.overflow || ctx.open_count == 0 { return }
    if ctx.element_count >= len(ctx.elements) {
        ctx.problems += {.ELEMENTS_FULL}
        ctx.overflow = true
        return
    }
    index: i32 = i32(ctx.element_count)
    ctx.element_count += 1
    parent_index: i32 = ctx.open_stack[ctx.open_count - 1]
    parent: ^Element = &ctx.elements[parent_index]

    element: ^Element = &ctx.elements[index]
    elementReset(element)
    element.id = 0
    // all of the declaration but what the style gets: a text has that in its config, only the tags and the section are read here
    decl: ^Decl = &element.decl
    decl.id = 0
    decl.layout = {margin = config.margin, auto_margin = config.auto_margin, align_self = config.align_self}
    decl.absolute, decl.zoom, decl.clip, decl.aspect_ratio, decl.hit, decl.cursor, decl.floating = {}, 0, {}, 0, {}, .ARROW, {}
    decl.draw.kind, decl.draw.id, decl.draw.flags, decl.draw.name, decl.draw.text, decl.draw.part = .NONE, 0, {}, "", "", {}
    decl.draw.tags = {}
    element.is_text = true
    element.breaks = config.wrap == .WORDS || config.wrap == .TRUNCATE
    element.parent = parent_index
    element.clip = elementClipTop(ctx)
    element.root = ctx.root_stack[ctx.root_stack_count - 1] if ctx.root_stack_count > 0 else 0
    element.text.text = text
    element.text.config = config
    element.text.line_start, element.text.line_count = 0, 0
    element.text.select_group, element.text.select_row, element.text.select_cell = ctx.select.row_group, ctx.select.row_index, 0
    text_config: ^TextConfig = &element.text.config
    if text_config.font_size <= 0 { text_config.font_size = ctx.style.metrics.font_size if ctx.style != nil else 16 }
    if text_config.kind == .NONE { text_config.kind = .LABEL }
    // a text carries the tags that are pushed now, as every element does (a style draws a "title" or a "dim" text by them)
    for i in 0 ..< min(ctx.tag_count, DRAW_TAGS) {
        element.decl.draw.tags[i] = ctx.tag_stack[ctx.tag_count - 1 - i]
    }
    element.decl.draw.section = ctx.section
    // the cell of a row of a list that is told to the selection (UiSelectRow): the selectable texts of a row are numbered in the order they are declared
    if ctx.select.row_group != 0 {
        element.text.select_cell = -1
        if ctx.select.tag != 0 && selectHasTag(&ctx.select, element) {
            element.text.select_cell = ctx.select.cell_column - 1 if ctx.select.cell_column > 0 else ctx.select.row_cells
            ctx.select.row_cells += 1
        }
    }
    ctx.child_buffer[ctx.child_buffer_count] = index
    ctx.child_buffer_count += 1

    // measured with its tags: a style that draws a tagged text in another face measures it in that face
    // (what was set before comes back: a text area measures its rows with its own tags around the texts it declares)
    outer_tags: [DRAW_TAGS]Id = ctx.measure_tags
    // (one by one, as they were just written: a copy of all four waits for them to arrive in memory)
    for i in 0 ..< DRAW_TAGS { ctx.measure_tags[i] = ctx.tag_stack[ctx.tag_count - 1 - i] if i < ctx.tag_count else 0 }
    defer ctx.measure_tags = outer_tags
    preferred, min_width, newlines := textMeasure(ctx, text, text_config)
    line_height: f32 = text_config.line_height if text_config.line_height > 0 else preferred.y
    element.text.preferred = preferred
    element.text.contains_newlines = newlines
    element.size = {preferred.x, line_height}
    element.min_size = {min_width, line_height}
    if text_config.wrap == .TRUNCATE {
        element.min_size.x = textPieceWidth(ctx, "...", text_config)         // it can shrink down to the dots
    }
    parent.children_count += 1
}

// An element finds its place in the table by its id
@(private)
elementRegister :: proc(ctx: ^Context, id: Id, index: i32) {
    slot: int = int(u32(id) % u32(len(ctx.element_slots)))
    for _ in 0 ..< len(ctx.element_slots) {
        other: i32 = ctx.element_slots[slot]
        if other == 0 {
            ctx.element_slots[slot] = index + 1
            return
        }
        if ctx.elements[other - 1].id == id {
            ctx.problems += {.DUPLICATE_ID}
            return
        }
        slot = (slot + 1) % len(ctx.element_slots)
    }
}

@(private)
elementFind :: proc(ctx: ^Context, id: Id) -> i32 {
    if id == 0 { return -1 }
    slot: int = int(u32(id) % u32(len(ctx.element_slots)))
    for _ in 0 ..< len(ctx.element_slots) {
        other: i32 = ctx.element_slots[slot]
        if other == 0 { return -1 }
        if ctx.elements[other - 1].id == id { return other - 1 }
        slot = (slot + 1) % len(ctx.element_slots)
    }
    return -1
}

@(private)
aspectUpdate :: proc(element: ^Element) {
    if element.decl.aspect_ratio != 0 {
        if element.size.x == 0 && element.size.y != 0 {
            element.size.x = element.size.y * element.decl.aspect_ratio
        } else if element.size.x != 0 && element.size.y == 0 {
            element.size.y = element.size.x / element.decl.aspect_ratio
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// Measuring text

@(private)
Word :: struct {
    start: int,
    length: int,        // with the space that ends the word, 0 for a new line
    width: f32,
}

// The next word of a text from `position`, or false at the end. A word ends at a space (the space is part of it) or at a new line
// (which is a word of length 0). Words are measured when they are needed: there is no cache.
@(private)
textNextWord :: proc(ctx: ^Context, text: string, position: int, config: ^TextConfig, space_width: f32) -> (word: Word, position_after: int, ok: bool) {
    if position >= len(text) { return {}, position, false }
    end: int = position
    for end < len(text) && text[end] != ' ' && text[end] != '\n' {
        end += 1
    }
    measured: f32 = 0
    if end > position {
        measured = textPieceWidth(ctx, text[position:end], config)
    }
    if end >= len(text) {
        return {start = position, length = end - position, width = measured}, end, true
    }
    if text[end] == ' ' {
        return {start = position, length = end - position + 1, width = measured + space_width}, end + 1, true
    }
    // a new line: the text before it first (as a word without the end), the new line itself next time
    if end > position {
        return {start = position, length = end - position, width = measured}, end, true
    }
    return {start = end + 1, length = 0, width = 0}, end + 1, true
}

// What a space takes between two words. A measure of " " alone leaves out the spacing that a font puts between letters (and a word that is measured alone
// loses the spacing after its last letter too), so a line that is the sum of its words came out a few percent narrower than it is drawn and ran over the
// edge of its container. The difference with two letters around the space is what it really adds.
@(private)
textSpaceWidth :: proc(ctx: ^Context, config: ^TextConfig) -> f32 {
    font_size: f32 = config.font_size
    letter: f32 = measureText(ctx, "A", font_size).x
    return larger(measureText(ctx, "A A", font_size).x - 2 * letter, measureText(ctx, " ", font_size).x) + config.letter_spacing
}

// How a text measures as one line (the longest line when it has new lines), and the width of its longest word
@(private)
textMeasure :: proc(ctx: ^Context, text: string, config: ^TextConfig) -> (preferred: Vec2, min_width: f32, newlines: bool) {
    if ctx.measure == nil {
        ctx.problems += {.NO_MEASURE}
        return {}, 0, false
    }
    if config.kind == .PART_TEXT && config.wrap == .NONE && strings.index_byte(text, '\n') < 0 {
        // a label of a widget is never broken: measured as the one piece it is drawn as
        preferred = measureText(ctx, text, config.font_size)
        if config.letter_spacing != 0 { preferred.x = textPieceWidth(ctx, text, config) }
        return preferred, preferred.x, false
    }
    space_width: f32 = textSpaceWidth(ctx, config)
    line_width: f32 = 0
    widest: f32 = 0
    height: f32 = measureText(ctx, "A", config.font_size).y
    position: int = 0
    for {
        word, next, ok := textNextWord(ctx, text, position, config, space_width)
        if !ok { break }
        position = next
        if word.length == 0 {
            newlines = true
            widest = larger(widest, line_width)
            line_width = 0
            continue
        }
        // the space at the end of a word does not count for the longest word
        word_width: f32 = word.width
        if text[word.start + word.length - 1] == ' ' { word_width -= space_width }
        min_width = larger(min_width, word_width)
        line_width += word.width
    }
    widest = larger(widest, line_width)
    return {widest, height}, min_width, newlines
}

// ------------------------------------------------------------------------------------------------------------------------
// The calculation of the frame: sizes, text lines, positions, commands

// What the margin of an element takes, both sides together
@(private)
marginOf :: #force_inline proc(element: ^Element) -> Vec2 {
    margin: ^Padding = &element.decl.layout.margin
    return {margin.left + margin.right, margin.top + margin.bottom}
}

@(private)
marginAxis :: #force_inline proc(element: ^Element, x_axis: bool) -> f32 {
    margin: ^Padding = &element.decl.layout.margin
    return margin.left + margin.right if x_axis else margin.top + margin.bottom
}

// The size a text is declared with is all zero: FIT
@(private)
sizingOf :: #force_inline proc(element: ^Element, x_axis: bool) -> ^SizingAxis {
    return &element.decl.layout.size.width if x_axis else &element.decl.layout.size.height
}

@(private)
sizeAxisOf :: #force_inline proc(element: ^Element, x_axis: bool) -> ^f32 {
    return &element.size.x if x_axis else &element.size.y
}

// A percent of `room`, inside of its limits: `rest` is kept free first, so the minimum wins in a room that is too small for both
@(private)
percentSize :: proc(sizing: ^SizingAxis, room: f32) -> f32 {
    return larger(smaller(room * sizing.percent, room - sizing.rest), sizing.min)
}

// max and min of numbers that are numbers: the ones of Odin look for NaN each time, which is three more instructions in every comparison of the layout
@(private)
larger :: #force_inline proc(a: f32, b: f32) -> f32 { return a if a > b else b }

@(private)
smaller :: #force_inline proc(a: f32, b: f32) -> f32 { return a if a < b else b }

@(private)
floatEqual :: proc(a: f32, b: f32) -> bool {
    return abs(a - b) < LAYOUT_EPSILON
}

// Too much content (`missing` is below zero): shrinks what may shrink, the biggest first. The order of `resizable` is lost.
@(private)
roomTake :: proc(ctx: ^Context, resizable: []i32, missing: f32, $X_AXIS: bool) {
    to_distribute: f32 = missing
    resizable_count: int = len(resizable)
    for to_distribute < -LAYOUT_EPSILON && resizable_count > 0 {
        // the elements that give way first: the lowest shrink number among those that can still shrink
        first_group: i8 = 127
        for i in 0 ..< resizable_count {
            first_group = min(first_group, sizingOf(&ctx.elements[resizable[i]], X_AXIS).shrink)
        }
        largest: f32 = 0
        second_largest: f32 = 0
        to_add: f32 = to_distribute
        group_count: int = 0
        for i in 0 ..< resizable_count {
            if sizingOf(&ctx.elements[resizable[i]], X_AXIS).shrink != first_group { continue }
            group_count += 1
            child_size: f32 = sizeAxisOf(&ctx.elements[resizable[i]], X_AXIS)^
            if floatEqual(child_size, largest) { continue }
            if child_size > largest {
                second_largest = largest
                largest = child_size
            }
            if child_size < largest {
                second_largest = larger(second_largest, child_size)
                to_add = second_largest - largest
            }
        }
        to_add = larger(to_add, to_distribute / f32(group_count))
        for i := 0; i < resizable_count; i += 1 {
            child: ^Element = &ctx.elements[resizable[i]]
            if sizingOf(child, X_AXIS).shrink != first_group { continue }
            size: ^f32 = sizeAxisOf(child, X_AXIS)
            min_size: f32 = child.min_size.x if X_AXIS else child.min_size.y
            previous: f32 = size^
            if floatEqual(size^, largest) {
                size^ += to_add
                if size^ <= min_size {
                    size^ = min_size
                    resizable_count -= 1
                    resizable[i] = resizable[resizable_count]
                    i -= 1
                }
                to_distribute -= size^ - previous
            }
        }
    }
}

// Room that is left goes to the children that grow
@(private)
roomGive :: proc(ctx: ^Context, resizable: []i32, room: f32, $X_AXIS: bool) {
    to_distribute: f32 = room
    resizable_count: int = len(resizable)
    // room left: the smallest grow elements grow first, until all are even or at their max
    for i := 0; i < resizable_count; i += 1 {
        if sizingOf(&ctx.elements[resizable[i]], X_AXIS).kind != .GROW {
            resizable_count -= 1
            resizable[i] = resizable[resizable_count]
            i -= 1
        }
    }
    for to_distribute > LAYOUT_EPSILON && resizable_count > 0 {
        smallest: f32 = INFINITE
        second_smallest: f32 = INFINITE
        to_add: f32 = to_distribute
        for i in 0 ..< resizable_count {
            child_size: f32 = sizeAxisOf(&ctx.elements[resizable[i]], X_AXIS)^
            if floatEqual(child_size, smallest) { continue }
            if child_size < smallest {
                second_smallest = smallest
                smallest = child_size
            }
            if child_size > smallest {
                second_smallest = smaller(second_smallest, child_size)
                to_add = second_smallest - smallest
            }
        }
        to_add = smaller(to_add, to_distribute / f32(resizable_count))
        for i := 0; i < resizable_count; i += 1 {
            child: ^Element = &ctx.elements[resizable[i]]
            size: ^f32 = sizeAxisOf(child, X_AXIS)
            max_size: f32 = sizingOf(child, X_AXIS).max
            previous: f32 = size^
            if floatEqual(size^, smallest) {
                size^ += to_add
                if size^ >= max_size {
                    size^ = max_size
                    resizable_count -= 1
                    resizable[i] = resizable[resizable_count]
                    i -= 1
                }
                to_distribute -= size^ - previous
            }
        }
    }
}

// Does a child take all the room across the direction of its parent, without growing by its own size?
@(private)
stretches :: #force_inline proc(parent: ^Layout, child: ^Element, x_axis: bool) -> bool {
    layout: ^Layout = &child.decl.layout
    if layout.align_self != .STRETCH && !(parent.stretch && layout.align_self == .AUTO) { return false }
    return sizingOf(child, x_axis).kind == .FIT && layout.auto_margin & ({.LEFT, .RIGHT} if x_axis else {.TOP, .BOTTOM}) == {}
}

// A child out of the flow: what grows or is a percent takes the size of the parent
@(private)
sizeAbsolute :: proc(child: ^Element, parent_size: f32, $X_AXIS: bool) {
    sizing: ^SizingAxis = sizingOf(child, X_AXIS)
    size: ^f32 = sizeAxisOf(child, X_AXIS)
    #partial switch sizing.kind {
    case .GROW: size^ = larger(smaller(parent_size - marginAxis(child, X_AXIS), sizing.max), child.min_size.x if X_AXIS else child.min_size.y)
    case .PERCENT: size^ = percentSize(sizing, parent_size)
    }
    aspectUpdate(child)
}

// The widths in a row that wraps: which child starts a line is decided by what each asks for, then every line shares its own room
@(private)
sizeLinesX :: proc(ctx: ^Context, parent: ^Element, children: []i32, parent_size: f32) {
    layout: ^Layout = &parent.decl.layout
    room: f32 = parent_size - layout.padding.left - layout.padding.right
    clips: bool = parent.decl.clip.horizontal && !parent.decl.clip.cut
    resizable: []i32 = ctx.scratch
    resizable_count, grow_count, line_count: int
    used: f32
    line_end :: proc(ctx: ^Context, resizable: []i32, grow_count: int, room: f32, clips: bool) {
        if room < 0 && !clips { roomTake(ctx, resizable, room, true) } else if room > 0 && grow_count > 0 { roomGive(ctx, resizable, room, true) }
    }
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { sizeAbsolute(child, parent_size, true); continue }
        sizing: ^SizingAxis = &child.decl.layout.size.width
        #partial switch sizing.kind {
        case .PERCENT:
            // of a line that is full of such parts and the gaps between them
            child.size.x = larger(larger(smaller((room + layout.gap) * sizing.percent - layout.gap, room - sizing.rest), sizing.min), 0)
            aspectUpdate(child)
        case .GROW: if sizing.min > 0 { child.size.x = child.min_size.x }
        }
        width: f32 = child.size.x + marginOf(child).x
        if line_count > 0 && used + layout.gap + width > room + LAYOUT_EPSILON {
            line_end(ctx, resizable[:resizable_count], grow_count, room - used, clips)
            resizable_count, grow_count, line_count, used = 0, 0, 0, 0
        }
        child.line_start = line_count == 0
        used += width if line_count == 0 else layout.gap + width
        line_count += 1
        if sizing.kind != .PERCENT && sizing.kind != .FIXED && (!child.is_text || child.breaks) {
            resizable[resizable_count] = child_index
            resizable_count += 1
        }
        if sizing.kind == .GROW { grow_count += 1 }
    }
    line_end(ctx, resizable[:resizable_count], grow_count, room - used, clips)
}

// The room between two lines of a container that wraps
@(private)
lineGap :: #force_inline proc(layout: ^Layout) -> f32 { return layout.gap if layout.line_gap == 0 else larger(layout.line_gap, 0) }

// How high the lines of a row that wraps are together with the gaps. Each line keeps its height at its first child.
@(private)
linesHeight :: proc(ctx: ^Context, layout: ^Layout, children: []i32) -> (height: f32, count: int) {
    first: ^Element
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        if child.line_start || first == nil {
            if first != nil { height += first.line_size + lineGap(layout) }
            first = child
            first.line_size = 0
            count += 1
        }
        first.line_size = larger(first.line_size, child.size.y + marginOf(child).y)
    }
    if first != nil { height += first.line_size }
    return
}

// How big the lines of a column that wraps are when it is `room` high: their widths together with the gaps, and the height of the highest
@(private)
columnsMeasure :: proc(ctx: ^Context, layout: ^Layout, children: []i32, room: f32) -> (size: Vec2) {
    used, width: f32
    count: int
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        outer: Vec2 = child.size + marginOf(child)
        if count > 0 && used + layout.gap + outer.y > room + LAYOUT_EPSILON {
            size.x += width + lineGap(layout)
            used, width, count = 0, 0, 0
        }
        used += outer.y if count == 0 else layout.gap + outer.y
        width = larger(width, outer.x)
        size.y = larger(size.y, used)
        count += 1
    }
    size.x += width
    return
}

// What each line gets of the room that all of them leave of the container. Only lines that stretch take it, `align_lines` places the others.
@(private)
linesStretch :: #force_inline proc(layout: ^Layout, free: f32, count: int) -> f32 { return larger(free, 0) / f32(count) if layout.align_lines == .STRETCH && count > 0 else 0 }

// The heights in a row that wraps: what the lines leave of the container is shared by them, and what grows is as high as its line
@(private)
sizeLinesY :: proc(ctx: ^Context, parent: ^Element, children: []i32, parent_size: f32) {
    layout: ^Layout = &parent.decl.layout
    room: f32 = parent_size - layout.padding.top - layout.padding.bottom
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { sizeAbsolute(child, parent_size, false); continue }
        if child.decl.layout.size.height.kind == .PERCENT {
            child.size.y = larger(percentSize(&child.decl.layout.size.height, room), 0)
            aspectUpdate(child)
        }
    }
    height, count := linesHeight(ctx, layout, children)
    share: f32 = linesStretch(layout, room - height, count)
    line: f32
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        if child.line_start {
            child.line_size += share
            line = child.line_size
        }
        sizing: ^SizingAxis = &child.decl.layout.size.height
        if sizing.kind == .GROW || stretches(layout, child, false) {
            // (a text has no limits)
            child.size.y = larger(smaller(line - marginOf(child).y, INFINITE if child.is_text else sizing.max), child.min_size.y)
        }
    }
}

// The lines of a column that wraps stand side by side. Where one ends is known only now, with the heights of the texts, and by then the widths are done: every child had the width of its content.
// What is as wide as its line gets that width here, and what is in it is sized once more.
@(private)
sizeColumnsY :: proc(ctx: ^Context, parent: ^Element, children: []i32, parent_size: f32) {
    layout: ^Layout = &parent.decl.layout
    room: f32 = parent_size - layout.padding.top - layout.padding.bottom
    resizable: []i32 = ctx.scratch
    resizable_count, grow_count, line_count, count: int
    used, width: f32
    line_end :: proc(ctx: ^Context, resizable: []i32, grow_count: int, room: f32, clips: bool) {
        if room < 0 && !clips { roomTake(ctx, resizable, room, false) } else if room > 0 && grow_count > 0 { roomGive(ctx, resizable, room, false) }
    }
    clips: bool = parent.decl.clip.vertical && !parent.decl.clip.cut
    first: ^Element
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { sizeAbsolute(child, parent_size, false); continue }
        sizing: ^SizingAxis = &child.decl.layout.size.height
        if sizing.kind == .PERCENT {
            // of a line with its gaps, as in a row
            child.size.y = larger(larger(smaller((room + layout.gap) * sizing.percent - layout.gap, room - sizing.rest), sizing.min), 0)
            aspectUpdate(child)
        }
        margin: Vec2 = marginOf(child)
        height: f32 = child.size.y + margin.y
        if line_count > 0 && used + layout.gap + height > room + LAYOUT_EPSILON {
            line_end(ctx, resizable[:resizable_count], grow_count, room - used, clips)
            resizable_count, grow_count, line_count, used = 0, 0, 0, 0
        }
        child.line_start = line_count == 0
        if child.line_start {
            if first != nil { width += first.line_size + lineGap(layout) }
            first = child
            first.line_size = 0
            count += 1
        }
        first.line_size = larger(first.line_size, child.size.x + margin.x)
        used += height if line_count == 0 else layout.gap + height
        line_count += 1
        if sizing.kind != .PERCENT && sizing.kind != .FIXED && (!child.is_text || child.breaks) {
            resizable[resizable_count] = child_index
            resizable_count += 1
        }
        if sizing.kind == .GROW { grow_count += 1 }
    }
    if first == nil { return }
    width += first.line_size
    line_end(ctx, resizable[:resizable_count], grow_count, room - used, clips)

    zoomed: bool = parent.decl.zoom > 0 && parent.decl.zoom != 1
    room_across: f32 = (parent.size.x / parent.decl.zoom if zoomed else parent.size.x) - layout.padding.left - layout.padding.right
    share: f32 = linesStretch(layout, room_across - width, count)
    line: f32
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        if child.line_start {
            child.line_size += share
            line = child.line_size
        }
        sizing: ^SizingAxis = &child.decl.layout.size.width
        if sizing.kind != .GROW && !stretches(layout, child, true) { continue }
        // (a text has no limits)
        wide: f32 = larger(smaller(line - marginOf(child).x, INFINITE if child.is_text else sizing.max), child.min_size.x)
        if wide == child.size.x { continue }
        child.size.x = wide
        if !child.is_text && child.children_count > 0 { sizeChildren(ctx, child_index, true) }
    }
}

// Sizes the children of `parent_index` along one axis and then the children of those: fit stays, percent takes its part, grow takes the
// rest, and when there is too little room everything that may shrink does (the biggest first)
@(private)
sizeChildren :: proc(ctx: ^Context, parent_index: i32, $X_AXIS: bool) {
    parent: ^Element = &ctx.elements[parent_index]
    layout: ^Layout = &parent.decl.layout
    count: int = int(parent.children_count)
    children: []i32 = ctx.children[parent.children_start:int(parent.children_start) + count]

    parent_size: f32 = sizeAxisOf(parent, X_AXIS)^
    if parent.decl.zoom > 0 && parent.decl.zoom != 1 { parent_size /= parent.decl.zoom }      // the children of a zoomed container have its size in logical units
    if layout.wrap {
        row: bool = layout.direction == .LEFT_TO_RIGHT
        // (the widths of a column that wraps are the ones of any column, but for what is as wide as its line: `hugs`)
        if !X_AXIS || row {
            if X_AXIS { sizeLinesX(ctx, parent, children, parent_size) } else if row { sizeLinesY(ctx, parent, children, parent_size) } else { sizeColumnsY(ctx, parent, children, parent_size) }
            sizeDeeper(ctx, children, X_AXIS)
            return
        }
    }
    hugs: bool = layout.wrap
    padding: f32 = layout.padding.left + layout.padding.right if X_AXIS else layout.padding.top + layout.padding.bottom
    inner_content: f32 = 0
    padding_and_gaps: f32 = padding
    along_axis: bool = (X_AXIS && layout.direction == .LEFT_TO_RIGHT) || (!X_AXIS && layout.direction == .TOP_TO_BOTTOM)
    clips_axis: bool = !parent.decl.clip.cut && ((X_AXIS && parent.decl.clip.horizontal) || (!X_AXIS && parent.decl.clip.vertical))
    grow_count: int = 0
    percent_count: int = 0
    margins: f32 = 0                // along the axis
    resizable: []i32 = ctx.scratch
    resizable_count: int = 0
    first: bool = true

    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        sizing: ^SizingAxis = sizingOf(child, X_AXIS)
        if child.decl.absolute.enabled {
            sizeAbsolute(child, parent_size, X_AXIS)
            continue
        }
        child_size: f32 = sizeAxisOf(child, X_AXIS)^
        margin: f32 = marginAxis(child, X_AXIS)
        if sizing.kind != .PERCENT && sizing.kind != .FIXED && (!child.is_text || child.breaks || (!along_axis && stretches(layout, child, X_AXIS))) && !(along_axis && child.decl.layout.aside && sizing.kind != .GROW) {
            resizable[resizable_count] = child_index
            resizable_count += 1
        }
        if along_axis {
            inner_content += margin if sizing.kind == .PERCENT else child_size + margin
            margins += margin
            if sizing.kind == .GROW { grow_count += 1 }
            if !first {
                inner_content += layout.gap
                padding_and_gaps += layout.gap
            }
        } else {
            inner_content = larger(child_size + margin, inner_content)
        }
        if sizing.kind == .PERCENT { percent_count += 1 }
        first = false
    }

    // percentages of what is inside, the margins not taken off first (as in CSS). When the parts and the margins are more than there is, the parts get smaller together.
    fitting: f32 = 1
    if along_axis && margins > 0 && percent_count > 0 {
        parts: f32 = 0
        for child_index in children {
            child: ^Element = &ctx.elements[child_index]
            sizing: ^SizingAxis = sizingOf(child, X_AXIS)
            if !child.decl.absolute.enabled && sizing.kind == .PERCENT { parts += percentSize(sizing, parent_size - padding_and_gaps) }
        }
        room: f32 = larger(parent_size - padding_and_gaps - margins, 0)
        if parts > room { fitting = room / parts }
    }
    for child_index in (children if percent_count > 0 else nil) {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        sizing: ^SizingAxis = sizingOf(child, X_AXIS)
        if sizing.kind == .PERCENT {
            size: ^f32 = sizeAxisOf(child, X_AXIS)
            size^ = percentSize(sizing, parent_size - padding_and_gaps)
            if along_axis {
                if fitting < 1 { size^ = larger(size^ * fitting, sizing.min) }
                inner_content += size^
            } else if margin := marginAxis(child, X_AXIS); margin > 0 {
                size^ = larger(larger(smaller(size^, parent_size - padding - margin), sizing.min), 0)
            }
            aspectUpdate(child)
        }
    }

    if along_axis {
        to_distribute: f32 = parent_size - padding - inner_content
        if to_distribute < 0 {
            // too much content: shrink what may shrink, the biggest first. A clipping container lets its content be bigger.
            if !clips_axis {
                roomTake(ctx, resizable[:resizable_count], to_distribute, X_AXIS)
            }
        } else if to_distribute > 0 && grow_count > 0 {
            roomGive(ctx, resizable[:resizable_count], to_distribute, X_AXIS)
        }
    } else {
        // across the layout direction: grow takes all the room, everything stays inside (a clipping container may be exceeded)
        for i in 0 ..< resizable_count {
            child: ^Element = &ctx.elements[resizable[i]]
            sizing: ^SizingAxis = sizingOf(child, X_AXIS)
            min_size: f32 = child.min_size.x if X_AXIS else child.min_size.y
            size: ^f32 = sizeAxisOf(child, X_AXIS)
            max_size: f32 = parent_size - padding
            if clips_axis { max_size = larger(max_size, inner_content) }
            max_size -= marginAxis(child, X_AXIS)
            if hugs {
                // as wide as its content until the lines are known
            } else if sizing.kind == .GROW {
                size^ = smaller(max_size, sizing.max)
            } else if stretches(layout, child, X_AXIS) {
                // (a text has no limits)
                size^ = max_size if child.is_text else smaller(max_size, sizing.max)
            }
            size^ = larger(min_size, smaller(size^, max_size))
        }
    }

    sizeDeeper(ctx, children, X_AXIS)
}

@(private)
sizeDeeper :: #force_inline proc(ctx: ^Context, children: []i32, $X_AXIS: bool) {
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if !child.is_text && child.children_count > 0 {
            sizeChildren(ctx, child_index, X_AXIS)
        }
    }
}

// All the roots along one axis: a floating root first takes the size of the element it is attached to when it grows or has a percent
@(private)
sizeAxis :: proc(ctx: ^Context, $X_AXIS: bool) {
    for r in 0 ..< ctx.root_count {
        root: Root = ctx.roots[r]
        element: ^Element = &ctx.elements[root.element]
        sizing: ^SizingAxis = sizingOf(element, X_AXIS)
        size: ^f32 = sizeAxisOf(element, X_AXIS)
        if element.decl.floating.attach_to != .NONE && root.parent >= 0 {
            parent_size: f32 = sizeAxisOf(&ctx.elements[root.parent], X_AXIS)^
            #partial switch sizing.kind {
            case .GROW: size^ = parent_size
            case .PERCENT: size^ = percentSize(sizing, parent_size)
            }
        }
        if sizing.kind != .PERCENT {
            size^ = smaller(larger(size^, sizing.min), sizing.max)
        }
        sizeChildren(ctx, root.element, X_AXIS)
    }
}

// Breaks the text elements into lines for the width they got, and grows their height to the lines
@(private)
textWrapAll :: proc(ctx: ^Context) {
    for i in 0 ..< ctx.element_count {
        element: ^Element = &ctx.elements[i]
        if !element.is_text { continue }
        data: ^TextData = &element.text
        config: ^TextConfig = &data.config
        data.line_start = i32(ctx.line_count)
        data.line_count = 0
        line_height: f32 = config.line_height if config.line_height > 0 else data.preferred.y

        if config.wrap != .TRUNCATE && !data.contains_newlines && data.preferred.x <= element.size.x + LAYOUT_EPSILON {
            if ctx.line_count < len(ctx.lines) {
                ctx.lines[ctx.line_count] = {start = 0, length = i32(len(data.text)), width = data.preferred.x}
                ctx.line_count += 1
                data.line_count = 1
            } else {
                ctx.problems += {.LINES_FULL}
            }
            element.size.y = line_height
            continue
        }

        // from here on it is measured
        ctx.measure_tags = element.decl.draw.tags
        defer ctx.measure_tags = {}
        if config.wrap == .TRUNCATE {
            textTruncate(ctx, element)
            continue
        }

        space_width: f32 = textSpaceWidth(ctx, config)
        line_width: f32 = 0
        line_length: int = 0
        line_start: int = 0
        position: int = 0
        word, next, has_word := textNextWord(ctx, data.text, 0, config, space_width)
        position = next
        for has_word {
            if ctx.line_count >= len(ctx.lines) {
                ctx.problems += {.LINES_FULL}
                break
            }
            if line_length == 0 && line_width + word.width > element.size.x {
                // one word that is wider than the line: shown anyway
                textAddLine(ctx, data, word.start, word.length, word.width)
                line_start = word.start + word.length
                word, next, has_word = textNextWord(ctx, data.text, position, config, space_width)
                position = next
            } else if word.length == 0 || line_width + word.width > element.size.x {
                // the line is full (or ends with a new line): written without the space at its end
                final_space: bool = line_length > 0 && data.text[line_start + line_length - 1] == ' '
                textAddLine(ctx, data, line_start, line_length - (1 if final_space else 0), line_width - (space_width if final_space else 0))
                line_start = word.start
                if line_length == 0 || word.length == 0 {
                    word, next, has_word = textNextWord(ctx, data.text, position, config, space_width)
                    position = next
                }
                line_width = 0
                line_length = 0
            } else {
                line_width += word.width
                line_length += word.length
                word, next, has_word = textNextWord(ctx, data.text, position, config, space_width)
                position = next
            }
        }
        if line_length > 0 && ctx.line_count < len(ctx.lines) {
            textAddLine(ctx, data, line_start, line_length, line_width)
        }
        element.size.y = line_height * f32(data.line_count)
    }
}

// A text that is wider than its element gets one line: as much of its start as fits with "..." after it. The container of the text (when it has an id) is
// told that it is truncated, so that it can show the whole text in a tooltip.
@(private)
textTruncate :: proc(ctx: ^Context, element: ^Element) {
    data: ^TextData = &element.text
    config: ^TextConfig = &data.config
    element.size.y = config.line_height if config.line_height > 0 else data.preferred.y
    fits: bool = data.preferred.x <= element.size.x + LAYOUT_EPSILON
    line: TextLine = {start = 0, length = i32(len(data.text)), width = data.preferred.x}
    if !fits {
        dots: f32 = textPieceWidth(ctx, "...", config)
        end: int = len(data.text)
        for end > 0 {
            // one character less (a character is one rune: a UTF-8 continuation byte is not the start of one)
            end -= 1
            for end > 0 && data.text[end] & 0xC0 == 0x80 { end -= 1 }
            if textPieceWidth(ctx, data.text[:end], config) + dots <= element.size.x { break }
        }
        line = {start = 0, length = i32(end), width = textPieceWidth(ctx, data.text[:end], config) + dots, ellipsis = true}
    }
    data.line_start = i32(ctx.line_count)
    data.line_count = 0
    if ctx.line_count < len(ctx.lines) {
        ctx.lines[ctx.line_count] = line
        ctx.line_count += 1
        data.line_count = 1
    } else {
        ctx.problems += {.LINES_FULL}
    }
    if element.parent >= 0 {
        state: ^WidgetState = stateFind(ctx, ctx.elements[element.parent].id)
        if state != nil { state.open = !fits }
    }
}

@(private)
textAddLine :: proc(ctx: ^Context, data: ^TextData, start: int, length: int, width: f32) {
    if ctx.line_count >= len(ctx.lines) { return }
    ctx.lines[ctx.line_count] = {start = i32(start), length = i32(max(length, 0)), width = width}
    ctx.line_count += 1
    data.line_count += 1
}

// After text is wrapped and aspect ratios are scaled the heights of the parents have to follow
@(private)
heightsPropagate :: proc(ctx: ^Context, index: i32) {
    element: ^Element = &ctx.elements[index]
    if element.is_text || element.children_count == 0 { return }
    count: int = int(element.children_count)
    children: []i32 = ctx.children[element.children_start:int(element.children_start) + count]
    for child_index in children {
        if ctx.elements[child_index].children_count > 0 { heightsPropagate(ctx, child_index) }
    }
    layout: ^Layout = &element.decl.layout
    padding_y: f32 = layout.padding.top + layout.padding.bottom
    if layout.wrap && layout.direction == .LEFT_TO_RIGHT {
        lines, _ := linesHeight(ctx, layout, children)
        element.size.y = smaller(larger(lines + padding_y, layout.size.height.min), layout.size.height.max)
        // the lines are known only now: it does not get lower than they are
        if !element.decl.clip.vertical { element.min_size.y = element.size.y }
    } else if layout.direction == .LEFT_TO_RIGHT {
        if element.flow_count == 0 { return }
        height: f32 = element.size.y
        for child_index in children {
            child: ^Element = &ctx.elements[child_index]
            if child.decl.absolute.enabled { continue }
            height = larger(child.size.y + marginAxis(child, false) + padding_y, height)
        }
        element.size.y = smaller(larger(height, layout.size.height.min), layout.size.height.max)
    } else {
        content: f32 = padding_y
        highest: f32
        flow_count: int
        for child_index in children {
            if ctx.elements[child_index].decl.absolute.enabled { continue }
            height: f32 = ctx.elements[child_index].size.y + marginAxis(&ctx.elements[child_index], false)
            content += height
            highest = larger(highest, height)
            flow_count += 1
        }
        content += f32(max(flow_count - 1, 0)) * layout.gap
        // with a greatest height it is as high as the highest of its lines
        if layout.wrap && layout.size.height.kind == .FIT && content > layout.size.height.max {
            content = columnsMeasure(ctx, layout, children, layout.size.height.max - padding_y).y + padding_y
        }
        element.size.y = smaller(larger(content, layout.size.height.min), layout.size.height.max)
        // one that wraps gets as low as its highest child, which is known only now
        if layout.wrap && !element.decl.clip.vertical { element.min_size.y = smaller(larger(element.min_size.y, highest + padding_y), element.size.y) }
    }
}

@(private)
attachFactor :: proc(point: AttachPoint) -> Vec2 {
    switch point {
    case .LEFT_TOP: return {0, 0}
    case .LEFT_CENTER: return {0, 0.5}
    case .LEFT_BOTTOM: return {0, 1}
    case .CENTER_TOP: return {0.5, 0}
    case .CENTER_CENTER: return {0.5, 0.5}
    case .CENTER_BOTTOM: return {0.5, 1}
    case .RIGHT_TOP: return {1, 0}
    case .RIGHT_CENTER: return {1, 0.5}
    case .RIGHT_BOTTOM: return {1, 1}
    }
    return {0, 0}
}

// Does everything UiEnd needs of the layout: sizes, positions, the commands and the hit boxes for the pointer of the next frame
LayoutCalculate :: proc(ctx: ^Context) {
    sizeAxis(ctx, true)
    textWrapAll(ctx)
    for i in 0 ..< (ctx.element_count if ctx.aspect_count > 0 else 0) {
        element: ^Element = &ctx.elements[i]
        if !element.is_text && element.decl.aspect_ratio != 0 {
            element.size.y = element.size.x / element.decl.aspect_ratio
            element.decl.layout.size.height.max = element.size.y
        }
    }
    for r in 0 ..< ctx.root_count {
        heightsPropagate(ctx, ctx.roots[r].element)
    }
    sizeAxis(ctx, false)
    for i in 0 ..< (ctx.element_count if ctx.aspect_count > 0 else 0) {
        element: ^Element = &ctx.elements[i]
        if !element.is_text && element.decl.aspect_ratio != 0 {
            element.size.x = element.decl.aspect_ratio * element.size.y
        }
    }

    // the layers by z index, equal ones keep the order they were declared in (insertion sort: there are only a few)
    for i in 1 ..< ctx.root_count {
        current: Root = ctx.roots[i]
        j: int = i - 1
        for j >= 0 && ctx.roots[j].effective_z > current.effective_z {
            ctx.roots[j + 1] = ctx.roots[j]
            j -= 1
        }
        ctx.roots[j + 1] = current
    }

    ctx.command_count = 0
    ctx.hit_count = 0
    ctx.placed_id, ctx.placed_state = 0, nil
    screen_rect: Rect = {0, 0, ctx.screen.x, ctx.screen.y}
    for r in 0 ..< ctx.root_count {
        root: Root = ctx.roots[r]
        element: ^Element = &ctx.elements[root.element]
        position: Vec2 = {}
        clip_rect: Rect = RECT_INFINITE
        transform: Transform
        if element.decl.floating.attach_to != .NONE && root.parent >= 0 {
            floating: Floating = element.decl.floating
            parent: Rect = ctx.elements[root.parent].rect
            // attached to something that is in a zoomed container (or is one): the floating element is shown zoomed too, laid out in the logical units of the container
            if parent_transform := ctx.elements[root.parent].child_transform; parent_transform.active {
                transform = parent_transform
                parent = transformRectInverse(transform, parent)
            }
            parent_factor: Vec2 = attachFactor(floating.parent_point)
            element_factor: Vec2 = attachFactor(floating.element_point)
            position = {
                parent.x + parent.z * parent_factor.x - element.size.x * element_factor.x + floating.offset.x,
                parent.y + parent.w * parent_factor.y - element.size.y * element_factor.y + floating.offset.y,
            }
            if floating.keep_inside_x && !floating.keep_inside && !transform.active {
                position.x = larger(smaller(position.x, ctx.screen.x - element.size.x), 0)
            }
            if floating.keep_inside && !transform.active {
                position = popupInside(position, element.size, parent, parent_factor, element_factor, floating.offset, ctx.screen, floating.attach_to != .ROOT)
            }
        }
        clipped: bool = false
        if transform.active { layoutCommand(ctx, {kind = .ZOOM_BEGIN, info = {rect = {transform.origin.x, transform.origin.y, transform.factor, 0}}}) }
        if root.clip >= 0 {
            clip_rect = ctx.elements[root.clip].clip_rect
            clipped = true
            if transform.active {
                // the clip of an element outside of the zoom is on the screen: in the logical units of the zoom it is the inverse
                if !ctx.elements[root.clip].transform.active { clip_rect = transformRectInverse(transform, clip_rect) }
                layoutPushClip(ctx, clip_rect)
            } else {
                layoutPushClip(ctx, RectIntersect(clip_rect, screen_rect))
            }
        }
        root_id: Id = element.id if element.decl.floating.attach_to != .NONE else 0
        placeElement(ctx, root.element, position, clip_rect, root_id, transform)
        if clipped {
            layoutPopClip(ctx)
        }
        if transform.active { layoutCommand(ctx, {kind = .ZOOM_END}) }
    }
}

@(private)
layoutPushClip :: proc(ctx: ^Context, rect: Rect) {
    layoutCommand(ctx, {kind = .CLIP_BEGIN, info = {rect = rect}})
}

@(private)
layoutPopClip :: proc(ctx: ^Context) {
    layoutCommand(ctx, {kind = .CLIP_END})
}

@(private)
layoutCommand :: proc(ctx: ^Context, #by_ptr command: Command) {
    if ctx.command_count >= len(ctx.commands) {
        ctx.problems += {.COMMANDS_FULL}
        return
    }
    ctx.commands[ctx.command_count] = command
    ctx.command_count += 1
}

// Gives the element its place and writes what the style needs to draw it, then does the same for its children
// Inside of a zoomed container the layout is in logical units: a point is shown at origin + (point - origin) * factor
@(private)
Transform :: struct {
    active: bool,
    origin: Vec2,
    factor: f32,
}

@(private)
transformRect :: proc(transform: Transform, rect: Rect) -> Rect {
    if !transform.active { return rect }
    return {
        transform.origin.x + (rect.x - transform.origin.x) * transform.factor,
        transform.origin.y + (rect.y - transform.origin.y) * transform.factor,
        rect.z * transform.factor, rect.w * transform.factor,
    }
}

@(private)
transformRectInverse :: proc(transform: Transform, rect: Rect) -> Rect {
    return {
        transform.origin.x + (rect.x - transform.origin.x) / transform.factor,
        transform.origin.y + (rect.y - transform.origin.y) / transform.factor,
        rect.z / transform.factor, rect.w / transform.factor,
    }
}

// Where the children of a line go along the direction of the layout (all children of a container that does not wrap)
@(private)
LinePlace :: struct {
    along, across: f32,     // the size of the children with their margins and the gaps
    count: int,             // the children in the flow
    autos: int,             // their margins along the direction that take the free room
    start: f32,             // the room before the first
    step: f32,              // from the end of one to the start of the next
    auto: f32,              // the room each of `autos` gets
}

// Adds up the children to the end of the line. Writes all of `line`. Inlined for a container that does not wrap: two numbers that are written and read as one right away make the processor wait.
@(private)
lineMeasure :: #force_inline proc(ctx: ^Context, layout: ^Layout, children: []i32, line: ^LinePlace, $WRAPS: bool) {
    row: bool = layout.direction == .LEFT_TO_RIGHT
    ends: PartEdges = {.LEFT, .RIGHT} if row else {.TOP, .BOTTOM}
    along, across: f32
    count, autos: int
    for child_index in children {
        child: ^Element = &ctx.elements[child_index]
        if child.decl.absolute.enabled { continue }
        if WRAPS && child.line_start && count > 0 { break }
        margin: Vec2 = marginOf(child)
        if row {
            along += child.size.x + margin.x
            across = larger(across, child.size.y + margin.y)
        } else {
            along += child.size.y + margin.y
            across = larger(across, child.size.x + margin.x)
        }
        count += 1
        if child.decl.layout.auto_margin != {} { autos += card(child.decl.layout.auto_margin & ends) }
    }
    along += f32(max(count - 1, 0)) * layout.gap
    line.count, line.autos = count, autos
    line.start, line.step, line.auto = 0, 0, 0
    line.along, line.across = along, across
}

// Shares what the line leaves of `room`: the margins that are auto take it first, then the spread, then the alignment moves all of them
@(private)
lineShare :: proc(line: ^LinePlace, layout: ^Layout, room: f32, is_part: bool) {
    row: bool = layout.direction == .LEFT_TO_RIGHT
    extra: f32 = room - line.along
    line.step = layout.gap
    if line.autos > 0 && extra > 0 {
        line.auto = extra / f32(line.autos)
        return
    }
    if layout.spread != .NONE {
        if extra <= 0 || line.count == 0 { return }
        switch layout.spread {
        case .NONE:
        case .BETWEEN: if line.count > 1 { line.step += extra / f32(line.count - 1) }
        case .AROUND:
            line.step += extra / f32(line.count)
            line.start = extra / f32(line.count) * 0.5
        case .EVENLY:
            line.step += extra / f32(line.count + 1)
            line.start = extra / f32(line.count + 1)
        }
        return
    }
    centered: bool = layout.align.x == .CENTER if row else layout.align.y == .CENTER
    at_end: bool = layout.align.x == .RIGHT if row else layout.align.y == .BOTTOM
    if centered { line.start = extra * 0.5 if is_part else larger(extra * 0.5, 0) } else if at_end { line.start = larger(extra, 0) }
}

// Where the first line of a container that wraps starts, and what is between two of them besides the gap. `free`: what the lines leave of the container.
@(private)
linesPlace :: proc(layout: ^Layout, free: f32, count: int) -> (start: f32, step: f32) {
    if free <= 0 || count == 0 { return }
    switch layout.align_lines {
    case .STRETCH, .START:
    case .CENTER: start = free * 0.5
    case .END: start = free
    case .BETWEEN: if count > 1 { step = free / f32(count - 1) }
    case .AROUND:
        step = free / f32(count)
        start = step * 0.5
    case .EVENLY:
        step = free / f32(count + 1)
        start = step
    }
    return
}

// The part of the free room that is before an element with margins that take it
@(private)
autoPart :: proc(before: bool, after: bool) -> f32 { return 0.5 if before && after else (1 if before else 0) }

@(private)
placeElement :: proc(ctx: ^Context, index: i32, position: Vec2, clip_rect: Rect, root_id: Id, transform: Transform) {
    element: ^Element = &ctx.elements[index]
    rect: Rect = {position.x, position.y, element.size.x, element.size.y}
    screen_rect: Rect = {0, 0, ctx.screen.x, ctx.screen.y}
    element.rect = transformRect(transform, rect)
    element.clip_rect = clip_rect
    // (the declaration left them at zero)
    if transform.active { element.transform, element.child_transform = transform, transform }

    if element.is_text {
        textCommands(ctx, element, rect, clip_rect, transform)
        return
    }

    layout: ^Layout = &element.decl.layout
    if layout.fade != 0 { layoutCommand(ctx, {kind = .FADE_BEGIN, info = {value = 1 - layout.fade}}) }
    defer if layout.fade != 0 { layoutCommand(ctx, {kind = .FADE_END}) }
    clips: bool = element.decl.clip.horizontal || element.decl.clip.vertical
    own_clip: Rect = clip_rect
    if clips {
        // a container that clips only one way keeps the other way open
        limit: Rect = rect
        if !element.decl.clip.horizontal { limit.x = RECT_INFINITE.x; limit.z = INFINITE }
        if !element.decl.clip.vertical { limit.y = RECT_INFINITE.y; limit.w = INFINITE }
        own_clip = RectIntersect(clip_rect, limit)
        element.clip_rect = own_clip
    }
    // a floating element is bigger than its content by `expand`: the children stay where they are
    shown: Rect = rect
    floating: ^Floating = &element.decl.floating
    if floating.attach_to != .NONE {
        shown = {rect.x - floating.expand.x, rect.y - floating.expand.y, rect.z + floating.expand.x * 2, rect.w + floating.expand.y * 2}
        element.rect = transformRect(transform, shown)
    }
    shown_screen: Rect = transformRect(transform, shown)
    clip_screen: Rect = transformRect(transform, own_clip)

    // hit box for the pointer of the next frame
    kinds: HitKinds = element.decl.hit
    if floating.attach_to != .NONE && floating.capture { kinds += {.BLOCKER} }
    if kinds != {} && ctx.hit_count < len(ctx.hits) {
        // a small control that is drawn as it is (a swatch, a knob, a fader) takes a finger from as far as a finger is big
        if ctx.tap_height > 0 && .INTERACTIVE in kinds { shown_screen = touchHitGrow(ctx, shown_screen, element.decl.draw.kind) }
        ctx.hits[ctx.hit_count] = {id = element.id, rect = shown_screen, clip_rect = clip_screen, kinds = kinds, cursor = element.decl.cursor, root = root_id, draw_kind = element.decl.draw.kind}
        ctx.hit_count += 1
    }

    kind: StyleKind = element.decl.draw.kind
    visible: bool = !ctx.culling || RectOverlaps(shown_screen, RectIntersect(clip_screen, {0, 0, ctx.screen.x, ctx.screen.y}))
    if clips {
        // inside of a zoom the clip is in logical units: the screen is not its limit
        layoutPushClip(ctx, own_clip if transform.active else RectIntersect(own_clip, screen_rect))
    }
    if kind != .NONE && visible {
        // written where it stays
        if ctx.command_count >= len(ctx.commands) {
            ctx.problems += {.COMMANDS_FULL}
        } else {
            command: ^Command = &ctx.commands[ctx.command_count]
            ctx.command_count += 1
            command.kind = .DRAW
            command.info = element.decl.draw
            command.info.id = element.id
            // (one by one, as they were just written)
            command.info.rect.x, command.info.rect.y, command.info.rect.z, command.info.rect.w = shown.x, shown.y, shown.z, shown.w
            drawInfoInteraction(ctx, &command.info)
        }
    }

    // a zoomed container: from here on its children are in logical units
    child_transform: Transform = transform
    child_clip: Rect = own_clip
    inner: Vec2 = element.size
    zoom_active: bool = element.decl.zoom > 0 && element.decl.zoom != 1 && !transform.active
    if zoom_active {
        child_transform = {true, {rect.x, rect.y}, element.decl.zoom}
        inner = element.size / element.decl.zoom
        child_clip = transformRectInverse(child_transform, own_clip)
        layoutCommand(ctx, {kind = .ZOOM_BEGIN, info = {rect = {rect.x, rect.y, element.decl.zoom, 0}}})
    }
    if child_transform.active { element.child_transform = child_transform }

    if element.children_count == 0 && !clips && !zoom_active {
        // a leaf (the fill of a bar, a knob, a whole widget)
        element.content_size = {layout.padding.left + layout.padding.right, layout.padding.top + layout.padding.bottom}
        stateOfPlace(ctx, element, shown_screen)
        return
    }

    // children: the alignment of the free room, then one after the other
    count: int = int(element.children_count)
    children: []i32 = ctx.children[element.children_start:int(element.children_start) + count]
    row: bool = layout.direction == .LEFT_TO_RIGHT
    wraps: bool = layout.wrap
    room: Vec2 = inner - {layout.padding.left + layout.padding.right, layout.padding.top + layout.padding.bottom}
    // parts stay in the middle of a box that is smaller than they and its padding are (a square button with an icon, the knob on the thin line of a slider); other content starts at the padding
    is_part: bool = kind == .PART_BOX || (element.id != 0 && element.decl.draw.part.owner == element.id)
    content: Vec2
    line: LinePlace
    // the lines go down from the top, in a column from the left to the right
    line_at: f32 = layout.padding.top if row else layout.padding.left
    line_room: f32 = room.y if row else room.x
    line_step: f32
    if wraps {
        along, across: f32
        line_count: int
        for child_index, i in children {
            child: ^Element = &ctx.elements[child_index]
            if child.decl.absolute.enabled || !child.line_start { continue }
            lineMeasure(ctx, layout, children[i:], &line, true)
            along = larger(along, line.along)
            across += child.line_size
            line_count += 1
        }
        line_step = lineGap(layout)
        across += f32(max(line_count - 1, 0)) * line_step
        content = {along, across} if row else {across, along}
        start, step := linesPlace(layout, line_room - across, line_count)
        line_at += start
        line_step += step
    } else {
        lineMeasure(ctx, layout, children, &line, false)
        content = {line.along, line.across} if row else {line.across, line.along}
        lineShare(&line, layout, room.x if row else room.y, is_part)
    }
    element.content_size = {content.x + layout.padding.left + layout.padding.right, content.y + layout.padding.top + layout.padding.bottom}
    stateOfPlace(ctx, element, shown_screen)

    next: Vec2 = {layout.padding.left, layout.padding.top}
    if row { next.x += line.start } else { next.y += line.start }
    first_line: bool = true
    scroll: Vec2 = element.decl.clip.offset if clips else {}
    align_all: AlignSelf = .START
    if row {
        if layout.align.y == .CENTER { align_all = .CENTER } else if layout.align.y == .BOTTOM { align_all = .END }
    } else {
        if layout.align.x == .CENTER { align_all = .CENTER } else if layout.align.x == .RIGHT { align_all = .END }
    }
    for child_index, i in children {
        child: ^Element = &ctx.elements[child_index]
        margin: Padding = child.decl.layout.margin
        margins: Vec2 = {margin.left + margin.right, margin.top + margin.bottom}
        if child.decl.absolute.enabled {
            // LEFT, CENTER, RIGHT by TOP, CENTER, BOTTOM: the free room in halves
            anchor: int = int(child.decl.absolute.anchor)
            joined: Vec2 = (inner - child.size - margins) * {f32(anchor / 3), f32(anchor % 3)} * 0.5 + {margin.left, margin.top}
            placeElement(ctx, child_index, Vec2{rect.x, rect.y} + joined + child.decl.absolute.offset + scroll, child_clip, root_id, child_transform)
            continue
        }
        if wraps && child.line_start {
            if !first_line { line_at += line_room + line_step }
            first_line = false
            line_room = child.line_size
            lineMeasure(ctx, layout, children[i:], &line, true)
            lineShare(&line, layout, room.x if row else room.y, is_part)
            if row { next.x = layout.padding.left + line.start } else { next.y = layout.padding.top + line.start }
        }
        auto_margin: PartEdges = child.decl.layout.auto_margin
        across: AlignSelf = child.decl.layout.align_self
        if across == .AUTO { across = align_all }
        // across the direction of the layout: the alignment inside of the free room
        if row {
            next.y = line_at
            around: f32 = line_room - child.size.y - margins.y
            if auto_margin & {.TOP, .BOTTOM} != {} {
                next.y += larger(around, 0) * autoPart(.TOP in auto_margin, .BOTTOM in auto_margin)
            } else {
                #partial switch across {
                case .CENTER: next.y += around * 0.5
                case .END: next.y += around
                }
            }
            if .LEFT in auto_margin { next.x += line.auto }
        } else {
            next.x = line_at
            around: f32 = line_room - child.size.x - margins.x
            if auto_margin & {.LEFT, .RIGHT} != {} {
                next.x += larger(around, 0) * autoPart(.LEFT in auto_margin, .RIGHT in auto_margin)
            } else {
                #partial switch across {
                case .CENTER: next.x += around * 0.5
                case .END: next.x += around
                }
            }
            if .TOP in auto_margin { next.y += line.auto }
        }
        child_position: Vec2 = {rect.x + next.x + margin.left + scroll.x, rect.y + next.y + margin.top + scroll.y}
        placeElement(ctx, child_index, child_position, child_clip, root_id, child_transform)
        if row {
            next.x += child.size.x + margins.x + line.step + (line.auto if .RIGHT in auto_margin else 0)
        } else {
            next.y += child.size.y + margins.y + line.step + (line.auto if .BOTTOM in auto_margin else 0)
        }
    }

    if zoom_active {
        layoutCommand(ctx, {kind = .ZOOM_END})
    }

    // a scrolling area shows how far it is scrolled, inside of its own clip
    if kind == .SCROLL_AREA && clips && element.decl.clip.vertical && visible {
        view: f32 = shown.w
        content_height: f32 = element.content_size.y
        if content_height > view + LAYOUT_EPSILON {
            width: f32 = UiScrollbarWidth(ctx)
            range: f32 = content_height - view
            bar: DrawInfo = {
                section = element.decl.draw.section,
                kind = .SCROLLBAR,
                id = element.id,
                rect = {shown.x + shown.z - width, shown.y, width, shown.w},
                value = clamp(-element.decl.clip.offset.y / range, 0, 1),
                ratio = clamp(view / content_height, 0, 1),
            }
            layoutCommand(ctx, {kind = .DRAW, info = bar})
            // the bar takes the pointer (UiScroll drags with it): a little wider than it is drawn, so it is easy to catch
            if ctx.hit_count < len(ctx.hits) {
                grab: f32 = larger(width, 14)
                place: Rect = {shown.x + shown.z - grab, shown.y, grab, shown.w}
                if ctx.tap_height > 0 {
                    // for a finger only the thumb: a tap at the right end of a row is for the row
                    thumb: f32 = clamp(larger(view * bar.ratio, width * 2), 0, view)
                    high: f32 = clamp(larger(thumb, ctx.tap_height), 0, view)
                    top: f32 = shown.y + (view - thumb) * bar.value + (thumb - high) * 0.5
                    place = {shown.x + shown.z - TOUCH_BAR_GRAB, clamp(top, shown.y, shown.y + view - high), TOUCH_BAR_GRAB, high}
                }
                ctx.hits[ctx.hit_count] = {id = scrollbarId(element.id), draw_kind = .SCROLLBAR, rect = place, clip_rect = own_clip, kinds = {.INTERACTIVE, .NO_FOCUS}, root = root_id}
                ctx.hit_count += 1
            }
        }
    }
    if clips {
        layoutPopClip(ctx)
    }
}

// The state of a widget learns where its element is
@(private)
stateOfPlace :: proc(ctx: ^Context, element: ^Element, shown: Rect) {
    state: ^WidgetState = ctx.placed_state if element.id == ctx.placed_id else stateFind(ctx, element.id)
    if state == nil { return }
    state.rect = shown
    state.content_size = element.content_size * element.transform.factor if element.transform.active else element.content_size
    state.zoom = element.child_transform.factor if element.child_transform.active else 1
}

// What the context knows of a widget that the declaration does not: the pointer, the keyboard and the fades
@(private)
drawInfoInteraction :: proc(ctx: ^Context, info: ^DrawInfo) {
    // a part looks like the widget it belongs to: hovered when that one is
    id: Id = info.part.owner if info.part.owner != 0 else info.id
    if id == 0 { return }
    if ctx.hover == id && (ctx.active == 0 || ctx.active == id) { info.flags += {.HOVERED} }
    if ctx.active == id { info.flags += {.PRESSED} }
    if ctx.focus == id { info.flags += {.FOCUSED} }
    // the parts of a widget come one after the other: its state is looked up once
    if id != ctx.placed_id { ctx.placed_id, ctx.placed_state = id, stateFind(ctx, id) }
    state: ^WidgetState = ctx.placed_state
    if state != nil {
        info.hover = state.hover
        info.press = state.press
    }
}

// A text element is one command per line
@(private)
textCommands :: proc(ctx: ^Context, element: ^Element, rect: Rect, clip_rect: Rect, transform: Transform) {
    data: ^TextData = &element.text
    visible: bool = !ctx.culling || RectOverlaps(transformRect(transform, rect), RectIntersect(transformRect(transform, clip_rect), {0, 0, ctx.screen.x, ctx.screen.y}))
    if !visible { return }
    config: ^TextConfig = &data.config
    natural_height: f32 = data.preferred.y
    line_height: f32 = config.line_height if config.line_height > 0 else natural_height
    y: f32 = (line_height - natural_height) * 0.5
    for i in 0 ..< int(data.line_count) {
        line: TextLine = ctx.lines[int(data.line_start) + i]
        if line.length == 0 {
            y += line_height
            continue
        }
        offset: f32 = rect.z - line.width
        switch config.align {
        case .LEFT: offset = 0
        case .CENTER: offset *= 0.5
        case .RIGHT:
        }
        text: string = data.text[line.start:line.start + line.length]
        flags: Flags = config.flags
        if line.ellipsis {
            text = UiFormat(ctx, "%s...", text)
            flags += {.TRUNCATED}
        }
        // the selected part of the line is drawn under it
        selectLineCommand(ctx, element, line, {rect.x + offset, rect.y + y, line.width, natural_height})
        // written where it stays
        if ctx.command_count >= len(ctx.commands) {
            ctx.problems += {.COMMANDS_FULL}
            return
        }
        command: ^Command = &ctx.commands[ctx.command_count]
        ctx.command_count += 1
        command.kind = .DRAW
        command.info = {
            kind = config.kind,
            rect = {rect.x + offset, rect.y + y, line.width, natural_height},
            flags = flags,
            text = text,
            name = data.text,
            font_size = config.font_size,
            align = config.align,
            color = config.color,
            user = config.user,
            tags = element.decl.draw.tags,
            section = element.decl.draw.section,
            part = config.part,
        }
        if config.part.owner != 0 { drawInfoInteraction(ctx, &command.info) }
        y += line_height
    }
}

// Where a popup goes so that it is inside of the screen: the side it was asked for first; the opposite side of the parent (mirrored points and offset) when the first
// one overflows and the other does not (not for a popup attached to the root: its "parent" is the screen, the program flips it itself); at last pushed inside. Per axis, so a menu may open to the left and still go down.
@(private)
popupInside :: proc(position: Vec2, size: Vec2, parent: Rect, parent_factor: Vec2, element_factor: Vec2, offset: Vec2, screen: Vec2, may_flip: bool = true) -> Vec2 {
    result: Vec2 = position
    mirrored: Vec2 = {
        parent.x + parent.z * (1 - parent_factor.x) - size.x * (1 - element_factor.x) - offset.x,
        parent.y + parent.w * (1 - parent_factor.y) - size.y * (1 - element_factor.y) - offset.y,
    }
    if may_flip && (result.x < 0 || result.x + size.x > screen.x) {
        if mirrored.x >= 0 && mirrored.x + size.x <= screen.x { result.x = mirrored.x }
    }
    if may_flip && (result.y < 0 || result.y + size.y > screen.y) {
        if mirrored.y >= 0 && mirrored.y + size.y <= screen.y { result.y = mirrored.y }
    }
    result.x = larger(smaller(result.x, screen.x - size.x), 0)
    result.y = larger(smaller(result.y, screen.y - size.y), 0)
    return result
}
