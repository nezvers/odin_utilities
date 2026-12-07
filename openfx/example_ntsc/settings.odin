// The controls of the NTSC effect: every one of them as data (name, label, kind, range, default), so the plug-in defines its parameters from the table and reads them back
// into `Settings` with one proc. The set of controls and their ranges and defaults follow ntsc-rs (references/ntsc-rs, MIT / ISC / Apache-2.0, crates/ntscrs/src/settings):
// the effect is written again in Odin, nothing is copied. Memory: `Settings` is plain data, a `[Control]f64` is all the plug-in keeps per render.
package ntsc

import "core:testing"

// How the phase of the colour carrier moves from row to row (the settings of ntsc-rs up to 0.9.4, which NTSCRT ships; 180 degrees and offset 0 is what later versions do alone)
PhaseShift :: enum u8 {
    DEGREES_0,
    DEGREES_90,
    DEGREES_180,
    DEGREES_270,
}

UseField :: enum u8 {
    ALTERNATING,
    UPPER,
    LOWER,
    BOTH,
    INTERLEAVED_UPPER,
    INTERLEAVED_LOWER,
}

FilterType :: enum u8 {
    CONSTANT_K,
    BUTTERWORTH,
}

LumaLowpass :: enum u8 {
    NONE,
    BOX,
    NOTCH,
}

ChromaLowpass :: enum u8 {
    NONE,
    LIGHT,
    FULL,
}

ChromaDemodulation :: enum u8 {
    BOX,
    NOTCH,
    ONE_LINE_COMB,
    TWO_LINE_COMB,
    TWO_D,
    TWO_D_ADAPTIVE,
}

TapeSpeed :: enum u8 {
    NONE,
    SP,
    LP,
    EP,
}

// Noise of one plane or of the composite signal: fractal noise of `detail` octaves
FbmNoise :: struct {
    enabled: bool,
    frequency: f32,
    intensity: f32,
    detail: int,
}

Settings :: struct {
    signal: bool,                   // the NTSC chain (filters, composite signal, VHS, noise); off, the other stages run alone
    random_seed: i32,
    use_field: UseField,
    phase_shift: PhaseShift,
    phase_offset: int,
    filter_type: FilterType,
    input_luma_filter: LumaLowpass,
    chroma_lowpass_in: ChromaLowpass,
    chroma_demodulation: ChromaDemodulation,
    luma_smear: f32,
    composite_sharpening: f32,

    head_switching: struct {
        enabled: bool,
        height: int,
        offset: int,
        horizontal_shift: f32,
        mid_line: bool,
        mid_line_position: f32,
        mid_line_jitter: f32,
    },
    tracking_noise: struct {
        enabled: bool,
        height: int,
        wave_intensity: f32,
        snow_intensity: f32,
        snow_anisotropy: f32,
        noise_intensity: f32,
    },
    composite_noise: FbmNoise,
    ringing: struct {
        enabled: bool,
        frequency: f32,
        power: f32,
        intensity: f32,
    },
    luma_noise: FbmNoise,
    chroma_noise: FbmNoise,
    snow_intensity: f32,
    snow_anisotropy: f32,
    chroma_phase_noise: f32,
    chroma_phase_error: f32,
    chroma_delay_horizontal: f32,
    chroma_delay_vertical: int,
    vhs: struct {
        enabled: bool,
        tape_speed: TapeSpeed,
        chroma_loss: f32,
        sharpen: bool,
        sharpen_intensity: f32,
        sharpen_frequency: f32,
        edge_wave: bool,
        edge_wave_intensity: f32,
        edge_wave_speed: f32,
        edge_wave_frequency: f32,
        edge_wave_detail: int,
    },
    chroma_vert_blend: bool,
    chroma_lowpass_out: ChromaLowpass,
    scale: struct {
        enabled: bool,
        horizontal: f32,
        vertical: f32,
        with_video_size: bool,
    },
    rf: Rf,
    tv: Tv,
    resolution: Resolution,
    crt: Crt,
    camera: Camera,
    compression: Compression,
    vcr: Vcr,
}

Control :: enum {
    SIGNAL,
    RANDOM_SEED,
    USE_FIELD,
    PHASE_SHIFT,
    PHASE_OFFSET,
    FILTER_TYPE,
    INPUT_LUMA_FILTER,
    CHROMA_LOWPASS_IN,
    CHROMA_DEMODULATION,
    LUMA_SMEAR,
    COMPOSITE_SHARPENING,
    COMPOSITE_NOISE,
    COMPOSITE_NOISE_INTENSITY,
    COMPOSITE_NOISE_FREQUENCY,
    COMPOSITE_NOISE_DETAIL,
    SNOW,
    SNOW_ANISOTROPY,
    HEAD_SWITCHING,
    HEAD_SWITCHING_HEIGHT,
    HEAD_SWITCHING_OFFSET,
    HEAD_SWITCHING_HORIZONTAL_SHIFT,
    HEAD_SWITCHING_MID_LINE,
    HEAD_SWITCHING_MID_LINE_POSITION,
    HEAD_SWITCHING_MID_LINE_JITTER,
    TRACKING_NOISE,
    TRACKING_NOISE_HEIGHT,
    TRACKING_NOISE_WAVE_INTENSITY,
    TRACKING_NOISE_SNOW_INTENSITY,
    TRACKING_NOISE_SNOW_ANISOTROPY,
    TRACKING_NOISE_NOISE_INTENSITY,
    RINGING,
    RINGING_FREQUENCY,
    RINGING_POWER,
    RINGING_SCALE,
    LUMA_NOISE,
    LUMA_NOISE_INTENSITY,
    LUMA_NOISE_FREQUENCY,
    LUMA_NOISE_DETAIL,
    CHROMA_NOISE,
    CHROMA_NOISE_INTENSITY,
    CHROMA_NOISE_FREQUENCY,
    CHROMA_NOISE_DETAIL,
    CHROMA_PHASE_ERROR,
    CHROMA_PHASE_NOISE,
    CHROMA_DELAY_HORIZONTAL,
    CHROMA_DELAY_VERTICAL,
    VHS,
    VHS_TAPE_SPEED,
    VHS_CHROMA_LOSS,
    VHS_SHARPEN,
    VHS_SHARPEN_INTENSITY,
    VHS_SHARPEN_FREQUENCY,
    VHS_EDGE_WAVE,
    VHS_EDGE_WAVE_INTENSITY,
    VHS_EDGE_WAVE_SPEED,
    VHS_EDGE_WAVE_FREQUENCY,
    VHS_EDGE_WAVE_DETAIL,
    CHROMA_VERT_BLEND,
    CHROMA_LOWPASS_OUT,
    SCALE,
    SCALE_HORIZONTAL,
    SCALE_VERTICAL,
    SCALE_WITH_VIDEO_SIZE,
    RF,
    RF_GHOST,
    RF_GHOST_DELAY,
    RF_CRAWL,
    RF_COLOR,
    RF_SMEAR,
    RF_SOFT,
    RF_OFFSET,
    TV,
    TV_ROLL,
    TV_SLIDE,
    TV_BEND,
    TV_HUM,
    TV_TEAR,
    TV_MODEL,
    TV_AFC,
    TV_BAR,
    TV_HUM_BARS,
    TV_HUM_DRIFT,
    TV_HUM_LEVEL,
    TV_ROLL_LOCK,
    TV_ROLL_MOST,
    TV_SLIDE_LOCK,
    TV_SLIDE_MOST,
    TV_SLIDE_SLANT,
    TV_BEND_MOST,
    TV_BEND_REACH,
    TV_HUM_BEND,
    TV_V_LOCK,
    TV_V_BUILT_IN,
    TV_V_MOST,
    TV_H_KNEE,
    TV_H_MOST,
    TV_KP,
    TV_KI_RATIO,
    TV_H_HUM,
    TV_H_JUMP,
    TV_HEAD_ROWS,
    RESOLUTION,
    RESOLUTION_WIDTH,
    RESOLUTION_METHOD,
    RESOLUTION_ALIASING,
    CRT,
    CRT_LOOK,
    CRT_INPUT_GAMMA,
    CRT_LUT,
    CRT_MATRIX_RR,
    CRT_MATRIX_RG,
    CRT_MATRIX_RB,
    CRT_MATRIX_GR,
    CRT_MATRIX_GG,
    CRT_MATRIX_GB,
    CRT_MATRIX_BR,
    CRT_MATRIX_BG,
    CRT_MATRIX_BB,
    CRT_OUTPUT_GAMMA,
    CRT_BOOST,
    CRT_LINES,
    CRT_COLUMNS,
    CRT_SCAN_MIN,
    CRT_SCAN_MAX,
    CRT_SCAN_SHAPE,
    CRT_BEAM,
    CRT_SCAN_PHASE,
    CRT_GLOW,
    CRT_GLOW_RADIUS,
    CRT_GLOW_LATE,
    CRT_MASK,
    CRT_MASK_DARK,
    CRT_BLOOM,
    CRT_BLOOM_SIGMA,
    CRT_TRIAD_RR,
    CRT_TRIAD_RG,
    CRT_TRIAD_RB,
    CRT_TRIAD_GR,
    CRT_TRIAD_GG,
    CRT_TRIAD_GB,
    CRT_TRIAD_BR,
    CRT_TRIAD_BG,
    CRT_TRIAD_BB,
    CRT_MASK_LIGHT,
    CRT_MASK_SIZE,
    CRT_CURVATURE,
    CRT_WARP_X,
    CRT_WARP_Y,
    CRT_CORNER_SIZE,
    CRT_CORNER_SMOOTH,
    CRT_NOISE,
    CRT_FAST,
    CRT_FAST_GLOW,
    CRT_ANTI_ALIAS,
    CAMERA,
    CAMERA_NOISE,
    CAMERA_LOW_LIGHT,
    CAMERA_REDUCTION,
    CAMERA_SMEAR,
    CAMERA_RESPONSE,
    CAMERA_WHITE_BALANCE,
    CAMERA_TINT,
    CAMERA_SATURATION,
    CAMERA_SHARPEN,
    CAMERA_HALO,
    CAMERA_FRAME_RATE,
    CAMERA_FIELDS,
    CAMERA_SENSOR,
    COMPRESSION,
    COMPRESSION_CODEC,
    COMPRESSION_BLOCK,
    COMPRESSION_CHROMA,
    COMPRESSION_UPSAMPLING,
    COMPRESSION_QUALITY,
    COMPRESSION_DEBLOCKING,
    COMPRESSION_GENERATIONS,
    COMPRESSION_LOSS,
    COMPRESSION_LOSS_PATTERN,
    COMPRESSION_CONCEALMENT,
    COMPRESSION_BIT_ERRORS,
    COMPRESSION_KEYFRAMES,
    COMPRESSION_DATAMOSH,
    COMPRESSION_MOSH_MOTION,
    COMPRESSION_MOSH_SPEED,
    COMPRESSION_MOSH_REUSE,
    COMPRESSION_BITRATE,
    COMPRESSION_FIXED_BITRATE,
    COMPRESSION_BUFFER,
    VCR_DECK,
    VCR_SEED,
    VCR_SPEED,
    VCR_GENERATION,
    VCR_WEAR,
    VCR_FLAWS,
    VCR_SCRATCHES,
    VCR_CREASES,
    VCR_EDGE_DAMAGE,
    VCR_MOLD,
    VCR_STICKY,
    VCR_VASELINE,
    VCR_HEAD_WEAR,
    VCR_HEAD_DIRT,
    VCR_DIRT_BUILDUP,
    VCR_HEAD_MISMATCH,
    VCR_HEAD_SWITCH,
    VCR_BACK_TENSION,
    VCR_FLUTTER,
    VCR_TRACKING,
    VCR_SEARCH,
    VCR_COMPENSATION,
}

