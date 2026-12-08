use std::f64::consts::PI;

use crate::config::SoundPreset;
use crate::physics::TapLevel;

#[must_use]
pub fn synthesize_wav(preset: SoundPreset, level: TapLevel, volume: f64) -> Vec<u8> {
    if preset == SoundPreset::None || volume <= 0.001 {
        return Vec::new();
    }
    let sample_rate: u32 = 44_100;
    let duration = match preset {
        SoundPreset::None => return Vec::new(),
        SoundPreset::Knock | SoundPreset::Boop => 0.095,
        SoundPreset::Tap => 0.055,
        SoundPreset::Pop => 0.075,
        SoundPreset::Slap => 0.11,
        SoundPreset::Custom => 0.08,
    };
    let raw_frames = (f64::from(sample_rate) * duration)
        .round()
        .clamp(1.0, 44_100.0);
    #[expect(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "clamped to 1.0..=44100.0 before cast"
    )]
    let frames = raw_frames as usize;
    let rank_f = f64::from(u8::try_from(level.rank()).unwrap_or(0));
    let pitch = 1.0 + rank_f * 0.085;
    let gain = (volume * (0.65 + rank_f * 0.12)).clamp(0.05, 1.0);
    let mut pcm = Vec::with_capacity(frames.saturating_mul(2));
    let mut rng: u64 = 0x9E37_79B9_7F4A_7C15 ^ (u64::try_from(level.rank()).unwrap_or(0) + 1);
    let denom = f64::from(u32::try_from(frames.saturating_sub(1).max(1)).unwrap_or(1));

    for i in 0..frames {
        let i_f = f64::from(u32::try_from(i).unwrap_or(0));
        let t = i_f / f64::from(sample_rate);
        let u = i_f / denom;
        rng = rng
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        let noise_bits = i32::try_from((rng >> 33) & 0x7FFF_FFFF).unwrap_or(0);
        let noise = (f64::from(noise_bits) / f64::from(1_i32 << 30)) - 1.0;

        let raw = match preset {
            SoundPreset::Knock | SoundPreset::Custom => {
                let env = (-t * 48.0).exp();
                let body = (2.0 * PI * 175.0 * pitch * t).sin() * 0.65;
                let wood = (2.0 * PI * 420.0 * pitch * t).sin() * 0.35 * (-t * 75.0).exp();
                (body + wood + noise * (-t * 280.0).exp() * 0.45) * env
            }
            SoundPreset::Tap => {
                let env = (-t * 95.0).exp();
                ((2.0 * PI * 1150.0 * pitch * t).sin() * 0.55 + noise * (-t * 360.0).exp() * 0.5)
                    * env
            }
            SoundPreset::Pop => {
                let freq = (260.0 + 520.0 * u) * pitch;
                let env = (PI * (u * 1.15).min(1.0)).sin() * (-t * 34.0).exp();
                (2.0 * PI * freq * t).sin() * env * 0.9
            }
            SoundPreset::Slap => {
                let env = (-t * 38.0).exp();
                (noise * (-t * 68.0).exp() * 0.72 + (2.0 * PI * 135.0 * pitch * t).sin() * 0.48)
                    * env
            }
            SoundPreset::Boop => {
                let freq = (480.0 - 110.0 * u) * pitch;
                let env = (-t * 28.0).exp() * (t / 0.004).min(1.0);
                ((2.0 * PI * freq * t).sin() * 0.7 + (4.0 * PI * freq * t).sin() * 0.2) * env
            }
            SoundPreset::None => 0.0,
        };

        let sample = ((raw * gain).clamp(-0.98, 0.98) * 32_767.0)
            .round()
            .clamp(-32_768.0, 32_767.0);
        #[expect(
            clippy::cast_possible_truncation,
            reason = "clamped to i16::MIN..=i16::MAX before cast"
        )]
        let quantized = sample as i16;
        pcm.extend_from_slice(&quantized.to_le_bytes());
    }

    wrap_wav(&pcm, sample_rate)
}

fn wrap_wav(pcm: &[u8], sample_rate: u32) -> Vec<u8> {
    let data_size = u32::try_from(pcm.len()).unwrap_or(0);
    let riff_size = data_size.saturating_add(36);
    let mut out = Vec::with_capacity(pcm.len().saturating_add(44));
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&riff_size.to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16_u32.to_le_bytes());
    out.extend_from_slice(&1_u16.to_le_bytes());
    out.extend_from_slice(&1_u16.to_le_bytes());
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&sample_rate.saturating_mul(2).to_le_bytes());
    out.extend_from_slice(&2_u16.to_le_bytes());
    out.extend_from_slice(&16_u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_size.to_le_bytes());
    out.extend_from_slice(pcm);
    out
}
