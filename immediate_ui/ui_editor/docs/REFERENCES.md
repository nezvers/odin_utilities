# References of the ui editor

Editors whose behaviour this one follows, read on 2026-12-31. Checkouts go to the git ignored `references/ui_editors/` of the repository (`git clone --depth 1 --filter=blob:none`; of the DevTools only `front_end/panels/elements` and `front_end/core/sdk`). No code of them is here.

| Project | Commit | Licence | Read for |
|---|---|---|---|
| [GrapesJS](https://github.com/GrapesJS/grapesjs) | 01b5e54 | BSD-3-Clause | style manager with sectors, where a value comes from, commands on components |
| [Craft.js](https://github.com/prevwong/craft.js) | 23f44f3 | MIT | drop position, the rules of a move |
| [Puck](https://github.com/puckeditor/puck) | cfae523 | MIT | insert, move and duplicate as actions on a tree, palette |
| [Chrome DevTools](https://github.com/ChromeDevTools/devtools-frontend) | fb58292 | BSD-3-Clause | cascade of a property, "inherited from", computed value with its trace |
| [RmlUi](https://github.com/mikke89/RmlUi) | c77e89e | MIT | an inspector inside of a native ui |
| [Webstudio](https://github.com/webstudio-is/webstudio) | d01416c | AGPL-3.0 | behaviour only, never copied: colors of a property label by the origin of its value |
| [Onlook](https://github.com/onlook-dev/onlook) | 8240281 | Apache-2.0 | a canvas over real source code |

## What we take from them
- **Origin of a value.** Webstudio names five: default, preset, remote (another element or state), local, overwritten (local, and it hides another). GrapesJS asks two questions of a property: is there a value (`hasValue`), and does it come from the parent target (`hasValueParent`); only a value of the element itself can be cleared (`canClear`). Ours: theme, widget, own, and own that hides a value of the widget. Reset is offered only for an own value.
- **The way to the source.** The DevTools keep the values that lost ("overloaded") and show them struck out under the winner; RmlUi groups the list under "inherited from <element>". Ours: the badge opens the chain, each step leads to its style.
- **Drop position.** Craft.js takes the child whose middle the pointer has passed: before or after it, along the direction of the container; an empty container shows the line inside of its padding.
- **Rules of a move.** Craft.js checks before the drop and gives a reason: not into its own descendant, not out of or into what holds no children, not the root.
- **A move inside of one container.** Puck takes one from the target index when the source stood before it.
- **A copy gets new names** for itself and everything in it (Puck, `duplicate`).

## What is different here
The web editors keep a tree of their own and export code from it. Here the source stays the only truth: an edit replaces bytes and the file is read again, so what a person wrote by hand is never rewritten.