ControlKind :: enum {
    INT,
    DOUBLE,
    BOOL,
    CHOICE,
}

Options :: [11]cstring

ControlInfo :: struct {
    name: cstring,          // the name of the parameter (the host shows `label`)
    label: cstring,
    hint: cstring,
    kind: ControlKind,
    min, max, default: f64, // a choice: the number of the option is the value, a bool: 0 or 1
    logarithmic: bool,      // a slider that wants more room for small values
    options: Options,       // for a choice: the names of the options, nil after the last
    group: cstring,         // the section the control is shown in ("" none); a switch of the section is the first control with that group name
}

PHASE_OPTIONS :: Options{0 = "0 degrees", 1 = "90 degrees", 2 = "180 degrees", 3 = "270 degrees"}
FIELD_OPTIONS :: Options{0 = "Alternating", 1 = "Upper only", 2 = "Lower only", 3 = "Both", 4 = "Interleaved (upper first)", 5 = "Interleaved (lower first)"}
FILTER_OPTIONS :: Options{0 = "Constant K (blurry)", 1 = "Butterworth (sharper)"}
LUMA_OPTIONS :: Options{0 = "None", 1 = "Box", 2 = "Notch"}
RESOLUTION_OPTIONS :: Options{0 = "Nearest", 1 = "Nearest+", 2 = "Bilinear", 3 = "Bicubic", 4 = "Lanczos", 5 = "Area"}
COMPRESSION_CODEC_OPTIONS :: Options{0 = "DCT (MPEG, DV)", 1 = "Block colors (Video 1)"}
COMPRESSION_BLOCK_OPTIONS :: Options{0 = "4 px", 1 = "8 px", 2 = "16 px"}
COMPRESSION_CHROMA_OPTIONS :: Options{0 = "4:4:4 (full)", 1 = "4:2:2 (half)", 2 = "4:2:0 (quarter)", 3 = "4:1:1 (DV)"}
COMPRESSION_UPSAMPLING_OPTIONS :: Options{0 = "Smooth", 1 = "Blocky"}
CAMERA_SENSOR_OPTIONS :: Options{0 = "Three chips", 1 = "One chip (webcam)", 2 = "One chip (camcorder)"}
CAMERA_FIELD_OPTIONS :: Options{0 = "Progressive", 1 = "One field", 2 = "Woven fields", 3 = "Blended fields"}
COMPRESSION_MOTION_OPTIONS :: Options{0 = "None", 1 = "Pan", 2 = "Tilt", 3 = "Zoom", 4 = "Swirl"}
COMPRESSION_PATTERN_OPTIONS :: Options{0 = "Packets", 1 = "DV tape", 2 = "Clogged head"}
COMPRESSION_CONCEALMENT_OPTIONS :: Options{0 = "Last picture", 1 = "Gray", 2 = "Green", 3 = "Stretched"}
VCR_SPEED_OPTIONS :: Options{0 = "SP", 1 = "LP", 2 = "EP"}
VCR_GENERATION_OPTIONS :: Options{0 = "Original", 1 = "Copy", 2 = "Copy of a copy", 3 = "Third copy"}
CRT_LOOK_OPTIONS :: Options{0 = "Custom (the controls below)", 1 = "EasyMode (grille, glow)", 2 = "Glow Gaussian", 3 = "Glow Lanczos", 4 = "CRT Sim", 5 = "Aperture", 6 = "Royale (coupled triad)", 7 = "Hyllian (colour table)", 8 = "NTSCRT Glow Gaussian", 9 = "NTSCRT Glow Lanczos", 10 = "NTSCRT Aperture"}
CRT_BEAM_OPTIONS :: Options{0 = "Rows (own)", 1 = "Two lines (Hyllian)", 2 = "Smoothstep (EasyMode)"}
CRT_MASK_OPTIONS :: Options{0 = "None", 1 = "Aperture grille", 2 = "Slot mask", 3 = "Dot triads", 4 = "Coupled triad (nine gains)", 5 = "Magenta / green pair", 6 = "Red / blue alternate", 7 = "Coupled pair (six gains)", 8 = "Supersampled stripes"}
TV_MODEL_OPTIONS :: Options{0 = "Approximation", 1 = "Simulation"}
CHROMA_LOWPASS_OPTIONS :: Options{0 = "None", 1 = "Light", 2 = "Full"}
DEMODULATION_OPTIONS :: Options{0 = "Box", 1 = "Notch", 2 = "1-line comb", 3 = "2-line comb", 4 = "2D", 5 = "2D adaptive"}
TAPE_OPTIONS :: Options{0 = "None", 1 = "SP", 2 = "LP", 3 = "EP"}

