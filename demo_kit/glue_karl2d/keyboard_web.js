// The on-screen keyboard for the demo pages (demo_kit/glue_karl2d/keyboard.odin). The canvas has no text input of its own, so a touch device never shows a keyboard for a text field of
// the ui: a hidden <input> takes the focus while the ui wants to type, and what it receives goes to the page as the key events Karl2D already reads.
//  - Only after a touch (a desktop keeps its real keyboard and gets none of this).
//  - The focus is also taken in the gesture that ends a touch: a browser shows the keyboard only for a focus made by the person's own tap, not from the frame loop.
//  - A soft keyboard often sends no usable keydown (key "Unidentified", composed words): the text is read from the input events (a zero width mark in front of the text lets a
//    Backspace show up on an empty input) and played back as keydown/keyup events of the page.
//  - The height the keyboard covers is the layout viewport minus the visual one; when it goes back to zero by itself (Back, the keyboard's own button) the wasm side is told once,
//    so the ui lets go of the field, and the input is blurred so that a tap on the field opens the keyboard again.
const demoKitKeyboardState = {
	input: null,
	touched: false,
	wanted: false,
	closed: false,
	covered: 0,
	sent: "",
	mark: "\u200b",
};

// the window whose viewport the keyboard changes: the page itself, or the top window when the page sits in an iframe of the same site (a test wrapper): an iframe's own visual
// viewport is its box, which the keyboard does not touch
function demoKitKeyboardWindow() {
	try {
		if (window.top !== window && window.top.visualViewport) { return window.top; }
	} catch (error) {}
	return window;
}

function demoKitKeyboardKey(key, code) {
	for (const type of ["keydown", "keyup"]) {
		window.dispatchEvent(new KeyboardEvent(type, {key: key, code: code, bubbles: true}));
	}
}

function demoKitKeyboardInput() {
	const state = demoKitKeyboardState;
	if (state.input !== null) { return state.input; }
	const input = document.createElement("input");
	input.type = "text";
	input.setAttribute("autocomplete", "off");
	input.setAttribute("autocorrect", "off");
	input.setAttribute("autocapitalize", "off");
	input.setAttribute("spellcheck", "false");
	input.setAttribute("enterkeyhint", "done");
	input.setAttribute("aria-hidden", "true");
	input.tabIndex = -1;
	// not display:none (that cannot be focused), not off screen (the browser scrolls to a focused input); 16 px so that no browser zooms in
	input.style.cssText = "position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;border:0;padding:0;margin:0;font-size:16px;pointer-events:none;";
	input.value = state.mark;
	input.addEventListener("keydown", (event) => {
		// a real key: the page has it already (the event bubbles to the window); the input must not also get the character
		if (event.keyCode !== 229 && event.key !== "Unidentified" && !event.isComposing) { event.preventDefault(); }
	});
	input.addEventListener("input", (event) => {
		let text = input.value;
		const marked = text.startsWith(state.mark);
		text = marked ? text.slice(state.mark.length) : text.replace(state.mark, "");
		const was = Array.from(state.sent);
		const now = Array.from(text);
		if (!marked && was.length === 0 && now.length === 0 && !event.isComposing) {
			demoKitKeyboardKey("Backspace", "Backspace");         // the mark was deleted: a Backspace on an empty text
		} else {
			let same = 0;
			while (same < was.length && same < now.length && was[same] === now[same]) { same += 1; }
			for (let i = same; i < was.length; i += 1) { demoKitKeyboardKey("Backspace", "Backspace"); }
			for (let i = same; i < now.length; i += 1) { demoKitKeyboardKey(now[i], ""); }
			state.sent = text;
		}
		if (!event.isComposing) {
			state.sent = "";
			input.value = state.mark;
		}
		if (event.inputType === "insertLineBreak") { demoKitKeyboardKey("Enter", "Enter"); }
	});
	document.body.appendChild(input);
	state.input = input;
	return input;
}

function demoKitKeyboardFocus() {
	const state = demoKitKeyboardState;
	if (!state.touched) { return; }
	const input = demoKitKeyboardInput();
	if (document.activeElement !== input) { input.focus({preventScroll: true}); }
}

for (const type of ["touchstart", "pointerdown"]) {
	window.addEventListener(type, (event) => {
		if (type === "touchstart" || event.pointerType === "touch") { demoKitKeyboardState.touched = true; }
	}, {capture: true, passive: true});
}
for (const type of ["touchend", "pointerup"]) {
	window.addEventListener(type, () => {
		if (demoKitKeyboardState.wanted) { demoKitKeyboardFocus(); }
	}, {capture: true, passive: true});
}

const demoKitKeyboardJsImports = {
	demo_kit_keyboard: {
		keyboard_show: function (wanted) {
			const state = demoKitKeyboardState;
			state.wanted = wanted !== 0;
			if (!state.touched) { return; }
			if (state.wanted) {
				demoKitKeyboardFocus();
			} else if (state.input !== null && document.activeElement === state.input) {
				state.input.blur();
			}
		},
		keyboard_height: function (logical_height) {
			const state = demoKitKeyboardState;
			const outer = demoKitKeyboardWindow();
			const viewport = outer.visualViewport;
			if (!viewport) { return 0; }
			const canvas = document.getElementById("webgl-canvas");
			const box = canvas ? canvas.getBoundingClientRect() : {top: 0, bottom: window.innerHeight, height: window.innerHeight};
			const shown = box.height;
			// what of the canvas lies below the visible part of the page: Firefox on Android neither resizes the page nor its layout viewport for the keyboard, it only shrinks the visual
			// viewport, so the bottom of a page that is as tall as the window (most of ours) ends up behind the keyboard. The same number is right without a keyboard: a page of
			// 100vh is taller than what the browser bars leave, and its bottom edge is cut off
			let below = 0;
			if (window.frameElement) { below = window.frameElement.getBoundingClientRect().top; }
			let covered = Math.max(0, below + box.bottom - (viewport.offsetTop + viewport.height));
			if (covered < 4) { covered = 0; }
			if (state.wanted && state.covered > 0 && covered === 0) {
				state.closed = true;
				if (state.input !== null) { state.input.blur(); }
			}
			state.covered = covered;
			return shown > 0 ? covered * logical_height / shown : 0;
		},
		// a phone or tablet: its main pointer is a finger (a laptop with a touch screen has a fine main pointer, the mouse or the pad, and keeps the small controls until a finger is used)
		keyboard_touch_only: function () {
			return window.matchMedia("(pointer: coarse)").matches ? 1 : 0;
		},
		keyboard_closed: function () {
			const state = demoKitKeyboardState;
			const closed = state.closed;
			state.closed = false;
			return closed ? 1 : 0;
		},
	},
};
