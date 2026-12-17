package webgl_check

// The GLSL ES 3.00 shaders (`GlslFlavor.FLOAT_TARGET_ES`) in a real WebGL 2 context: a headless browser compiles each preset, renders it into a 32 bit float texture, reads it back and
// compares it with the CPU grid. Exit 1 on a difference or a compile error, 3 when no browser is installed.
//     odin run tool/webgl_check [-- chrome|edge|firefox]

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import browser_drive "../../../browser_automation"
import noise "../.."
import demo_common "../../demo_common"

SIZE :: 32
OFFSET :: [2]f32{3.5, -2.25}
STEP :: [2]f32{0.7, 0.7}
SEED :: 1337

// Renders `source` over SIZE x SIZE pixels and answers the largest difference to `expected` (relative above 1), or a text that says what failed
PAGE_SCRIPT :: `(() => {
  const size = @SIZE@, source = @SOURCE@, expected = [@VALUES@];
  const canvas = document.createElement('canvas');
  canvas.width = size; canvas.height = size;
  const gl = canvas.getContext('webgl2');
  if (!gl) return 'ERROR no WebGL 2';
  if (!gl.getExtension('EXT_color_buffer_float')) return 'ERROR no EXT_color_buffer_float';
  const compile = (type, text) => {
    const s = gl.createShader(type); gl.shaderSource(s, text); gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error('compile: ' + gl.getShaderInfoLog(s));
    return s;
  };
  const program = gl.createProgram();
  gl.attachShader(program, compile(gl.VERTEX_SHADER, '#version 300 es\nvoid main() { vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2)); gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0); }\n'));
  gl.attachShader(program, compile(gl.FRAGMENT_SHADER, source));
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error('link: ' + gl.getProgramInfoLog(program));
  gl.useProgram(program);
  gl.uniform2f(gl.getUniformLocation(program, 'u_offset'), @OX@, @OY@);
  gl.uniform2f(gl.getUniformLocation(program, 'u_step'), @SX@, @SY@);
  gl.uniform2f(gl.getUniformLocation(program, 'u_zw'), 0, 0);
  gl.uniform1i(gl.getUniformLocation(program, 'u_seed'), @SEED@);
  const texture = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, texture);
  gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA32F, size, size);
  const frame = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, frame);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
  if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) return 'ERROR the float target is not complete';
  gl.viewport(0, 0, size, size);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
  const pixels = new Float32Array(size * size * 4);
  gl.readPixels(0, 0, size, size, gl.RGBA, gl.FLOAT, pixels);
  let worst = 0;
  for (let i = 0; i < size * size; i++) {
    const a = pixels[i * 4], b = expected[i];
    if (Number.isNaN(a) !== Number.isNaN(b)) return 'ERROR NaN differs at ' + i;
    if (Number.isNaN(a)) continue;
    worst = Math.max(worst, Math.abs(a - b) / Math.max(1, Math.abs(b)));
  }
  return 'DIFF ' + worst;
})()`

jsString :: proc(text: string) -> string {
    builder: strings.Builder
    strings.builder_init_none(&builder, context.temp_allocator)
    strings.write_byte(&builder, '"')
    for c in transmute([]u8)text {
        switch c {
        case '\n': strings.write_string(&builder, "\\n")
        case '"': strings.write_string(&builder, "\\\"")
        case '\\': strings.write_string(&builder, "\\\\")
        case '\r':
        case: strings.write_byte(&builder, c)
        }
    }
    strings.write_byte(&builder, '"')
    return strings.to_string(builder)
}

// 17 MB: not a local
driver: browser_drive.Driver

main :: proc() {
    browser: browser_drive.Browser = .CHROME
    if len(os.args) > 1 {
        switch os.args[1] {
        case "edge": browser = .EDGE
        case "firefox": browser = .FIREFOX
        }
    }
    if len(browser_drive.BrowserFind(browser)) == 0 {
        fmt.println("SKIPPED: the browser is not installed")
        os.exit(3)
    }
    if err := browser_drive.DriverStart(&driver, {browser = browser}); err != .NONE {
        fmt.printfln("FAIL: the browser did not start: %v", err)
        os.exit(1)
    }
    defer browser_drive.DriverStop(&driver)

    nodes: [64]noise.Node
    tree: noise.Noise
    noise.NoiseInit(&tree, nodes[:])
    source: [65536]u8
    cpu: [SIZE * SIZE]f32
    failures: int
    for preset in 0 ..< len(demo_common.PRESET_NAMES) {
        defer free_all(context.temp_allocator)
        root: i32 = demo_common.PresetBuild(&tree, preset, demo_common.DEFAULT_OPTIONS)
        text, ok := noise.NoiseGlsl(&tree, root, 2, source[:], .FLOAT_TARGET_ES)
        if !ok {
            fmt.printfln("skipped %s: no GLSL yet", demo_common.PRESET_NAMES[preset])
            continue
        }
        noise.NoiseGrid2D(&tree, root, cpu[:], OFFSET.x, OFFSET.y, SIZE, SIZE, STEP.x, STEP.y, SEED)
        values: strings.Builder
        strings.builder_init_none(&values, context.temp_allocator)
        for v, i in cpu {
            if i > 0 { strings.write_byte(&values, ',') }
            if v != v { strings.write_string(&values, "NaN") } else { strings.write_string(&values, strconv.write_float(make([]u8, 32, context.temp_allocator), f64(v), 'g', 9, 32)) }
        }
        // the script is full of braces, which a format string would read: plain replacement
        script: string = PAGE_SCRIPT
        script, _ = strings.replace_all(script, "@SIZE@", fmt.tprint(SIZE), context.temp_allocator)
        script, _ = strings.replace_all(script, "@SOURCE@", jsString(text), context.temp_allocator)
        script, _ = strings.replace_all(script, "@VALUES@", strings.to_string(values), context.temp_allocator)
        script, _ = strings.replace_all(script, "@OX@", fmt.tprint(OFFSET.x), context.temp_allocator)
        script, _ = strings.replace_all(script, "@OY@", fmt.tprint(OFFSET.y), context.temp_allocator)
        script, _ = strings.replace_all(script, "@SX@", fmt.tprint(STEP.x), context.temp_allocator)
        script, _ = strings.replace_all(script, "@SY@", fmt.tprint(STEP.y), context.temp_allocator)
        script, _ = strings.replace_all(script, "@SEED@", fmt.tprint(SEED), context.temp_allocator)
        answer, error := browser_drive.DriverEvaluate(&driver, script)
        name: string = demo_common.PRESET_NAMES[preset]
        if error != .NONE {
            fmt.printfln("FAIL %s: %s", name, browser_drive.DriverLastError(&driver))
            failures += 1
            continue
        }
        if strings.has_prefix(answer, "DIFF ") {
            worst, _ := strconv.parse_f64(answer[5:])
            good: bool = worst < 2e-3
            if !good { failures += 1 }
            fmt.printfln("%s %s: largest difference %g", "ok" if good else "FAIL", name, worst)
        } else {
            fmt.printfln("FAIL %s: %s", name, answer)
            failures += 1
        }
    }
    if failures > 0 { os.exit(1) }
}