// The defaults are those of ntsc-rs `NtscEffect::default()`: everything that has a switch is on
CONTROLS := [Control]ControlInfo{
    .SIGNAL = {"ntsc_signal", "NTSC signal", "The picture goes through the NTSC composite signal and everything the section switches below do to it; off, only the stages after it (RF input, resolution, VCR, TV, CRT) and the ones before it (camera, compression) run", .BOOL, 0, 1, 1, false, nil, ""},
    .RANDOM_SEED = {"random_seed", "Random seed", "Seed of every random part of the effect", .INT, -2147483648, 2147483647, 0, false, nil, ""},
    .USE_FIELD = {"use_field", "Use field", "Which rows (fields) of the source are used", .CHOICE, 0, 5, 4, false, FIELD_OPTIONS, ""},
    .PHASE_SHIFT = {"video_scanline_phase_shift", "Scanline phase shift", "How far the colour carrier turns from one row to the next (ntsc-rs up to 0.9.4; 180 degrees is what newer versions do alone)", .CHOICE, 0, 3, 2, false, PHASE_OPTIONS, ""},
    .PHASE_OFFSET = {"video_scanline_phase_shift_offset", "Scanline phase offset", "A quarter turn of the carrier added to the phase of every row, 0 to 3 (ntsc-rs up to 0.9.4)", .INT, 0, 3, 0, false, nil, ""},
    .FILTER_TYPE = {"filter_type", "Lowpass filter type", "The low-pass filter used throughout the effect", .CHOICE, 0, 1, 1, false, FILTER_OPTIONS, ""},
    .INPUT_LUMA_FILTER = {"input_luma_filter", "Input luma filter", "Filter the input luminance to decrease rainbow artifacts", .CHOICE, 0, 2, 2, false, LUMA_OPTIONS, ""},
    .CHROMA_LOWPASS_IN = {"chroma_lowpass_in", "Chroma low-pass in", "Low-pass filter of the input chrominance", .CHOICE, 0, 2, 2, false, CHROMA_LOWPASS_OPTIONS, ""},
    .CHROMA_DEMODULATION = {"chroma_demodulation", "Chroma demodulation filter", "Filter that separates the color from the composite signal", .CHOICE, 0, 5, 1, false, DEMODULATION_OPTIONS, ""},
    .LUMA_SMEAR = {"luma_smear", "Luma smear", "", .DOUBLE, 0, 1, 0.5, false, nil, ""},
    .COMPOSITE_SHARPENING = {"composite_sharpening", "Composite signal sharpening", "Boost high frequencies of the composite signal", .DOUBLE, -1, 2, 1.0, false, nil, ""},

    .COMPOSITE_NOISE = {"composite_noise", "Composite signal noise", "Noise applied to the composite signal", .BOOL, 0, 1, 1, false, nil, "composite_noise"},
    .COMPOSITE_NOISE_INTENSITY = {"composite_noise_intensity", "Intensity", "", .DOUBLE, 0, 1, 0.05, true, nil, "composite_noise"},
    .COMPOSITE_NOISE_FREQUENCY = {"composite_noise_frequency", "Frequency", "Base wavelength of the noise in pixels", .DOUBLE, 0, 1, 0.5, false, nil, "composite_noise"},
    .COMPOSITE_NOISE_DETAIL = {"composite_noise_detail", "Detail", "Octaves of noise", .INT, 1, 5, 1, false, nil, "composite_noise"},

    .SNOW = {"snow", "Snow", "Frequency of random speckles", .DOUBLE, 0, 100, 0.00025, true, nil, ""},
    .SNOW_ANISOTROPY = {"snow_anisotropy", "Snow anisotropy", "Speckles placed truly at random or concentrated in some rows", .DOUBLE, 0, 1, 0.5, false, nil, ""},

    .HEAD_SWITCHING = {"head_switching", "Head switching", "VHS head-switching artifacts at the bottom of the image", .BOOL, 0, 1, 1, false, nil, "head_switching"},
    .HEAD_SWITCHING_HEIGHT = {"head_switching_height", "Height", "Total height of the artifact", .INT, 0, 24, 8, false, nil, "head_switching"},
    .HEAD_SWITCHING_OFFSET = {"head_switching_offset", "Offset", "How much of the artifact is off-screen", .INT, 0, 24, 3, false, nil, "head_switching"},
    .HEAD_SWITCHING_HORIZONTAL_SHIFT = {"head_switching_horizontal_shift", "Horizontal shift", "How much the artifact shifts rows sideways", .DOUBLE, -100, 100, 72, false, nil, "head_switching"},
    .HEAD_SWITCHING_MID_LINE = {"head_switching_mid_line", "Start mid-line", "Start the artifact in the middle of a scanline, with some static where it begins", .BOOL, 0, 1, 1, false, nil, "head_switching"},
    .HEAD_SWITCHING_MID_LINE_POSITION = {"head_switching_mid_line_position", "Position", "Where the artifact starts on the line", .DOUBLE, 0, 1, 0.95, false, nil, "head_switching"},
    .HEAD_SWITCHING_MID_LINE_JITTER = {"head_switching_mid_line_jitter", "Jitter", "How much the start jitters sideways", .DOUBLE, 0, 1, 0.03, true, nil, "head_switching"},

    .TRACKING_NOISE = {"tracking_noise", "Tracking noise", "Noise of a VHS tracking error", .BOOL, 0, 1, 1, false, nil, "tracking_noise"},
    .TRACKING_NOISE_HEIGHT = {"tracking_noise_height", "Height", "", .INT, 0, 120, 12, false, nil, "tracking_noise"},
    .TRACKING_NOISE_WAVE_INTENSITY = {"tracking_noise_wave_intensity", "Wave intensity", "", .DOUBLE, -50, 50, 15, false, nil, "tracking_noise"},
    .TRACKING_NOISE_SNOW_INTENSITY = {"tracking_noise_snow_intensity", "Snow intensity", "", .DOUBLE, 0, 1, 0.025, true, nil, "tracking_noise"},
    .TRACKING_NOISE_SNOW_ANISOTROPY = {"tracking_noise_snow_anisotropy", "Snow anisotropy", "", .DOUBLE, 0, 1, 0.25, false, nil, "tracking_noise"},
    .TRACKING_NOISE_NOISE_INTENSITY = {"tracking_noise_noise_intensity", "Noise intensity", "", .DOUBLE, 0, 1, 0.25, true, nil, "tracking_noise"},

    .RINGING = {"ringing", "Ringing", "Ringing of an overly sharp low-pass filter", .BOOL, 0, 1, 1, false, nil, "ringing"},
    .RINGING_FREQUENCY = {"ringing_frequency", "Frequency", "", .DOUBLE, 0, 1, 0.45, false, nil, "ringing"},
    .RINGING_POWER = {"ringing_power", "Power", "", .DOUBLE, 1, 10, 4, false, nil, "ringing"},
    .RINGING_SCALE = {"ringing_scale", "Scale", "", .DOUBLE, 0, 10, 4, false, nil, "ringing"},

    .LUMA_NOISE = {"luma_noise", "Luma noise", "Noise of the luminance", .BOOL, 0, 1, 1, false, nil, "luma_noise"},
    .LUMA_NOISE_INTENSITY = {"luma_noise_intensity", "Intensity", "", .DOUBLE, 0, 1, 0.01, true, nil, "luma_noise"},
    .LUMA_NOISE_FREQUENCY = {"luma_noise_frequency", "Frequency", "", .DOUBLE, 0, 1, 0.5, false, nil, "luma_noise"},
    .LUMA_NOISE_DETAIL = {"luma_noise_detail", "Detail", "", .INT, 1, 5, 1, false, nil, "luma_noise"},

    .CHROMA_NOISE = {"chroma_noise", "Chroma noise", "Noise of the chrominance", .BOOL, 0, 1, 1, false, nil, "chroma_noise"},
    .CHROMA_NOISE_INTENSITY = {"chroma_noise_intensity", "Intensity", "", .DOUBLE, 0, 1, 0.1, true, nil, "chroma_noise"},
    .CHROMA_NOISE_FREQUENCY = {"chroma_noise_frequency", "Frequency", "", .DOUBLE, 0, 0.5, 0.05, false, nil, "chroma_noise"},
    .CHROMA_NOISE_DETAIL = {"chroma_noise_detail", "Detail", "", .INT, 1, 5, 2, false, nil, "chroma_noise"},

    .CHROMA_PHASE_ERROR = {"chroma_phase_error", "Chroma phase error", "", .DOUBLE, 0, 1, 0, false, nil, ""},
    .CHROMA_PHASE_NOISE = {"chroma_phase_noise", "Chroma phase noise", "", .DOUBLE, 0, 1, 0.001, true, nil, ""},
    .CHROMA_DELAY_HORIZONTAL = {"chroma_delay_horizontal", "Chroma delay (horizontal)", "Shift the color sideways, in pixels", .DOUBLE, -40, 40, 0, false, nil, ""},
    .CHROMA_DELAY_VERTICAL = {"chroma_delay_vertical", "Chroma delay (vertical)", "Shift the color down, in rows", .INT, -20, 20, 0, false, nil, ""},

    .VHS = {"vhs", "VHS emulation", "Tape speed, chroma loss, sharpening and edge waves of a VHS tape", .BOOL, 0, 1, 1, false, nil, "vhs"},
    .VHS_TAPE_SPEED = {"vhs_tape_speed", "Tape speed", "", .CHOICE, 0, 3, 2, false, TAPE_OPTIONS, "vhs"},
    .VHS_CHROMA_LOSS = {"vhs_chroma_loss", "Chroma loss", "Chance that a line loses its color", .DOUBLE, 0, 1, 0.000025, true, nil, "vhs"},
    .VHS_SHARPEN = {"vhs_sharpen", "Sharpen", "", .BOOL, 0, 1, 1, false, nil, "vhs"},
    .VHS_SHARPEN_INTENSITY = {"vhs_sharpen_intensity", "Sharpen intensity", "", .DOUBLE, 0, 5, 0.25, false, nil, "vhs"},
    .VHS_SHARPEN_FREQUENCY = {"vhs_sharpen_frequency", "Sharpen frequency", "", .DOUBLE, 0.5, 4, 1, false, nil, "vhs"},
    .VHS_EDGE_WAVE = {"vhs_edge_wave", "Edge wave", "", .BOOL, 0, 1, 1, false, nil, "vhs"},
    .VHS_EDGE_WAVE_INTENSITY = {"vhs_edge_wave_intensity", "Edge wave intensity", "", .DOUBLE, 0, 20, 0.5, false, nil, "vhs"},
    .VHS_EDGE_WAVE_SPEED = {"vhs_edge_wave_speed", "Edge wave speed", "", .DOUBLE, 0, 10, 4, false, nil, "vhs"},
    .VHS_EDGE_WAVE_FREQUENCY = {"vhs_edge_wave_frequency", "Edge wave frequency", "", .DOUBLE, 0, 0.5, 0.05, false, nil, "vhs"},
    .VHS_EDGE_WAVE_DETAIL = {"vhs_edge_wave_detail", "Edge wave detail", "", .INT, 1, 5, 2, false, nil, "vhs"},

    .CHROMA_VERT_BLEND = {"chroma_vert_blend", "Vertically blend chroma", "Blend the color of a row with the row before it", .BOOL, 0, 1, 0, false, nil, ""},
    .CHROMA_LOWPASS_OUT = {"chroma_lowpass_out", "Chroma low-pass out", "Low-pass filter of the output chrominance", .CHOICE, 0, 2, 2, false, CHROMA_LOWPASS_OPTIONS, ""},

    .SCALE = {"scale", "Scale", "Scale the effect by these factors", .BOOL, 0, 1, 1, false, nil, "scale"},
    .SCALE_HORIZONTAL = {"scale_horizontal", "Horizontal scale", "", .DOUBLE, 0.125, 8, 1, false, nil, "scale"},
    .SCALE_VERTICAL = {"scale_vertical", "Vertical scale", "", .DOUBLE, 0.125, 8, 1, false, nil, "scale"},
    .SCALE_WITH_VIDEO_SIZE = {"scale_with_video_size", "Scale with video size", "Scale the effect with the height of the picture (480 rows are scale 1)", .BOOL, 0, 1, 0, false, nil, "scale"},
    .RF = {"rf", "RF input", "The picture reaches the television through its antenna socket, as from a game console or a VCR (the knobs are ours, the idea is from NTSCRT)", .BOOL, 0, 1, 0, false, nil, "rf"},
    .RF_GHOST = {"rf_ghost", "Ghost", "A reflection of the signal that arrives later: a second, fainter picture with colour of its own", .DOUBLE, 0, 1, 0.25, false, nil, "rf"},
    .RF_GHOST_DELAY = {"rf_ghost_delay", "Ghost delay", "Samples between the picture and its ghost", .INT, 1, 64, 12, false, nil, "rf"},
    .RF_CRAWL = {"rf_crawl", "Edge crawl", "Crawling colour fringes and outlines at hard edges", .DOUBLE, 0, 1, 0.4, false, nil, "rf"},
    .RF_COLOR = {"rf_color", "Color", "The colour of the picture: 0 grey, 1 as sent, more is garish", .DOUBLE, 0, RF_COLOR_MOST, 1, false, nil, "rf"},
    .RF_SMEAR = {"rf_smear", "Tuner smear", "The colour arrives late and is drawn out to the right", .DOUBLE, 0, 1, 0, false, nil, "rf"},
    .RF_SOFT = {"rf_soft", "Softness", "The bandwidth of the brightness comes down: fine detail goes", .DOUBLE, 0, 1, 0, false, nil, "rf"},
    .RF_OFFSET = {"rf_offset", "Tuner offset", "The set is tuned off the channel: the colour weakens and wanders", .DOUBLE, 0, 1, 0, false, nil, "rf"},
    .TV = {"tv", "TV sync", "The television loses its hold on the picture: it rolls, slides, tears, leans and hums (the knobs are from NTSCRT, the shapes are ours)", .BOOL, 0, 1, 0, false, nil, "tv"},
    .TV_ROLL = {"tv_roll", "Vertical hold", "Near the middle the picture holds; past a tenth either way it rolls, a black bar crossing it", .DOUBLE, -1, 1, 0, false, nil, "tv"},
    .TV_SLIDE = {"tv_slide", "Horizontal hold", "Off the middle the picture slides sideways; past 0.6 the lock breaks and it tears into slanted bands with wild colour", .DOUBLE, -1, 1, 0, false, nil, "tv"},
    .TV_BEND = {"tv_bend", "Flagging", "The top of the picture leans sideways", .DOUBLE, 0, 1, 0, false, nil, "tv"},
    .TV_HUM = {"tv_hum", "Hum bars", "Bars of light and dark drift up the picture and bend it", .DOUBLE, 0, 1, 0, false, nil, "tv"},
    .TV_TEAR = {"tv_tear", "Tearing", "How often a band of rows jumps sideways for a frame", .DOUBLE, 0, 1, 0, false, nil, "tv"},
    .TV_MODEL = {"tv_model", "TV model", "Approximation draws each warp directly from the constants below; Simulation runs the two sync circuits of a set (oscillators, a lock range and the AFC)", .CHOICE, 0, 1, 0, false, TV_MODEL_OPTIONS, "tv"},
    .TV_AFC = {"tv_afc", "AFC response", "How quickly the horizontal loop follows timing changes: a slow set bends at the top of the picture on a VCR, a fast one jitters (simulation)", .DOUBLE, 0, 1, 0.5, false, nil, "tv"},
    .TV_BAR = {"tv_bar", "Blanking bar", "Height of the black bar of a rolling picture, a share of the height (both models)", .DOUBLE, 0, 0.3, 0.07, false, nil, "tv"},
    .TV_HUM_BARS = {"tv_hum_bars", "Hum bars", "Bars on the picture (both models)", .INT, 1, 12, 3, false, nil, "tv"},
    .TV_HUM_DRIFT = {"tv_hum_drift", "Hum drift", "Bars the hum moves up a frame (both models)", .DOUBLE, -0.5, 0.5, 0.04, false, nil, "tv"},
    .TV_HUM_LEVEL = {"tv_hum_level", "Hum brightness", "The brightness swing of the bars at the top of the knob (both models)", .DOUBLE, 0, 1, 0.25, false, nil, "tv"},
    .TV_ROLL_LOCK = {"tv_roll_lock", "Roll lock (approximation)", "The knob where the picture starts to roll", .DOUBLE, 0.01, 0.5, 0.1, false, nil, "tv"},
    .TV_ROLL_MOST = {"tv_roll_most", "Roll speed (approximation)", "Picture heights a frame at the top of the knob", .DOUBLE, 0.01, 1, 0.3, false, nil, "tv"},
    .TV_SLIDE_LOCK = {"tv_slide_lock", "Slide lock (approximation)", "The knob where the lock breaks", .DOUBLE, 0.1, 0.95, 0.6, false, nil, "tv"},
    .TV_SLIDE_MOST = {"tv_slide_most", "Slide range (approximation)", "Picture widths the picture slides inside of the lock range at its end", .DOUBLE, 0, 0.5, 0.15, false, nil, "tv"},
    .TV_SLIDE_SLANT = {"tv_slide_slant", "Slant (approximation)", "Picture widths the slant adds down the picture at the top of the knob", .DOUBLE, 0, 4, 0.8, false, nil, "tv"},
    .TV_BEND_MOST = {"tv_bend_most", "Lean (approximation)", "Picture widths the top row leans at the top of the flagging knob", .DOUBLE, 0, 0.5, 0.12, false, nil, "tv"},
    .TV_BEND_REACH = {"tv_bend_reach", "Lean reach (approximation)", "Share of the height the lean dies out over", .DOUBLE, 0.01, 1, 0.1, false, nil, "tv"},
    .TV_HUM_BEND = {"tv_hum_bend", "Hum bend (approximation)", "Picture widths the hum bars bend the picture by", .DOUBLE, 0, 0.2, 0.02, false, nil, "tv"},
    .TV_V_LOCK = {"tv_v_lock", "Vertical lock range (simulation)", "How far the vertical oscillator may run off and still be pulled in by the sync pulses (fractions of a field)", .DOUBLE, 0.001, 0.1, 0.015, false, nil, "tv"},
    .TV_V_BUILT_IN = {"tv_v_built_in", "Vertical built-in detune (simulation)", "How far off a set runs with the knob in the middle", .DOUBLE, 0, 0.02, 0.002, false, nil, "tv"},
    .TV_V_MOST = {"tv_v_most", "Vertical detune at the end (simulation)", "The detune at the end of the knob: sets the roll speed", .DOUBLE, 0.01, 0.5, 0.1, false, nil, "tv"},
    .TV_H_KNEE = {"tv_h_knee", "Horizontal knee (simulation)", "The knob where the free running offset outgrows what the integral term can take away", .DOUBLE, 0.05, 0.95, 0.35, false, nil, "tv"},
    .TV_H_MOST = {"tv_h_most", "Horizontal offset past the knee (simulation)", "Widths a row the offset grows from the knee to the end of the knob", .DOUBLE, 0.001, 0.2, 0.0265, false, nil, "tv"},
    .TV_KP = {"tv_kp", "Loop gain (simulation)", "Proportional gain of the horizontal loop with the AFC at 0 (10 times that at 1)", .DOUBLE, 0.005, 0.2, 0.04, false, nil, "tv"},
    .TV_KI_RATIO = {"tv_ki_ratio", "Loop damping (simulation)", "Proportional gain over the square root of the integral gain: larger settles slower", .DOUBLE, 0.5, 4, 1.4, false, nil, "tv"},
    .TV_H_HUM = {"tv_h_hum", "Hum pull (simulation)", "Picture widths the hum pulls the detector by", .DOUBLE, 0, 0.5, 0.05, false, nil, "tv"},
    .TV_H_JUMP = {"tv_h_jump", "Head switch jump (simulation)", "Picture widths the timing jumps at the end of a field at the top of the flagging knob", .DOUBLE, 0, 0.5, 0.12, false, nil, "tv"},
    .TV_HEAD_ROWS = {"tv_head_rows", "Head switch rows (simulation)", "Rows at the end of a field the jump lasts", .INT, 1, 24, 6, false, nil, "tv"},
    .RESOLUTION = {"resolution", "Low resolution", "The picture is taken down to a few columns and drawn back at its size with square pixels (the Downscale stage of NTSCRT)", .BOOL, 0, 1, 0, false, nil, "resolution"},
    .RESOLUTION_WIDTH = {"resolution_width", "Width", "Columns of the low resolution picture (never more than the picture has); the rows keep its shape", .INT, 8, 1024, 160, false, nil, "resolution"},
    .RESOLUTION_ALIASING = {"resolution_aliasing", "Aliasing", "The sensor reads points instead of whole blocks (up to 50%), with red, green and blue a third of a texel apart (false colour, moire); above 50% the finest detail is boosted at each point", .DOUBLE, 0, 1, 0, false, nil, "resolution"},
    .RESOLUTION_METHOD = {"resolution_method", "Method", "How the picture is taken down: Nearest is chunky, Area averages every block, the others are filters", .CHOICE, 0, 5, 5, false, RESOLUTION_OPTIONS, "resolution"},
    .CRT = {"crt", "CRT", "The picture on a cathode ray tube: glow, scanlines, curved glass, phosphor mask (the CRT stage of NTSCRT, a look of our own with the same knobs)", .BOOL, 0, 1, 0, false, nil, "crt"},
    .CRT_LOOK = {"crt_look", "Look", "A look that resembles one of the CRT shaders of NTSCRT (fitted to their renders of a test picture): it sets the gammas, boost, beam, glow and mask and overrides those controls; the lines, phosphor size, glass and noise stay yours", .CHOICE, 0, 10, 0, false, CRT_LOOK_OPTIONS, "crt"},
    .CRT_LUT = {"crt_lut", "Colour table", "The colours go through a table measured from the first pass of crt-hyllian (a Sony Wega look: a cool white and colours that leak into their neighbours) before the input gamma", .BOOL, 0, 1, 0, false, nil, "crt"},
    .CRT_MATRIX_RR = {"crt_matrix_rr", "Colour: red from red", "Colour matrix, in linear light before the glow and the beam: how much of the input red the red output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 1, false, nil, "crt"},
    .CRT_MATRIX_RG = {"crt_matrix_rg", "Colour: red from green", "Colour matrix, in linear light before the glow and the beam: how much of the input green the red output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_RB = {"crt_matrix_rb", "Colour: red from blue", "Colour matrix, in linear light before the glow and the beam: how much of the input blue the red output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_GR = {"crt_matrix_gr", "Colour: green from red", "Colour matrix, in linear light before the glow and the beam: how much of the input red the green output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_GG = {"crt_matrix_gg", "Colour: green from green", "Colour matrix, in linear light before the glow and the beam: how much of the input green the green output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 1, false, nil, "crt"},
    .CRT_MATRIX_GB = {"crt_matrix_gb", "Colour: green from blue", "Colour matrix, in linear light before the glow and the beam: how much of the input blue the green output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_BR = {"crt_matrix_br", "Colour: blue from red", "Colour matrix, in linear light before the glow and the beam: how much of the input red the blue output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_BG = {"crt_matrix_bg", "Colour: blue from green", "Colour matrix, in linear light before the glow and the beam: how much of the input green the blue output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 0, false, nil, "crt"},
    .CRT_MATRIX_BB = {"crt_matrix_bb", "Colour: blue from blue", "Colour matrix, in linear light before the glow and the beam: how much of the input blue the blue output takes (the identity leaves the colours alone; a TV's primaries mix a little of the other colours into each)", .DOUBLE, -0.5, 1.5, 1, false, nil, "crt"},
    .CRT_INPUT_GAMMA = {"crt_input_gamma", "Input gamma", "The gamma the picture is taken to be in; it is turned to linear light with it", .DOUBLE, 1, 3, 2.4, false, nil, "crt"},
    .CRT_OUTPUT_GAMMA = {"crt_output_gamma", "Output gamma", "The gamma of the display", .DOUBLE, 1, 3, 2.2, false, nil, "crt"},
    .CRT_BOOST = {"crt_boost", "Boost", "Gain of the picture after the scanlines and the mask darkened it", .DOUBLE, 0.5, 3, 1.1, false, nil, "crt"},
    .CRT_LINES = {"crt_lines", "Scanlines", "Lines of the picture; 0 is the rows of the Low resolution picture, or all rows (then the beam leaves no gaps)", .INT, 0, 1024, 0, false, nil, "crt"},
    .CRT_COLUMNS = {"crt_columns", "Source columns", "Columns of the picture the CRT reads, each drawn as a soft spot (the shader samples a texture of the source's size at the output size); 0 is the width of the Low resolution picture, or all columns", .INT, 0, 4096, 0, false, nil, "crt"},
    .CRT_SCAN_MIN = {"crt_scan_min", "Beam size, dark", "How wide the beam is on a dark picture: smaller leaves wider gaps", .DOUBLE, 0.1, 2, 0.5, false, nil, "crt"},
    .CRT_SCAN_MAX = {"crt_scan_max", "Beam size, bright", "How wide the beam is on a bright picture", .DOUBLE, 0.2, 3, 1.5, false, nil, "crt"},
    .CRT_SCAN_SHAPE = {"crt_scan_shape", "Beam shape", "1 is a Gaussian beam, more is flatter with sharper edges", .DOUBLE, 0.5, 4, 1, false, nil, "crt"},
    .CRT_GLOW = {"crt_glow", "Glow", "How much light bleeds into the neighbors of a bright spot", .DOUBLE, 0, 1, 0.1, false, nil, "crt"},
    .CRT_GLOW_LATE = {"crt_glow_late", "Glow after the mask", "The glow is added after the scanlines and the mask (the diffusion of crt-royale): its skirt carries no scanline gaps and no mask pattern; the glow blurs the masked picture, so the mask's average brightness counts", .BOOL, 0, 1, 0, false, nil, "crt"},
    .CRT_GLOW_RADIUS = {"crt_glow_radius", "Glow radius", "How far it bleeds, a share of the picture width", .DOUBLE, 0, 0.1, 0.01, false, nil, "crt"},
    .CRT_BEAM = {"crt_beam", "Beam model", "Rows: every row of the picture is lit by the beam of its own scanline. Two lines: a row between two scanlines takes the light of both (the beam model of Hyllian's CRT shader, MIT licence): a bright line bleeds into the gap, a thin beam on a dark line leaves wide gaps", .CHOICE, 0, 2, 0, false, CRT_BEAM_OPTIONS, "crt"},
    .CRT_SCAN_PHASE = {"crt_scan_phase", "Beam position", "Where the middle of a scanline lies, a share of a line (0: halfway between the rows of a line of an even number of rows; 0.125 with 4 rows a line puts it on a row, as the aperture shader does)", .DOUBLE, -0.5, 0.5, 0, false, nil, "crt"},
    .CRT_MASK = {"crt_mask", "Phosphor mask", "The mask in front of the glass: stripes, slots or dots of red, green and blue; the pair is two pixel columns, magenta then green; the alternate lights red on even and blue on odd columns; the coupled triad takes the nine gains below (each pixel column of a repeating red, green, blue triad has its own gain for every channel, so light can spread unevenly to the neighbours)", .CHOICE, 0, 8, 0, false, CRT_MASK_OPTIONS, "crt"},
    .CRT_BLOOM = {"crt_bloom", "Bloom", "Spreads the light of bright pixels sideways instead of clipping it (the bright pass of crt-royale): the more a pixel would clip, the larger the share that is blurred, so bright areas lose the fringe of the mask. The value is how much of a pixel's light counts when that share is decided (0.8 in crt-royale); 0 is off", .DOUBLE, 0, 2, 0, false, nil, "crt"},
    .CRT_BLOOM_SIGMA = {"crt_bloom_sigma", "Bloom spread", "How far the bloom spreads, in pixels", .DOUBLE, 0.3, 6, 1.5, false, nil, "crt"},
    .CRT_TRIAD_RR = {"crt_triad_rr", "Triad: red phosphor, red", "Coupled triad mask: the gain of the red channel on a pixel column of the red phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 1.5, false, nil, "crt"},
    .CRT_TRIAD_RG = {"crt_triad_rg", "Triad: red phosphor, green", "Coupled triad mask: the gain of the green channel on a pixel column of the red phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_RB = {"crt_triad_rb", "Triad: red phosphor, blue", "Coupled triad mask: the gain of the blue channel on a pixel column of the red phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_GR = {"crt_triad_gr", "Triad: green phosphor, red", "Coupled triad mask: the gain of the red channel on a pixel column of the green phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_GG = {"crt_triad_gg", "Triad: green phosphor, green", "Coupled triad mask: the gain of the green channel on a pixel column of the green phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 1.5, false, nil, "crt"},
    .CRT_TRIAD_GB = {"crt_triad_gb", "Triad: green phosphor, blue", "Coupled triad mask: the gain of the blue channel on a pixel column of the green phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_BR = {"crt_triad_br", "Triad: blue phosphor, red", "Coupled triad mask: the gain of the red channel on a pixel column of the blue phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_BG = {"crt_triad_bg", "Triad: blue phosphor, green", "Coupled triad mask: the gain of the green channel on a pixel column of the blue phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 0.5, false, nil, "crt"},
    .CRT_TRIAD_BB = {"crt_triad_bb", "Triad: blue phosphor, blue", "Coupled triad mask: the gain of the blue channel on a pixel column of the blue phosphor (columns repeat red, green, blue)", .DOUBLE, 0, 4, 1.5, false, nil, "crt"},
    .CRT_MASK_DARK = {"crt_mask_dark", "Mask, dark", "The gain behind a phosphor that is not lit", .DOUBLE, 0, 1, 0.5, false, nil, "crt"},
    .CRT_MASK_LIGHT = {"crt_mask_light", "Mask, lit", "The gain behind the lit one", .DOUBLE, 1, 3, 1.5, false, nil, "crt"},
    .CRT_MASK_SIZE = {"crt_mask_size", "Mask size", "Pixels of one phosphor", .INT, 1, 8, 1, false, nil, "crt"},
    .CRT_CURVATURE = {"crt_curvature", "Curved glass", "The screen is barrel shaped with rounded corners", .BOOL, 0, 1, 0, false, nil, "crt"},
    .CRT_WARP_X = {"crt_warp_x", "Curvature, horizontal", "How much the glass bends sideways", .DOUBLE, 0, 0.5, 0.031, false, nil, "crt"},
    .CRT_WARP_Y = {"crt_warp_y", "Curvature, vertical", "How much the glass bends up and down", .DOUBLE, 0, 0.5, 0.041, false, nil, "crt"},
    .CRT_CORNER_SIZE = {"crt_corner_size", "Corner size", "How round the corners of the glass are", .DOUBLE, 0, 0.2, 0.01, false, nil, "crt"},
    .CRT_CORNER_SMOOTH = {"crt_corner_smooth", "Corner smoothness", "How sharp the edge of the corner is (larger is sharper)", .DOUBLE, 50, 1000, 1000, false, nil, "crt"},
    .CRT_FAST = {"crt_fast", "Fast curves", "The gamma curves and the beam of the scanlines through tables with interpolation instead of a power for every pixel: about twice as fast, the pictures differ from the exact ones by less than a level of 8 bits", .BOOL, 0, 1, 1, false, nil, "crt"},
    .CRT_FAST_GLOW = {"crt_fast_glow", "Fast glow", "The glow as three box blurs (a cost that does not grow with the radius) instead of the Gaussian: about 5 times faster, a slightly different shape of the bleed", .BOOL, 0, 1, 1, false, nil, "crt"},
    .CRT_ANTI_ALIAS = {"crt_anti_alias", "Anti-aliased lines", "Every row takes the average of the beam over its height instead of its value at the middle: no beat pattern when the lines do not divide the rows evenly (4.5 rows to a line)", .BOOL, 0, 1, 0, false, nil, "crt"},
    .CRT_NOISE = {"crt_noise", "Screen noise", "Fine noise on the screen", .DOUBLE, 0, 0.2, 0.02, false, nil, "crt"},
    .CAMERA = {"camera", "Camera", "The camera that took the picture: grain, smear, white balance, colour, tone, sharpening (the capture half of the Digital video stage of NTSCRT; the arithmetic is ours)", .BOOL, 0, 1, 0, false, nil, "camera"},
    .CAMERA_NOISE = {"camera_noise", "Sensor noise", "Grain of a small sensor, much stronger in the colour; new every frame", .DOUBLE, 0, 1, 0.4, false, nil, "camera"},
    .CAMERA_LOW_LIGHT = {"camera_low_light", "Low-light noise", "The grain grows in dark parts, up to 8 times (needs sensor noise)", .DOUBLE, 0, 1, 0, false, nil, "camera"},
    .CAMERA_REDUCTION = {"camera_reduction", "Noise reduction", "The camera smooths its grain away, and fine detail with it", .DOUBLE, 0, 1, 0.5, false, nil, "camera"},
    .CAMERA_SMEAR = {"camera_smear", "Vertical smear", "Light of a very bright spot leaks into its whole column", .DOUBLE, 0, 1, 0, false, nil, "camera"},
    .CAMERA_RESPONSE = {"camera_response", "CCD response", "The tone of a camcorder: more gain and a soft knee that rolls the highlights off", .DOUBLE, 0, 1, 0, false, nil, "camera"},
    .CAMERA_WHITE_BALANCE = {"camera_white_balance", "White balance", "Warm (positive) or cool (negative)", .DOUBLE, -1, 1, 0, false, nil, "camera"},
    .CAMERA_TINT = {"camera_tint", "Tint", "Magenta (positive) or green (negative)", .DOUBLE, -1, 1, 0, false, nil, "camera"},
    .CAMERA_SATURATION = {"camera_saturation", "Saturation", "Colour strength", .DOUBLE, 0, 2, 1, false, nil, "camera"},
    .CAMERA_SHARPEN = {"camera_sharpen", "Sharpening", "The detail circuit: bright and dark halos at edges", .DOUBLE, 0, 1, 0, false, nil, "camera"},
    .CAMERA_FIELDS = {"camera_fields", "Fields", "Interlaced cameras record every frame as two fields of alternate lines taken a moment apart. One field keeps just the even lines, each shown twice; Woven shows both, so what moved between them breaks into comb teeth; Blended mixes them 1-2-1, the cheap deinterlacing (the earlier field comes from the frame before; RGB and RGBA pictures)", .CHOICE, 0, 3, 0, false, CAMERA_FIELD_OPTIONS, "camera"},
    .CAMERA_SENSOR = {"camera_sensor", "Sensor", "Three chips read red, green and blue everywhere. One chip (webcam) has a mosaic of colour filters, each pixel sees one colour and guesses the other two from its neighbours: fine detail and edges get false colour and a zipper. One chip (camcorder) has cyan, yellow, magenta and green filters read two rows at a time, the colour on alternate lines: it has half the detail and lags a line, smearing down at horizontal edges. The sensor noise goes through the same reconstruction, so its colour grain comes out in blotches", .CHOICE, 0, 2, 0, false, CAMERA_SENSOR_OPTIONS, "camera"},
    .CAMERA_FRAME_RATE = {"camera_frame_rate", "Frame rate", "Frames a second the camera takes; the picture holds until its next frame (0 takes every frame of the source)", .DOUBLE, 0, 120, 0, false, nil, "camera"},
    .CAMERA_HALO = {"camera_halo", "Halo width", "How far the halos reach, in pixels (needs sharpening)", .DOUBLE, 1, 4, 1, false, nil, "camera"},
    .COMPRESSION = {"compression", "Compression", "The picture after a lossy video codec: blocks, subsampled colour, deblocking, generations, lost data (the compression half of the Digital video stage of NTSCRT; what needs earlier frames is not here)", .BOOL, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_CODEC = {"compression_codec", "Codec", "How the picture is compressed: DCT blocks (MPEG, JPEG, DV) or block colours, Microsoft Video 1 (1992): every 4 x 4 block becomes one, two or eight flat 15 bit colours, the early CD-ROM look (it keeps full colour and has no deblocking; block size, chroma and deblocking are ignored)", .CHOICE, 0, 1, 0, false, COMPRESSION_CODEC_OPTIONS, "compression"},
    .COMPRESSION_BLOCK = {"compression_block", "Block size", "The size of the blocks the picture is compressed in: 4, 8 (MPEG, JPEG, DV) or 16 pixels", .CHOICE, 0, 2, 1, false, COMPRESSION_BLOCK_OPTIONS, "compression"},
    .COMPRESSION_CHROMA = {"compression_chroma", "Color", "How much colour detail is kept against brightness detail", .CHOICE, 0, 3, 2, false, COMPRESSION_CHROMA_OPTIONS, "compression"},
    .COMPRESSION_UPSAMPLING = {"compression_upsampling", "Color decode", "How the decoder scales the colour back up: Smooth interpolates, Blocky repeats each sample (needs Color below 4:4:4)", .CHOICE, 0, 1, 0, false, COMPRESSION_UPSAMPLING_OPTIONS, "compression"},
    .COMPRESSION_QUALITY = {"compression_quality", "Quality", "How finely each block keeps its detail (the quantiser of JPEG): lower turns blocks into flat tiles and rings edges", .DOUBLE, 0, 1, 0.749, false, nil, "compression"},
    .COMPRESSION_DEBLOCKING = {"compression_deblocking", "Deblocking", "The decoder smooths block edges, as H.264 does; real edges stay", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_GENERATIONS = {"compression_generations", "Generations", "How many more times the picture is coded again with the blocks a few pixels elsewhere", .INT, 0, 20, 0, false, nil, "compression"},
    .COMPRESSION_LOSS = {"compression_loss", "Data loss", "Blocks the decoder did not get (shown as set by Lost blocks show)", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_LOSS_PATTERN = {"compression_loss_pattern", "Loss pattern", "Packets: runs of blocks in reading order. DV tape: single blocks. Clogged head: whole rows of blocks", .CHOICE, 0, 2, 0, false, COMPRESSION_PATTERN_OPTIONS, "compression"},
    .COMPRESSION_CONCEALMENT = {"compression_concealment", "Lost blocks show", "What the decoder puts where data was lost. Last picture shows the source frame before (the picture the decoder still holds); a host that gives no earlier frame shows the block as it is", .CHOICE, 0, 3, 0, false, COMPRESSION_CONCEALMENT_OPTIONS, "compression"},
    .COMPRESSION_BIT_ERRORS = {"compression_bit_errors", "Bit errors", "Damaged data decoded wrong: striped blocks, level errors that carry on along the row", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_KEYFRAMES = {"compression_keyframes", "Keyframe interval", "Seconds between whole pictures. Between them the codec sends what moved, so lost blocks, thrown away keyframes and added motion stay until the next one; the plug-in finds them again from the last keyframe the decoder got, which costs time (0 codes every frame alone)", .DOUBLE, 0, 10, 0, false, nil, "compression"},
    .COMPRESSION_DATAMOSH = {"compression_datamosh", "Datamosh", "The chance that a keyframe is thrown away: the changes that follow are applied to the old picture, motion drags the previous scene around (needs a keyframe interval)", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_MOSH_MOTION = {"compression_mosh_motion", "Added motion", "Motion the decoder is told about that never happened, repeated until the next keyframe: the picture melts along it (needs a keyframe interval; turn up Datamosh to keep keyframes from repairing it)", .CHOICE, 0, 4, 0, false, COMPRESSION_MOTION_OPTIONS, "compression"},
    .COMPRESSION_MOSH_REUSE = {"compression_mosh_reuse", "Reuse the frame before", "Playing forward, build on the last frame instead of replaying every frame since the keyframe: much faster, and the same picture unless a source frame before the last one was changed while the effect stayed on a later frame (the source of the last frame is checked)", .BOOL, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_BITRATE = {"compression_bitrate", "Bitrate limit", "A real budget of bits, counted from what the coding takes: 0 is no limit, up the slider it tightens from about 2 bits a pixel to a hundredth of one. A picture that needs more is quantised coarser until it fits, as far as about quality 46%. With keyframes the buffer can be borrowed from; tighter still the codec skips frames and the picture freezes", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_FIXED_BITRATE = {"compression_fixed_bitrate", "Fixed bitrate", "How strictly the codec keeps to a fixed bitrate: busy pictures (detail, motion, grain) get coarser steps, calm ones finer", .DOUBLE, 0, 1, 0, false, nil, "compression"},
    .COMPRESSION_BUFFER = {"compression_buffer", "Buffer", "Seconds of bits a keyframe or a burst of motion may borrow, paid back by the frames after it; small: they collapse into blocks, large: the picture sags later (needs the bitrate limit and a keyframe interval)", .DOUBLE, 0, 5, 1, false, nil, "compression"},
    .COMPRESSION_MOSH_SPEED = {"compression_mosh_speed", "Motion speed", "How fast the added motion pushes the picture and which way (right or left, down or up, out or in, clockwise or counterclockwise); at 100% the edge moves a fortieth of the width a frame", .DOUBLE, -1, 1, 0.5, false, nil, "compression"},
    .VCR_DECK = {"vcr_deck", "VCR deck", "The picture played from a VHS tape in a VCR: tape wear and flaws, head dirt, skew, tracking (the Deck and Tape knobs of the Glitch stage of NTSCRT; the defects are drawn directly, not followed through time)", .BOOL, 0, 1, 0, false, nil, "vcr"},
    .VCR_SEED = {"vcr_seed", "Cassette", "Which cassette: its flaws are in other places", .INT, 0, 999, 1, false, nil, "vcr"},
    .VCR_SPEED = {"vcr_speed", "Recorded at", "The tape speed it was recorded at: LP and EP are softer and noisier, flaws take longer to pass, tracking errors are forgiven less", .CHOICE, 0, 2, 0, false, VCR_SPEED_OPTIONS, "vcr"},
    .VCR_GENERATION = {"vcr_generation", "Generation", "How many times the picture was dubbed from tape to tape before this one", .CHOICE, 0, 3, 0, false, VCR_GENERATION_OPTIONS, "vcr"},
    .VCR_WEAR = {"vcr_wear", "Wear", "Age and plays: a rippling grain over the picture and flakes of missing coating (dropouts)", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_FLAWS = {"vcr_flaws", "Oxide flaws", "Pinholes and flakes in the coating: dropouts, somewhere new every field, a blizzard at the top", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_SCRATCHES = {"vcr_scratches", "Scratches", "Lines of lost signal along the tape, at the same heights for a stretch of it", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_CREASES = {"vcr_creases", "Creases", "Folds across the tape: lines of lost signal that climb the picture, with a timing jump below them", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_EDGE_DAMAGE = {"vcr_edge_damage", "Edge damage", "Stretches of the tape with crinkled edges: noise at the bottom and the top while they pass; only a high setting reaches far into the picture", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_MOLD = {"vcr_mold", "Mold", "Colonies of mold on the tape: ragged patches of lost signal as it passes them", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_STICKY = {"vcr_sticky", "Sticky shed", "Gummy patches: the tape drags, the picture leans more and more and then lurches back", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_VASELINE = {"vcr_vaseline", "Vaseline", "A greasy film over stretches of the tape, which the heads carry on with them: noise over large parts of the picture", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_HEAD_WEAR = {"vcr_head_wear", "Head wear", "A rippling grain with more colour noise, a little different every frame", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_HEAD_DIRT = {"vcr_head_dirt", "Head dirt", "Debris on the heads: one head can be clogged while the other is clear, so every other field fails", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_DIRT_BUILDUP = {"vcr_dirt_buildup", "Dirt buildup", "How readily the heads collect what the tape sheds", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_HEAD_MISMATCH = {"vcr_head_mismatch", "Head mismatch", "One head reads a weaker signal than the other: the picture flickers between them", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_HEAD_SWITCH = {"vcr_head_switch", "Head switching", "Microseconds the two heads are off: the bottom lines jump sideways", .DOUBLE, 0, 8, 0, false, nil, "vcr"},
    .VCR_BACK_TENSION = {"vcr_back_tension", "Back tension", "Tight hooks the top of the picture sideways, slack makes it wave and adds noise", .DOUBLE, -1, 1, 0, false, nil, "vcr"},
    .VCR_FLUTTER = {"vcr_flutter", "Flutter", "A tired transport: the verticals bow and sway", .DOUBLE, 0, 1, 0, false, nil, "vcr"},
    .VCR_TRACKING = {"vcr_tracking", "Tracking", "The tracking control: the further off, the more grain and colour noise; near the ends the picture drowns and loses its colour", .DOUBLE, -1, 1, 0, false, nil, "vcr"},
    .VCR_SEARCH = {"vcr_search", "Search", "Fast-forward search at n times the speed: bars of noise without colour", .DOUBLE, 1, 9, 1, false, nil, "vcr"},
    .VCR_COMPENSATION = {"vcr_compensation", "Dropout compensation", "The deck fills a dropout from the line above; off, dropouts are black and white streaks", .BOOL, 0, 1, 1, false, nil, "vcr"},
}

ControlValues :: [Control]f64

// The default of every control
ControlDefaults :: proc() -> (values: ControlValues) {
    for info, control in CONTROLS { values[control] = info.default }
    return
}

// A value a host gave, held to the range of its control (an int is rounded)
ControlClamp :: proc(control: Control, value: f64) -> f64 {
    info: ControlInfo = CONTROLS[control]
    result: f64 = clamp(value, info.min, info.max)
    if info.kind != .DOUBLE { result = f64(int(result + 0.5)) if result >= 0 else f64(int(result - 0.5)) }
    return result
}

// The settings the values make
SettingsFromValues :: proc(values: ControlValues) -> (settings: Settings) {
    flag :: proc(values: ControlValues, control: Control) -> bool { return values[control] >= 0.5 }
    real :: proc(values: ControlValues, control: Control) -> f32 { return f32(values[control]) }
    whole :: proc(values: ControlValues, control: Control) -> int { return int(values[control]) }

    settings.random_seed = i32(values[.RANDOM_SEED])
    settings.use_field = UseField(whole(values, .USE_FIELD))
    settings.phase_shift, settings.phase_offset = PhaseShift(whole(values, .PHASE_SHIFT)), whole(values, .PHASE_OFFSET)
    settings.filter_type = FilterType(whole(values, .FILTER_TYPE))
    settings.input_luma_filter = LumaLowpass(whole(values, .INPUT_LUMA_FILTER))
    settings.chroma_lowpass_in = ChromaLowpass(whole(values, .CHROMA_LOWPASS_IN))
    settings.chroma_demodulation = ChromaDemodulation(whole(values, .CHROMA_DEMODULATION))
    settings.luma_smear = real(values, .LUMA_SMEAR)
    settings.composite_sharpening = real(values, .COMPOSITE_SHARPENING)
    settings.composite_noise = {flag(values, .COMPOSITE_NOISE), real(values, .COMPOSITE_NOISE_FREQUENCY), real(values, .COMPOSITE_NOISE_INTENSITY), whole(values, .COMPOSITE_NOISE_DETAIL)}
    settings.snow_intensity = real(values, .SNOW)
    settings.snow_anisotropy = real(values, .SNOW_ANISOTROPY)

    head: ^type_of(settings.head_switching) = &settings.head_switching
    head^ = {
        enabled = flag(values, .HEAD_SWITCHING), height = whole(values, .HEAD_SWITCHING_HEIGHT), offset = whole(values, .HEAD_SWITCHING_OFFSET),
        horizontal_shift = real(values, .HEAD_SWITCHING_HORIZONTAL_SHIFT), mid_line = flag(values, .HEAD_SWITCHING_MID_LINE),
        mid_line_position = real(values, .HEAD_SWITCHING_MID_LINE_POSITION), mid_line_jitter = real(values, .HEAD_SWITCHING_MID_LINE_JITTER),
    }
    settings.tracking_noise = {
        enabled = flag(values, .TRACKING_NOISE), height = whole(values, .TRACKING_NOISE_HEIGHT), wave_intensity = real(values, .TRACKING_NOISE_WAVE_INTENSITY),
        snow_intensity = real(values, .TRACKING_NOISE_SNOW_INTENSITY), snow_anisotropy = real(values, .TRACKING_NOISE_SNOW_ANISOTROPY), noise_intensity = real(values, .TRACKING_NOISE_NOISE_INTENSITY),
    }
    settings.ringing = {enabled = flag(values, .RINGING), frequency = real(values, .RINGING_FREQUENCY), power = real(values, .RINGING_POWER), intensity = real(values, .RINGING_SCALE)}
    settings.luma_noise = {flag(values, .LUMA_NOISE), real(values, .LUMA_NOISE_FREQUENCY), real(values, .LUMA_NOISE_INTENSITY), whole(values, .LUMA_NOISE_DETAIL)}
    settings.chroma_noise = {flag(values, .CHROMA_NOISE), real(values, .CHROMA_NOISE_FREQUENCY), real(values, .CHROMA_NOISE_INTENSITY), whole(values, .CHROMA_NOISE_DETAIL)}
    settings.chroma_phase_error = real(values, .CHROMA_PHASE_ERROR)
    settings.chroma_phase_noise = real(values, .CHROMA_PHASE_NOISE)
    settings.chroma_delay_horizontal = real(values, .CHROMA_DELAY_HORIZONTAL)
    settings.chroma_delay_vertical = whole(values, .CHROMA_DELAY_VERTICAL)
    settings.vhs = {
        enabled = flag(values, .VHS), tape_speed = TapeSpeed(whole(values, .VHS_TAPE_SPEED)), chroma_loss = real(values, .VHS_CHROMA_LOSS),
        sharpen = flag(values, .VHS_SHARPEN), sharpen_intensity = real(values, .VHS_SHARPEN_INTENSITY), sharpen_frequency = real(values, .VHS_SHARPEN_FREQUENCY),
        edge_wave = flag(values, .VHS_EDGE_WAVE), edge_wave_intensity = real(values, .VHS_EDGE_WAVE_INTENSITY), edge_wave_speed = real(values, .VHS_EDGE_WAVE_SPEED),
        edge_wave_frequency = real(values, .VHS_EDGE_WAVE_FREQUENCY), edge_wave_detail = whole(values, .VHS_EDGE_WAVE_DETAIL),
    }
    settings.chroma_vert_blend = flag(values, .CHROMA_VERT_BLEND)
    settings.signal = flag(values, .SIGNAL)
    settings.chroma_lowpass_out = ChromaLowpass(whole(values, .CHROMA_LOWPASS_OUT))
    settings.scale = {enabled = flag(values, .SCALE), horizontal = real(values, .SCALE_HORIZONTAL), vertical = real(values, .SCALE_VERTICAL), with_video_size = flag(values, .SCALE_WITH_VIDEO_SIZE)}
    settings.resolution = {enabled = flag(values, .RESOLUTION), width = whole(values, .RESOLUTION_WIDTH), method = ResolutionMethod(whole(values, .RESOLUTION_METHOD)), aliasing = real(values, .RESOLUTION_ALIASING)}
    settings.vcr = {
        enabled = flag(values, .VCR_DECK), seed = whole(values, .VCR_SEED), speed = VcrSpeed(whole(values, .VCR_SPEED)), generation = whole(values, .VCR_GENERATION),
        wear = real(values, .VCR_WEAR), flaws = real(values, .VCR_FLAWS), scratches = real(values, .VCR_SCRATCHES), creases = real(values, .VCR_CREASES),
        edge_damage = real(values, .VCR_EDGE_DAMAGE), mold = real(values, .VCR_MOLD), sticky = real(values, .VCR_STICKY), vaseline = real(values, .VCR_VASELINE),
        head_wear = real(values, .VCR_HEAD_WEAR), head_dirt = real(values, .VCR_HEAD_DIRT), dirt_buildup = real(values, .VCR_DIRT_BUILDUP), head_mismatch = real(values, .VCR_HEAD_MISMATCH),
        head_switch = real(values, .VCR_HEAD_SWITCH), back_tension = real(values, .VCR_BACK_TENSION), flutter = real(values, .VCR_FLUTTER), tracking = real(values, .VCR_TRACKING),
        search = real(values, .VCR_SEARCH), compensation = flag(values, .VCR_COMPENSATION),
    }
    settings.compression = {
        enabled = flag(values, .COMPRESSION), codec = CompCodec(whole(values, .COMPRESSION_CODEC)), block = 4 << uint(whole(values, .COMPRESSION_BLOCK)), chroma = ChromaSubsampling(whole(values, .COMPRESSION_CHROMA)),
        smooth = whole(values, .COMPRESSION_UPSAMPLING) == 0, quality = real(values, .COMPRESSION_QUALITY), deblocking = real(values, .COMPRESSION_DEBLOCKING),
        generations = whole(values, .COMPRESSION_GENERATIONS), loss = real(values, .COMPRESSION_LOSS), pattern = LossPattern(whole(values, .COMPRESSION_LOSS_PATTERN)),
        concealment = Concealment(whole(values, .COMPRESSION_CONCEALMENT)), bit_errors = real(values, .COMPRESSION_BIT_ERRORS),
        keyframes = real(values, .COMPRESSION_KEYFRAMES), datamosh = real(values, .COMPRESSION_DATAMOSH), motion = MoshMotion(whole(values, .COMPRESSION_MOSH_MOTION)), motion_speed = real(values, .COMPRESSION_MOSH_SPEED), reuse = flag(values, .COMPRESSION_MOSH_REUSE),
        bitrate = real(values, .COMPRESSION_BITRATE), strictness = real(values, .COMPRESSION_FIXED_BITRATE), buffer = real(values, .COMPRESSION_BUFFER),
    }
    if settings.compression.codec == .BLOCK_COLORS { settings.compression.block, settings.compression.chroma, settings.compression.deblocking = 4, .FULL, 0 }      // the structure of Video 1 is fixed
    settings.camera = {
        enabled = flag(values, .CAMERA), noise = real(values, .CAMERA_NOISE), low_light = real(values, .CAMERA_LOW_LIGHT), reduction = real(values, .CAMERA_REDUCTION),
        smear = real(values, .CAMERA_SMEAR), response = real(values, .CAMERA_RESPONSE), white_balance = real(values, .CAMERA_WHITE_BALANCE), tint = real(values, .CAMERA_TINT),
        saturation = real(values, .CAMERA_SATURATION), sharpen = real(values, .CAMERA_SHARPEN), halo = real(values, .CAMERA_HALO), frame_rate = real(values, .CAMERA_FRAME_RATE), fields = CameraFields(whole(values, .CAMERA_FIELDS)), sensor = CameraSensor(whole(values, .CAMERA_SENSOR)),
    }
    settings.crt = {
        enabled = flag(values, .CRT), input_gamma = real(values, .CRT_INPUT_GAMMA), output_gamma = real(values, .CRT_OUTPUT_GAMMA), boost = real(values, .CRT_BOOST),
        lines = whole(values, .CRT_LINES), columns = whole(values, .CRT_COLUMNS), scan_min = real(values, .CRT_SCAN_MIN), scan_max = real(values, .CRT_SCAN_MAX), scan_shape = real(values, .CRT_SCAN_SHAPE), beam = CrtBeam(whole(values, .CRT_BEAM)), scan_phase = real(values, .CRT_SCAN_PHASE),
        glow = real(values, .CRT_GLOW), glow_radius = real(values, .CRT_GLOW_RADIUS), mask = CrtMask(whole(values, .CRT_MASK)), mask_dark = real(values, .CRT_MASK_DARK),
        mask_light = real(values, .CRT_MASK_LIGHT), mask_size = whole(values, .CRT_MASK_SIZE), bloom = real(values, .CRT_BLOOM), bloom_sigma = real(values, .CRT_BLOOM_SIGMA), tint = [9]f32{real(values, .CRT_MATRIX_RR), real(values, .CRT_MATRIX_RG), real(values, .CRT_MATRIX_RB), real(values, .CRT_MATRIX_GR), real(values, .CRT_MATRIX_GG), real(values, .CRT_MATRIX_GB), real(values, .CRT_MATRIX_BR), real(values, .CRT_MATRIX_BG), real(values, .CRT_MATRIX_BB)}, triad = [9]f32{real(values, .CRT_TRIAD_RR), real(values, .CRT_TRIAD_RG), real(values, .CRT_TRIAD_RB), real(values, .CRT_TRIAD_GR), real(values, .CRT_TRIAD_GG), real(values, .CRT_TRIAD_GB), real(values, .CRT_TRIAD_BR), real(values, .CRT_TRIAD_BG), real(values, .CRT_TRIAD_BB)}, curvature = flag(values, .CRT_CURVATURE), warp_x = real(values, .CRT_WARP_X),
        warp_y = real(values, .CRT_WARP_Y), corner_size = real(values, .CRT_CORNER_SIZE), corner_smooth = real(values, .CRT_CORNER_SMOOTH), noise = real(values, .CRT_NOISE), fast = flag(values, .CRT_FAST), glow_late = flag(values, .CRT_GLOW_LATE), lut = flag(values, .CRT_LUT), fast_glow = flag(values, .CRT_FAST_GLOW), anti_alias = flag(values, .CRT_ANTI_ALIAS),
    }
    crtLookApply(&settings.crt, whole(values, .CRT_LOOK))
    settings.tv = {
        enabled = flag(values, .TV), simulate = whole(values, .TV_MODEL) == 1, roll = real(values, .TV_ROLL), slide = real(values, .TV_SLIDE), bend = real(values, .TV_BEND),
        hum = real(values, .TV_HUM), tear = real(values, .TV_TEAR), afc = real(values, .TV_AFC),
        bar = real(values, .TV_BAR), hum_bars = whole(values, .TV_HUM_BARS), hum_drift = real(values, .TV_HUM_DRIFT), hum_level = real(values, .TV_HUM_LEVEL),
    }
    settings.tv.approx = {
        roll_lock = real(values, .TV_ROLL_LOCK), roll_most = real(values, .TV_ROLL_MOST), slide_lock = real(values, .TV_SLIDE_LOCK), slide_most = real(values, .TV_SLIDE_MOST),
        slide_slant = real(values, .TV_SLIDE_SLANT), bend_most = real(values, .TV_BEND_MOST), bend_reach = real(values, .TV_BEND_REACH), hum_bend = real(values, .TV_HUM_BEND),
    }
    settings.tv.sim = {
        v_lock = real(values, .TV_V_LOCK), v_built_in = real(values, .TV_V_BUILT_IN), v_most = real(values, .TV_V_MOST), h_knee = real(values, .TV_H_KNEE),
        h_most = real(values, .TV_H_MOST), kp = real(values, .TV_KP), ki_ratio = real(values, .TV_KI_RATIO), h_hum = real(values, .TV_H_HUM),
        h_jump = real(values, .TV_H_JUMP), head_rows = whole(values, .TV_HEAD_ROWS),
    }
    settings.rf = {
        enabled = flag(values, .RF), ghost = real(values, .RF_GHOST), ghost_delay = whole(values, .RF_GHOST_DELAY), crawl = real(values, .RF_CRAWL),
        color = real(values, .RF_COLOR), smear = real(values, .RF_SMEAR), soft = real(values, .RF_SOFT), offset = real(values, .RF_OFFSET),
    }
    return
}

// The settings a person starts with
SettingsDefault :: proc() -> Settings {
    return SettingsFromValues(ControlDefaults())
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------


@(test)
test_the_defaults_are_those_of_ntsc_rs :: proc(t: ^testing.T) {
    settings: Settings = SettingsDefault()
    testing.expect_value(t, settings.use_field, UseField.INTERLEAVED_UPPER)
    testing.expect_value(t, settings.filter_type, FilterType.BUTTERWORTH)
    testing.expect_value(t, settings.input_luma_filter, LumaLowpass.NOTCH)
    testing.expect_value(t, settings.chroma_demodulation, ChromaDemodulation.NOTCH)
    testing.expect_value(t, settings.composite_noise, FbmNoise{true, 0.5, 0.05, 1})
    testing.expect_value(t, settings.luma_noise, FbmNoise{true, 0.5, 0.01, 1})
    testing.expect_value(t, settings.chroma_noise, FbmNoise{true, 0.05, 0.1, 2})
    testing.expect_value(t, settings.head_switching.height, 8)
    testing.expect_value(t, settings.head_switching.horizontal_shift, f32(72))
    testing.expect_value(t, settings.tracking_noise.height, 12)
    testing.expect_value(t, settings.ringing.power, f32(4))
    testing.expect_value(t, settings.vhs.tape_speed, TapeSpeed.LP)
    testing.expect(t, settings.vhs.enabled && settings.vhs.sharpen && settings.vhs.edge_wave, "the VHS switches are on")
    testing.expect(t, !settings.chroma_vert_blend && settings.scale.enabled && !settings.scale.with_video_size)
}

@(test)
test_every_default_is_inside_its_range :: proc(t: ^testing.T) {
    for info, control in CONTROLS {
        testing.expectf(t, info.name != "" && info.label != "", "%v has a name and a label", control)
        testing.expectf(t, info.min <= info.default && info.default <= info.max, "%v: the default %v is in %v .. %v", control, info.default, info.min, info.max)
        if info.kind == .CHOICE {
            count: int
            for option in info.options { if option != nil { count += 1 } }
            testing.expectf(t, count == int(info.max) + 1, "%v: an option for every number", control)
        }
    }
    testing.expect_value(t, ControlClamp(.HEAD_SWITCHING_HEIGHT, 99), 24)
    testing.expect_value(t, ControlClamp(.CHROMA_DELAY_VERTICAL, -2.6), -3)
}
