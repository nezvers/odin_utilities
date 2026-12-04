// ntsc-rs on a raw picture. args: width height frame mode in.f32 out.f32 ; input and output are raw little endian f32 RGBA.
// mode: "default" (NtscEffect::default()), "novhs", or "clean" (everything random and the VHS block off) followed by "+token" parts that switch single things on or change them;
// the same tokens are understood by the Odin side (main.odin of this folder), which has the list in its comment. NTSC_REF_PRINT=1 prints the settings.
use ntsc_rs::yiq_fielding::Rgbx;
use ntsc_rs::settings::standard::{ChromaDemodulationFilter as D, ChromaLowpass as L, FilterType as F, LumaLowpass as LL, UseField as U, VHSTapeSpeed as T};
use ntsc_rs::{Context, NtscEffect};
use std::fs;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (w, h): (usize, usize) = (a[1].parse().unwrap(), a[2].parse().unwrap());
    let frame: usize = a[3].parse().unwrap();
    let mode = a[4].as_str();
    let bytes = fs::read(&a[5]).unwrap();
    let mut px: Vec<f32> = bytes.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
    let mut effect = NtscEffect::default();
    if mode.starts_with("clean") {
        // everything random off, so the stages that are not random can be compared
        effect.composite_noise.enabled = false;
        effect.luma_noise.enabled = false;
        effect.chroma_noise.enabled = false;
        effect.snow_intensity = 0.0;
        effect.chroma_phase_noise_intensity = 0.0;
        effect.head_switching.enabled = false;
        effect.tracking_noise.enabled = false;
        effect.vhs_settings.enabled = false;
    }
    for token in mode.split('+').skip(1) {
        if let Some(n) = token.strip_prefix("demod") {
            effect.chroma_demodulation = [D::Box, D::Notch, D::OneLineComb, D::TwoLineComb, D::TwoD, D::TwoDAdaptive][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("field") {
            effect.use_field = [U::Alternating, U::Upper, U::Lower, U::Both, U::InterleavedUpper, U::InterleavedLower][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("lpin") {
            effect.chroma_lowpass_in = [L::None, L::Light, L::Full][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("lpout") {
            effect.chroma_lowpass_out = [L::None, L::Light, L::Full][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("lumain") {
            effect.input_luma_filter = [LL::None, LL::Box, LL::Notch][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("tape") {
            effect.vhs_settings.settings.tape_speed = [T::NONE, T::SP, T::LP, T::EP][n.parse::<usize>().unwrap()];
            continue;
        }
        if let Some(n) = token.strip_prefix("kind") {
            effect.filter_type = [F::ConstantK, F::Butterworth][n.parse::<usize>().unwrap()];
            continue;
        }
        match token {
            "blend" => effect.chroma_vert_blend = true,
            "delay" => { effect.chroma_delay_horizontal = 2.5; effect.chroma_delay_vertical = 2; }
            "hscale" => effect.scale.settings.horizontal_scale = 0.7,
            "vscale" => effect.scale.settings.vertical_scale = 1.6,
            "phaseerr" => effect.chroma_phase_error = 0.2,
            "sharp0" => effect.composite_sharpening = 0.0,
            "smear0" => effect.luma_smear = 0.0,
            "noring" => effect.ringing.enabled = false,
            "composite" => effect.composite_noise.enabled = true,
            "luma" => effect.luma_noise.enabled = true,
            "chroma" => effect.chroma_noise.enabled = true,
            "snow" => effect.snow_intensity = 0.00025,
            "snowy" => effect.snow_intensity = 0.05,
            "phase" => effect.chroma_phase_noise_intensity = 0.001,
            "head" => effect.head_switching.enabled = true,
            "tracking" => effect.tracking_noise.enabled = true,
            "nowave" => effect.tracking_noise.settings.wave_intensity = 0.0,
            "nosnowt" => effect.tracking_noise.settings.snow_intensity = 0.0,
            "nonoiset" => effect.tracking_noise.settings.noise_intensity = 0.0,
            "vhs" => effect.vhs_settings.enabled = true,
            "noloss" => effect.vhs_settings.settings.chroma_loss = 0.0,
            "noedge" => effect.vhs_settings.settings.edge_wave.enabled = false,
            _ => panic!("unknown token {token}"),
        }
    }
    if mode == "novhs" {
        effect.vhs_settings.enabled = false;
    }
    if std::env::var("NTSC_REF_PRINT").is_ok() {
        println!("{:?}", effect);
    }
    let ctx = Context::new();
    effect.apply_effect_to_buffer::<Rgbx, f32>(&ctx, (w, h), &mut px, frame, [1.0, 1.0]);
    let out: Vec<u8> = px.iter().flat_map(|v| v.to_le_bytes()).collect();
    fs::write(&a[6], out).unwrap();
}
