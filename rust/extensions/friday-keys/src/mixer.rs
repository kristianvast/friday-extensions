use std::f64::consts::PI;

#[derive(Debug, Clone, Copy)]
pub struct StereoRenderParams {
    pub pan: f32,
    pub volume: f32,
    pub pitch_variation: f32,
    pub seed: u64,
}

#[expect(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_precision_loss,
    reason = "fractional resampling position and constant-power pan math in f32"
)]
pub fn render_stereo_clip(mono: &[f32], params: StereoRenderParams) -> Vec<[f32; 2]> {
    let vol = params.volume.clamp(0.0, 1.2);
    if mono.is_empty() || vol <= 0.001 {
        return Vec::new();
    }
    let pitch_unit = ((((params.seed >> 16) & 0xFFFF) as f32) / 32_767.5) - 1.0;
    let max_shift = (params.pitch_variation * 0.045).clamp(0.0, 0.08);
    let rate = f64::from((1.0 + pitch_unit * max_shift).max(0.5));
    let angle = (params.pan.clamp(-0.85, 0.85) + 1.0) * std::f32::consts::FRAC_PI_4;
    let (gain_l, gain_r) = (angle.cos() * vol, angle.sin() * vol);
    let out_len = ((mono.len() as f64) / rate).ceil().max(1.0) as usize;
    let mut frames = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let pos = i as f64 * rate;
        let idx = pos as usize;
        let frac = (pos - idx as f64) as f32;
        let s0 = mono.get(idx).copied().unwrap_or(0.0);
        let s1 = mono.get(idx + 1).copied().unwrap_or(0.0);
        let sample = s0 + (s1 - s0) * frac;
        frames.push([(sample * gain_l).tanh(), (sample * gain_r).tanh()]);
    }
    frames
}

#[expect(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    reason = "window indices up to 1024 fit in f64 and centroid Hz fits in f32"
)]
pub fn spectral_centroid_hz(samples: &[f32], sample_rate: f32) -> f32 {
    if samples.is_empty() || sample_rate <= 0.0 {
        return 0.0;
    }
    let n = samples.len().min(1024);
    let windowed: Vec<f64> = samples
        .iter()
        .take(n)
        .enumerate()
        .map(|(i, &s)| f64::from(s) * 0.5 * (1.0 - (2.0 * PI * i as f64 / n as f64).cos()))
        .collect();
    let sr = f64::from(sample_rate);
    let (mut weighted_sum, mut mag_sum) = (0.0_f64, 0.0_f64);
    for k in (1..n / 2).step_by(2) {
        let (mut re, mut im) = (0.0_f64, 0.0_f64);
        let base = 2.0 * PI * k as f64 / n as f64;
        for (i, &x) in windowed.iter().enumerate() {
            let theta = base * i as f64;
            re += x * theta.cos();
            im -= x * theta.sin();
        }
        let mag = re.hypot(im);
        weighted_sum += (k as f64 * sr / n as f64) * mag;
        mag_sum += mag;
    }
    if mag_sum <= 1e-9 {
        0.0
    } else {
        (weighted_sum / mag_sum) as f32
    }
}
