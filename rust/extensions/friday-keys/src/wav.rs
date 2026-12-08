use std::fmt;

use crate::dsp::SAMPLE_RATE;

#[derive(Debug)]
pub enum PackError {
    Io(String),
    InvalidWav(String),
    UnsupportedFormat(String),
    NotFound(String),
    NoAudioFiles(String),
    InvalidId(String),
}

impl fmt::Display for PackError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(msg)
            | Self::InvalidWav(msg)
            | Self::UnsupportedFormat(msg)
            | Self::NotFound(msg)
            | Self::NoAudioFiles(msg)
            | Self::InvalidId(msg) => f.write_str(msg),
        }
    }
}

impl std::error::Error for PackError {}

struct WavFormat {
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
}

pub fn parse_wav_mono_48k(bytes: &[u8]) -> Result<Vec<f32>, PackError> {
    if bytes.len() < 12 {
        return Err(PackError::InvalidWav(
            "WAV file is truncated (< 12 bytes)".to_owned(),
        ));
    }
    if bytes.get(0..4) != Some(b"RIFF") || bytes.get(8..12) != Some(b"WAVE") {
        return Err(PackError::InvalidWav("missing RIFF/WAVE header".to_owned()));
    }

    let mut fmt: Option<WavFormat> = None;
    let mut data_slice: Option<&[u8]> = None;
    let mut cursor: usize = 12;

    while let Some(header) = bytes.get(cursor..cursor.saturating_add(8)) {
        let id = header.get(0..4).unwrap_or_default();
        let size_bytes: [u8; 4] = header
            .get(4..8)
            .and_then(|s| s.try_into().ok())
            .ok_or_else(|| PackError::InvalidWav("truncated chunk size".to_owned()))?;
        let chunk_size = u32::from_le_bytes(size_bytes) as usize;
        let body_start = cursor.saturating_add(8);
        let body_end = body_start.saturating_add(chunk_size);
        let body = bytes.get(body_start..body_end).ok_or_else(|| {
            PackError::InvalidWav("chunk extends past end of WAV file".to_owned())
        })?;

        if id == b"fmt " {
            fmt = Some(parse_fmt_chunk(body)?);
        } else if id == b"data" {
            data_slice = Some(body);
        }

        cursor = body_end.saturating_add(chunk_size & 1);
        if cursor >= bytes.len() {
            break;
        }
    }

    let fmt = fmt.ok_or_else(|| PackError::InvalidWav("missing fmt chunk".to_owned()))?;
    let data = data_slice.ok_or_else(|| PackError::InvalidWav("missing data chunk".to_owned()))?;
    let mono = decode_pcm_mono(&fmt, data)?;
    if mono.is_empty() {
        return Err(PackError::InvalidWav(
            "WAV data chunk contains zero frames".to_owned(),
        ));
    }

    let mut resampled = resample_linear(&mono, f64::from(fmt.sample_rate), SAMPLE_RATE);
    normalize_peak(&mut resampled);
    Ok(resampled)
}

fn parse_fmt_chunk(body: &[u8]) -> Result<WavFormat, PackError> {
    if body.len() < 16 {
        return Err(PackError::InvalidWav(
            "fmt chunk shorter than 16 bytes".to_owned(),
        ));
    }
    let audio_format = read_u16_le(body, 0)?;
    if audio_format != 1 {
        return Err(PackError::UnsupportedFormat(format!(
            "unsupported WAV format tag {audio_format} (only PCM=1 supported)"
        )));
    }
    let channels = read_u16_le(body, 2)?;
    let sample_rate = read_u32_le(body, 4)?;
    let bits_per_sample = read_u16_le(body, 14)?;
    if channels == 0 || sample_rate == 0 {
        return Err(PackError::InvalidWav(
            "invalid zero channels or sample rate".to_owned(),
        ));
    }
    if bits_per_sample != 16 && bits_per_sample != 24 {
        return Err(PackError::UnsupportedFormat(format!(
            "unsupported PCM bit depth {bits_per_sample} (only 16-bit and 24-bit supported)"
        )));
    }
    Ok(WavFormat {
        channels,
        sample_rate,
        bits_per_sample,
    })
}

