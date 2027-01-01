# compute_shaders

## Build and run

Run from this folder (`cd compute_shaders`).

```
odin run tool/references             # clones the reference sources into odin_utilities/references (shallow, sparse; -- --list says what; -- --update pulls)
```
No code yet: the library is at the reference and design stage (`docs/REFERENCES.md`, `docs/DESIGN.md`, `TODO.md`).

A generic compute library for odin_utilities: run data parallel work on the GPU without a window or a graphics framework. The users it is meant for:
neural network inference, audio DSP (FFT, convolution, filters, models) and data parallel primitives (reduce, scan, sort, histogram). Throughput
and latency both count: a network wants sustained speed, an audio block wants a deadline of one to ten milliseconds with little jitter.

| File | What |
|---|---|
| `docs/REFERENCES.md` | verified links (specs, papers, code) and what to read in each cloned repository |
| `docs/DESIGN.md` | the decisions taken and the questions open |
| `TODO.md` | the order of work |
| `tool/references` | clones the reference sources into `references/` |
