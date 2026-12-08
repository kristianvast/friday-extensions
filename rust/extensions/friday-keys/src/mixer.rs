use std::f64::consts::PI;

use crate::dsp::SAMPLE_RATE;

#[derive(Debug, Clone, Copy)]
pub(crate) struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Biquad {
    pub(crate) fn band_pass(sample_rate: f64, freq: f64, q: f64) -> Self {
        let clamped = freq.clamp(30.0, sample_rate * 0.45);
        let w0 = 2.0 * PI * clamped / sample_rate;
        let alpha = w0.sin() / (2.0 * q).max(0.2);
        let cos_w = w0.cos();
        let a0 = 1.0 + alpha;
        Self {
            b0: alpha / a0,
            b1: 0.0,
            b2: -alpha / a0,
            a1: (-2.0 * cos_w) / a0,
            a2: (1.0 - alpha) / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    pub(crate) fn low_pass(sample_rate: f64, freq: f64, q: f64) -> Self {
        let clamped = freq.clamp(40.0, sample_rate * 0.45);
        let w0 = 2.0 * PI * clamped / sample_rate;
        let alpha = w0.sin() / (2.0 * q).max(0.2);
        let cos_w = w0.cos();
        let a0 = 1.0 + alpha;
        Self {
            b0: ((1.0 - cos_w) * 0.5) / a0,
            b1: (1.0 - cos_w) / a0,
            b2: ((1.0 - cos_w) * 0.5) / a0,
            a1: (-2.0 * cos_w) / a0,
            a2: (1.0 - alpha) / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    pub(crate) fn process(&mut self, x: f64) -> f64 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct XorShift64 {
    state: u64,
}

impl XorShift64 {
    pub(crate) const fn new(seed: u64) -> Self {
        Self {
            state: if seed == 0 {
                0x9E37_79B9_7F4A_7C15
            } else {
                seed
            },
        }
    }

    pub(crate) fn next_u64(&mut self) -> u64 {
        let mut x = self.state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.state = x;
        x
    }

    pub(crate) fn next_signed_unit(&mut self) -> f64 {
        #[expect(
            clippy::cast_precision_loss,
            reason = "53-bit mantissa maps losslessly into f64"
        )]
        let unit = ((self.next_u64() >> 11) as f64) / ((1_u64 << 53) as f64);
        unit * 2.0 - 1.0
    }
}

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
    reason = "fixed-length short mouse click clip at 48 kHz"
)]
pub fn render_mouse(is_down: bool) -> Vec<f32> {
    let mut rng = XorShift64::new(if is_down { 0x0A11_CE01 } else { 0x0A11_CE02 });
    let count = (SAMPLE_RATE * if is_down { 0.022 } else { 0.016 }) as usize;
    let mut hi = Biquad::band_pass(SAMPLE_RATE, if is_down { 4300.0 } else { 5200.0 }, 3.4);
    let mut mid = Biquad::band_pass(SAMPLE_RATE, if is_down { 1750.0 } else { 2100.0 }, 2.2);
    let mut low = Biquad::band_pass(SAMPLE_RATE, 380.0, 1.5);
    let decay = if is_down { 0.0038 } else { 0.0028 };
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        let exc = if i < 24 {
            if i < 2 {
                1.2
            } else {
                rng.next_signed_unit() * (1.0 - i as f64 / 24.0)
            }
        } else {
            0.0
        };
        let env = (-(i as f64 / SAMPLE_RATE) / decay).exp();
        let snap =
            (hi.process(exc) * 1.1 + mid.process(exc) * 0.75 + low.process(exc) * 0.35) * env;
        let fade = if i + 48 > count {
            (count.saturating_sub(i)) as f64 / 48.0
        } else {
            1.0
        };
        out.push(snap * fade);
    }
    let peak = out.iter().fold(0.0_f64, |acc, &v| acc.max(v.abs()));
    let scale = if peak > 1e-6 {
        (if is_down { 0.62 } else { 0.36 }) / peak
    } else {
        0.0
    };
    out.into_iter().map(|v| (v * scale) as f32).collect()
}

#[expect(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_precision_loss,
    reason = "fixed-length short scroll tick clip at 48 kHz"
)]
pub fn render_scroll_tick() -> Vec<f32> {
    let mut rng = XorShift64::new(0x005C_8011);
    let count = (SAMPLE_RATE * 0.014) as usize;
    let mut tick = Biquad::band_pass(SAMPLE_RATE, 2450.0, 3.8);
    let mut body = Biquad::band_pass(SAMPLE_RATE, 690.0, 2.5);
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        let exc = if i < 14 {
            if i == 0 {
                1.0
            } else {
                rng.next_signed_unit() * 0.55 * (1.0 - i as f64 / 14.0)
            }
        } else {
            0.0
        };
        let env = (-(i as f64 / SAMPLE_RATE) / 0.0022).exp();
        out.push((tick.process(exc) * 0.9 + body.process(exc) * 0.6) * env);
    }
    let peak = out.iter().fold(0.0_f64, |acc, &v| acc.max(v.abs()));
    let scale = if peak > 1e-6 { 0.38 / peak } else { 0.0 };
    out.into_iter().map(|v| (v * scale) as f32).collect()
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
    let max_shift = (params.pitch_variation * 0.09).clamp(0.0, 0.18);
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