fn decode_pcm_mono(fmt: &WavFormat, data: &[u8]) -> Result<Vec<f32>, PackError> {
    let bytes_per_sample = usize::from(fmt.bits_per_sample / 8);
    let frame_bytes = bytes_per_sample.saturating_mul(usize::from(fmt.channels));
    if frame_bytes == 0 || data.len() % frame_bytes != 0 {
        return Err(PackError::InvalidWav(
            "PCM data length is not aligned to frame size".to_owned(),
        ));
    }

    let max_frames = (usize::try_from(fmt.sample_rate).unwrap_or(48_000)).saturating_mul(2);
    let frame_count = (data.len() / frame_bytes).min(max_frames);
    let mut mono = Vec::with_capacity(frame_count);
    let inv_ch = 1.0_f32 / f32::from(fmt.channels);

    for frame in data.chunks_exact(frame_bytes).take(frame_count) {
        let mut sum = 0.0_f32;
        for sample_bytes in frame.chunks_exact(bytes_per_sample) {
            sum += decode_sample(sample_bytes, fmt.bits_per_sample)?;
        }
        mono.push(sum * inv_ch);
    }
    Ok(mono)
}

fn decode_sample(sample_bytes: &[u8], bits_per_sample: u16) -> Result<f32, PackError> {
    match bits_per_sample {
        16 => {
            let b: [u8; 2] = sample_bytes
                .try_into()
                .map_err(|_| PackError::InvalidWav("truncated 16-bit sample".to_owned()))?;
            Ok(f32::from(i16::from_le_bytes(b)) / 32_768.0)
        }
        24 => {
            let b0 = sample_bytes.first().copied().unwrap_or(0);
            let b1 = sample_bytes.get(1).copied().unwrap_or(0);
            let b2 = sample_bytes.get(2).copied().unwrap_or(0);
            let sign = if b2 & 0x80 != 0 { 0xFF } else { 0x00 };
            let raw = i32::from_le_bytes([b0, b1, b2, sign]);
            #[expect(
                clippy::cast_precision_loss,
                reason = "24-bit signed integer fits losslessly in f32 mantissa"
            )]
            let scaled = (raw as f32) / 8_388_608.0;
            Ok(scaled)
        }
        _ => Ok(0.0),
    }
}

#[expect(
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_precision_loss,
    reason = "linear resampling index and fractional interpolation"
)]
fn resample_linear(samples: &[f32], src_rate: f64, dst_rate: f64) -> Vec<f32> {
    if (src_rate - dst_rate).abs() < 1.0 || samples.len() < 2 {
        return samples.to_vec();
    }
    let ratio = src_rate / dst_rate;
    let out_len = ((samples.len() as f64) / ratio).ceil().max(1.0) as usize;
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let pos = i as f64 * ratio;
        let idx = pos as usize;
        let frac = (pos - idx as f64) as f32;
        let s0 = samples.get(idx).copied().unwrap_or(0.0);
        let s1 = samples.get(idx + 1).copied().unwrap_or(s0);
        out.push(s0 + (s1 - s0) * frac);
    }
    out
}

fn normalize_peak(samples: &mut [f32]) {
    let peak = samples.iter().fold(0.0_f32, |acc, &v| acc.max(v.abs()));
    if peak > 0.92 {
        let scale = 0.85 / peak;
        for s in samples {
            *s *= scale;
        }
    }
}

fn read_u16_le(buf: &[u8], offset: usize) -> Result<u16, PackError> {
    let bytes: [u8; 2] = buf
        .get(offset..offset.saturating_add(2))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| PackError::InvalidWav("unexpected EOF reading u16".to_owned()))?;
    Ok(u16::from_le_bytes(bytes))
}

fn read_u32_le(buf: &[u8], offset: usize) -> Result<u32, PackError> {
    let bytes: [u8; 4] = buf
        .get(offset..offset.saturating_add(4))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| PackError::InvalidWav("unexpected EOF reading u32".to_owned()))?;
    Ok(u32::from_le_bytes(bytes))
}
