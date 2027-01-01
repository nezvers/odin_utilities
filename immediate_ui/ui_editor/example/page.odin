package ui_editor_example

// A page as one of the web: a head with its links at the right end, cards that wrap to as many lines as the width asks for, all in the middle of a wide window, and a foot that is spread.

import ui "../.."

Card :: struct {
    title: string,
    words: string,
}

PageState :: struct {
    name: string,
    about: string,
    cards: []Card,
    docs: bool,
    source: bool,
}

// The page is never wider than this, and in the middle of what is
//ui:style
@(rodata)
SITE := ui.BoxStyle{padding = {14, 14, 14, 14}, gap = 14, width = {kind = .GROW, max = 560}, height = {kind = .GROW}, auto_margin = {.LEFT, .RIGHT}}

// Only a line under it
//ui:style
@(rodata)
HEAD := ui.BoxStyle{direction = .HORIZONTAL, align_y = .CENTER, padding = {bottom = 8}, gap = 6, width = {kind = .GROW}, border = {role = .BORDER}, border_widths = {bottom = 1}, zero = {.RADIUS}}

//ui:style
@(rodata)
NAME := ui.TextStyle{face = .STRONG, size = 20, letter_spacing = 1.5}

// A paragraph: it breaks where the page ends, with room between its lines
//ui:style
@(rodata)
ABOUT := ui.TextStyle{wrap = .WORDS, line_height = 1.5}

// What stands before the links keeps to the left, they go to the right
//ui:style
@(rodata)
LINKS := ui.BoxStyle{direction = .HORIZONTAL, gap = 6, auto_margin = {.LEFT}}

// The cards of a line are as high as the highest of them, and the lines further apart than the cards
//ui:style
@(rodata)
CARDS := ui.BoxStyle{direction = .HORIZONTAL, wrap = .YES, stretch = .YES, gap = 10, line_gap = 16, width = {kind = .GROW}}

// A thick edge at the top in a color of its own, and round only there
//ui:style
@(rodata)
CARD_BOX := ui.BoxStyle{padding = {12, 12, 10, 10}, gap = 4, width = {kind = .GROW, min = 150}, fill = {role = .SURFACE}, border = {role = .BORDER}, border_colors = {top = {role = .ACCENT}}, border_widths = {1, 1, 4, 1}, radii = {12, 12, 3, 3}}

//ui:style
@(rodata)
CARD_TITLE := ui.TextStyle{face = .STRONG}

//ui:style
@(rodata)
WORDS := ui.TextStyle{wrap = .WORDS, ink = {role = .TEXT_DIM}}

// At the end of the page, whatever is on it, and fainter than the rest
//ui:style
@(rodata)
FOOT := ui.BoxStyle{direction = .HORIZONTAL, spread = .BETWEEN, width = {kind = .GROW}, auto_margin = {.TOP}, opacity = 0.6}

//ui:layout
PageLayout :: proc(ctx: ^ui.Context, s: ^PageState) {
    if ui.UiContainer(ctx, "site", &SITE) {
        if ui.UiContainer(ctx, "head", &HEAD) {
            ui.UiText(ctx, "name", s.name, &NAME)
            if ui.UiContainer(ctx, "links", &LINKS) {
                s.docs = ui.UiButton(ctx, "docs", text = "Docs")
                s.source = ui.UiButton(ctx, "source", text = "Source")
            }
        }
        ui.UiText(ctx, "about", s.about, &ABOUT)
        if ui.UiContainer(ctx, "cards", &CARDS) {
            for card, i in s.cards {
                if ui.UiContainer(ctx, ui.UiFormat(ctx, "card%d", i), &CARD_BOX) {
                    ui.UiText(ctx, "title", card.title, &CARD_TITLE)
                    ui.UiText(ctx, "words", card.words, &WORDS)
                }
            }
        }
        if ui.UiContainer(ctx, "foot", &FOOT) {
            ui.UiText(ctx, "left", "Made with ui", &WORDS)
            ui.UiText(ctx, "middle", "Imprint", &WORDS)
            ui.UiText(ctx, "right", "2026", &WORDS)
        }
    }
}
