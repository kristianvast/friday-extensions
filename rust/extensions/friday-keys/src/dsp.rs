use std::f64::consts::PI;
use std::ops::Range;

use crate::mixer::{Biquad, XorShift64};
pub use crate::mixer::{
    StereoRenderParams, render_mouse, render_scroll_tick, render_stereo_clip, spectral_centroid_hz,
};
use crate::profiles::{KeyZone, SwitchAcousticSpec, ZONE_COUNT};

pub const SAMPLE_RATE: f64 = 48_000.0;
pub const SAMPLE_RATE_F32: f32 = 48_000.0;
const VARIANTS_PER_ZONE: usize = 6;

#[derive(Debug, Clone)]
pub struct SoundClip {
    pub samples: Vec<f32>,
}

#[derive(Debug, Clone)]
pub struct SoundBank {
    pub switch_id: String,
    pub custom: bool,
    pub clips: Vec<SoundClip>,
    pub zone_down: [Range<usize>; ZONE_COUNT],
    pub zone_up: [Range<usize>; ZONE_COUNT],
    pub mouse_down_index: usize,
    pub mouse_up_index: usize,
    pub scroll_tick_index: usize,
}

impl SoundBank {
    pub fn clip_for(&self, zone: KeyZone, is_down: bool, seed: u64) -> Option<&[f32]> {
        let ranges = if is_down {
            &self.zone_down
        } else {
            &self.zone_up
        };
        let range = ranges.get(zone.index())?;
        let count = range.end.saturating_sub(range.start).max(1);
        #[expect(
            clippy::cast_possible_truncation,
            reason = "modulo by small zone variant count fits in usize"
        )]
        let offset = (seed % (count as u64)) as usize;
        let idx = range.start.saturating_add(offset);
        self.clips.get(idx).map(|clip| clip.samples.as_slice())
    }
}

struct KeyRenderSpec<'a> {
    spec: &'a SwitchAcousticSpec,
    zone: KeyZone,
    is_down: bool,
    variant: usize,
    seed: u64,
}

pub fn synthesize_bank(spec: &SwitchAcousticSpec) -> SoundBank {
    let mut clips = Vec::with_capacity(ZONE_COUNT * VARIANTS_PER_ZONE * 2 + 3);
    let mut zone_down = std::array::from_fn(|_| 0..0);
    let mut zone_up = std::array::from_fn(|_| 0..0);

    for (zone_idx, zone) in KeyZone::ALL.into_iter().enumerate() {
        let down_start = clips.len();
        for variant in 0..VARIANTS_PER_ZONE {
            let req = KeyRenderSpec {
                spec,
                zone,
                is_down: true,
                variant,
                seed: mix_seed(spec.slug, zone_idx, variant, 1),
            };
            clips.push(SoundClip {
                samples: render_key(&req),
            });
        }
        if let Some(slot) = zone_down.get_mut(zone_idx) {
            *slot = down_start..clips.len();
        }
        let up_start = clips.len();
        for variant in 0..VARIANTS_PER_ZONE {
            let req = KeyRenderSpec {
                spec,
                zone,
                is_down: false,
                variant,
                seed: mix_seed(spec.slug, zone_idx, variant, 2),
            };
            clips.push(SoundClip {
                samples: render_key(&req),
            });
        }
        if let Some(slot) = zone_up.get_mut(zone_idx) {
            *slot = up_start..clips.len();
        }
    }

    let mouse_down_index = clips.len();
    clips.push(SoundClip {
        samples: render_mouse(true),
    });
    let mouse_up_index = clips.len();
    clips.push(SoundClip {
        samples: render_mouse(false),
    });
    let scroll_tick_index = clips.len();
    clips.push(SoundClip {
        samples: render_scroll_tick(),
    });

    SoundBank {
        switch_id: spec.slug.to_owned(),
        custom: false,
        clips,
        zone_down,
        zone_up,
        mouse_down_index,
        mouse_up_index,
        scroll_tick_index,
    }
}

fn zone_scaling(zone: KeyZone, enter_decay_scale: f64) -> (f64, f64, f64, f64, f64) {
    match zone {
        KeyZone::Alpha => (1.0, 1.0, 1.0, 0.0, 0.0),
        KeyZone::Space => (0.72, 1.42, 1.12, 2.4, 0.30),
        KeyZone::Enter => (0.78, enter_decay_scale, 1.06, 2.0, 0.24),
        KeyZone::Backspace => (0.85, 1.24, 1.03, 1.7, 0.18),
        KeyZone::Modifier => (0.90, 1.12, 0.92, 0.0, 0.0),
        KeyZone::Numpad => (0.96, 1.04, 0.98, 0.0, 0.0),
        KeyZone::Function => (1.09, 0.88, 0.88, 0.0, 0.0),
    }
}

