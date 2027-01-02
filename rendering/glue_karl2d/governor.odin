package render_karl2d

// The governor of the 3D scene on a slow GPU (Android). A phone's GPU runs a frame as one job (the Mali-T830 of the test phone: 0.4 to 0.9 s
// for a 1080p frame of the Scene demo), and its kernel driver restarted the whole phone when the program was killed while such a job ran. So
// a frame is timed now and then between two exact GPU waits (`GpuWaitFor`), and `GovernDecide` takes a step when it is over the budget:
// the drawn side length first (every stage costs about the square of it), then MSAA, then the occlusion. A frame far under the budget
// goes back up a scale step once no feature is taken away. What MSAA and the occlusion cost is not known without drawing them, so a feature that was taken
// is tried again now and then for one timed frame (`trial`): kept when that frame fits the budget, and the next try comes twice as late when it does not.

GOVERN_MS :: 100.0          // the budget of a frame
GOVERN_EVERY :: 16          // frames between two timed frames
GOVERN_WARM :: 32           // frames before the first one: programs compile, targets are made
GOVERN_SETTLE :: 3          // frames after a step before the next timed one (the new targets are made in the first)
GOVERN_RECOVER :: 4         // timed frames at one step before a way back up is tried
GOVERN_BACK :: 0.7          // go back up when the frame would cost less than this part of the budget at the bigger scale
GOVERN_SCALES :: [4]f32{1, 0.7, 0.5, 0.35}
GOVERN_RETRY :: 24          // timed frames with a feature taken away before it is tried again (about a minute on the phone)
GOVERN_RETRY_MAX :: 192     // the gap after tries that failed doubles up to this

Govern :: struct {
    step:   int,    // index of GOVERN_SCALES
    level:  int,    // 0: as asked, 1: without MSAA, 2: without MSAA and without the occlusion
    wait:   int,    // frames until the next timed one (0 at first: GOVERN_WARM is counted from the start)
    timed:  int,    // timed frames since the last change
    trial:  bool,   // the feature taken last is drawn again for the timed frame that is coming (GovernLevel)
    retry:  int,    // timed frames until the next trial
    gap:    int,    // the gap that was used for it
    frames: int,
}

// Counts a frame and answers whether this one is to be timed
GovernFrame :: proc(g: ^Govern) -> bool {
    g.frames += 1
    if g.frames <= GOVERN_WARM { return false }
    if g.wait > 0 {
        g.wait -= 1
        return false
    }
    g.wait = GOVERN_EVERY - 1
    return true
}

// What is taken away now: `level` (1: MSAA, 2: and the occlusion), one less while a trial runs
GovernLevel :: proc(g: ^Govern) -> int {
    return g.level - 1 if g.trial else g.level
}

// The side length over the view's that the governor asks for now
GovernScale :: proc(g: ^Govern) -> f32 {
    scales: [4]f32 = GOVERN_SCALES
    return scales[g.step]
}

// `ms`: the exact time of a timed frame. Takes a step down or up when that is due; answers whether the settings changed
GovernDecide :: proc(g: ^Govern, ms: f64) -> (changed: bool) {
    scales: [4]f32 = GOVERN_SCALES
    g.timed += 1
    if g.trial {
        // the frame with the feature back: it stays when it fits, else the next try comes later
        g.trial = false
        if ms <= GOVERN_MS {
            g.level -= 1
            g.gap = GOVERN_RETRY
            g.retry = g.gap
            g.timed = 0
            g.wait = GOVERN_SETTLE
            return true
        }
        g.gap = min(max(g.gap, GOVERN_RETRY) * 2, GOVERN_RETRY_MAX)
        g.retry = g.gap
        g.wait = GOVERN_SETTLE
        return false
    }
    if ms > GOVERN_MS {
        if g.step < len(scales) - 1 {
            g.step += 1
        } else if g.level < 2 {
            g.level += 1
            g.gap = GOVERN_RETRY
            g.retry = g.gap
        } else {
            return false
        }
        g.timed = 0
        g.wait = GOVERN_SETTLE
        return true
    }
    if g.level > 0 {
        g.retry -= 1
        if g.retry <= 0 {
            // the untimed frames after it make the targets, the timed one after them is the trial
            g.trial = true
            g.wait = GOVERN_SETTLE
        }
        return false
    }
    if g.level == 0 && g.step > 0 && g.timed >= GOVERN_RECOVER {
        ratio: f64 = f64(scales[g.step - 1] / scales[g.step])
        if ms * ratio * ratio < GOVERN_MS * GOVERN_BACK {
            g.step -= 1
            g.timed = 0
            g.wait = GOVERN_SETTLE
            return true
        }
    }
    return false
}