#[expect(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_precision_loss,
    reason = "DSP sample counts and f64->f32 PCM conversion are bounded by clamped duration"
)]
fn render_key(req: &KeyRenderSpec<'_>) -> Vec<f32> {
    let spec = req.spec;
    let mut rng = XorShift64::new(req.seed);
    let jitter = 1.0 + (req.variant as f64 - 2.5) * 0.014 + rng.next_signed_unit() * 0.012;
    let (z_freq, z_decay, z_gain, stab_ms, stab_gain) =
        zone_scaling(req.zone, spec.enter_decay_scale);
    let phase_freq = if req.is_down {
        1.0
    } else {
        spec.up_centroid_ratio
    };
    let phase_gain = if req.is_down { 1.0 } else { spec.up_gain_ratio };
    let base_ms = (if req.is_down {
        spec.down_decay_ms
    } else {
        spec.up_decay_ms
    }) * z_decay;
    let count = (SAMPLE_RATE * (base_ms * 3.8 + 14.0).clamp(36.0, 160.0) / 1000.0) as usize;
    let is_space = req.zone == KeyZone::Space;
    let body_hz = if is_space {
        spec.space_resonance_hz * phase_freq * jitter
    } else {
        spec.body_hz * z_freq * phase_freq * jitter
    };
    let mut sub_f = Biquad::band_pass(SAMPLE_RATE, spec.sub_hz * z_freq * jitter, 1.4);
    let mut body_f = Biquad::band_pass(SAMPLE_RATE, body_hz, spec.body_q);
    let mut pres_f = Biquad::band_pass(
        SAMPLE_RATE,
        spec.presence_hz * z_freq * phase_freq * jitter,
        spec.presence_q,
    );
    let mut air_f = Biquad::band_pass(SAMPLE_RATE, spec.air_hz * z_freq * phase_freq * jitter, 1.6);
    let mut dc_f = Biquad::low_pass(
        SAMPLE_RATE,
        if is_space { 4_200.0 } else { 11_500.0 },
        0.707,
    );

    let burst = ((SAMPLE_RATE * spec.click_burst_ms / 1000.0) as usize).max(8);
    let pre = if req.is_down && spec.is_tactile {
        (SAMPLE_RATE * 0.0017) as usize
    } else {
        0
    };
    let stab = if stab_ms > 0.0 {
        (SAMPLE_RATE * stab_ms / 1000.0) as usize
    } else {
        0
    };
    let (low_boost, high_damp) = if is_space { (2.2, 0.5) } else { (1.0, 1.0) };
    let (sub_d, body_d, pres_d, air_d) = (
        (base_ms * 1.15 / 1000.0).max(0.004),
        (base_ms * 0.85 / 1000.0).max(0.003),
        (base_ms * 0.42 / 1000.0).max(0.002),
        (base_ms * 0.20 / 1000.0).max(0.0012),
    );

    let mut raw = Vec::with_capacity(count);
    for i in 0..count {
        let exc = sample_excitation(
            &mut rng,
            &ExcitationParams {
                index: i,
                pre,
                burst,
                stab,
                sharpness: spec.transient_sharpness,
                stab_gain,
            },
        );
        let t = i.saturating_sub(pre) as f64 / SAMPLE_RATE;
        let sum = sub_f.process(exc) * (-t / sub_d).exp() * spec.sub_gain * 2.4 * low_boost
            + body_f.process(exc) * (-t / body_d).exp() * spec.body_gain * 2.2 * low_boost
            + pres_f.process(exc) * (-t / pres_d).exp() * spec.presence_gain * 2.0 * high_damp
            + air_f.process(exc) * (-t / air_d).exp() * spec.air_gain * 1.6 * high_damp;
        let fade = if i + 96 > count {
            count.saturating_sub(i) as f64 / 96.0
        } else {
            1.0
        };
        raw.push(dc_f.process(sum) * fade);
    }

    let peak = raw.iter().fold(0.0_f64, |acc, &v| acc.max(v.abs()));
    let gain = if peak > 1e-6 {
        (0.72 * phase_gain * z_gain).min(0.92) / peak
    } else {
        0.0
    };
    raw.into_iter()
        .map(|v| (v * gain * 1.15).tanh() as f32)
        .collect()
}

struct ExcitationParams {
    index: usize,
    pre: usize,
    burst: usize,
    stab: usize,
    sharpness: f64,
    stab_gain: f64,
}

#[expect(
    clippy::cast_precision_loss,
    reason = "sample index within short click burst fits losslessly in f64"
)]
fn sample_excitation(rng: &mut XorShift64, p: &ExcitationParams) -> f64 {
    let mut exc = 0.0;
    if p.pre > 0 && p.index < p.pre {
        let env = (PI * p.index as f64 / p.pre as f64).sin();
        exc += (0.32 + 0.18 * rng.next_signed_unit()) * env;
    }
    if let Some(m) = p.index.checked_sub(p.pre) {
        if m < p.burst {
            let pulse = (1.0 - m as f64 / p.burst as f64).powf(1.5 + p.sharpness * 2.5);
            let imp = if m < 3 {
                (1.0 - m as f64 * 0.28) * p.sharpness
            } else {
                0.0
            };
            exc += imp * 1.35 + rng.next_signed_unit() * pulse * 0.85;
        }
        let stab_len = (p.burst / 2).max(1);
        if p.stab > 0
            && let Some(s) = m.checked_sub(p.stab)
            && s < stab_len
        {
            exc += rng.next_signed_unit() * (1.0 - s as f64 / stab_len as f64) * p.stab_gain * 0.9;
        }
    }
    exc
}

fn mix_seed(slug: &str, a: usize, b: usize, c: usize) -> u64 {
    let mut h: u64 = 14_695_981_039_346_656_037;
    for byte in slug.bytes() {
        h ^= u64::from(byte);
        h = h.wrapping_mul(1_099_511_628_211);
    }
    h ^= (a as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15);
    h ^= (b as u64).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    h ^= (c as u64).wrapping_mul(0x94D0_49BB_1331_11EB);
    h
}
