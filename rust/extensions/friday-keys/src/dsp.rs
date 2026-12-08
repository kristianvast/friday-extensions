use std::io::Read;
use std::ops::Range;

use flate2::read::DeflateDecoder;

pub use crate::mixer::{StereoRenderParams, render_stereo_clip, spectral_centroid_hz};
use crate::profiles::{KeyZone, SwitchProfile, ZONE_COUNT};

pub const SAMPLE_RATE: f64 = 48_000.0;
pub const SAMPLE_RATE_F32: f32 = 48_000.0;
pub const SAMPLE_RATE_U32: u32 = 48_000;

const KLK1_MAGIC: &[u8; 4] = b"KLK1";
const ZONE_MOUSE_DOWN: u8 = 7;
const ZONE_MOUSE_UP: u8 = 8;
const ZONE_SCROLL_TICK: u8 = 9;
const PACK_MOUSE: &[u8] = include_bytes!("../assets/mouse.klk1");

#[derive(Debug, Clone)]
pub struct MouseClips {
    pub down: Vec<f32>,
    pub up: Vec<f32>,
    pub scroll: Vec<f32>,
}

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

    pub fn mouse_down_clip(&self) -> Option<&[f32]> {
        self.clips
            .get(self.mouse_down_index)
            .map(|c| c.samples.as_slice())
    }

    pub fn mouse_up_clip(&self) -> Option<&[f32]> {
        self.clips
            .get(self.mouse_up_index)
            .map(|c| c.samples.as_slice())
    }

    pub fn scroll_tick_clip(&self) -> Option<&[f32]> {
        self.clips
            .get(self.scroll_tick_index)
            .map(|c| c.samples.as_slice())
    }
}

#[derive(Debug)]
struct DecodedKlkClip {
    zone_id: u8,
    is_down: bool,
    samples: Vec<f32>,
}

fn embedded_pack_bytes(slug: &str) -> Option<&'static [u8]> {
    match slug {
        "eg-oreo" => Some(include_bytes!("../assets/eg-oreo.klk1")),
        "eg-crystal-purple" => Some(include_bytes!("../assets/eg-crystal-purple.klk1")),
        "cherrymx-black-pbt" => Some(include_bytes!("../assets/cherrymx-black-pbt.klk1")),
        "cherrymx-red-abs" => Some(include_bytes!("../assets/cherrymx-red-abs.klk1")),
        "cherrymx-brown-pbt" => Some(include_bytes!("../assets/cherrymx-brown-pbt.klk1")),
        "cherrymx-blue-pbt" => Some(include_bytes!("../assets/cherrymx-blue-pbt.klk1")),
        "topre-purple-hybrid-pbt" => Some(include_bytes!("../assets/topre-purple-hybrid-pbt.klk1")),
        _ => None,
    }
}

pub fn load_embedded_bank(profile: &SwitchProfile) -> Result<SoundBank, String> {
    let compressed = embedded_pack_bytes(profile.slug)
        .ok_or_else(|| format!("missing embedded KLK1 asset for '{}'", profile.slug))?;
    let raw_clips = decode_klk1(compressed)?;

    let mut by_zone_down: [Vec<SoundClip>; ZONE_COUNT] = std::array::from_fn(|_| Vec::new());
    let mut by_zone_up: [Vec<SoundClip>; ZONE_COUNT] = std::array::from_fn(|_| Vec::new());

    for item in raw_clips {
        let Some(zone) = KeyZone::from_u8(item.zone_id) else {
            continue;
        };
        let target = if item.is_down {
            by_zone_down.get_mut(zone.index())
        } else {
            by_zone_up.get_mut(zone.index())
        };
        if let Some(bucket) = target {
            bucket.push(SoundClip {
                samples: item.samples,
            });
        }
    }

    let fallback_down = by_zone_down
        .first()
        .and_then(|v| v.first())
        .cloned()
        .ok_or_else(|| format!("embedded pack '{}' has no alpha down clip", profile.slug))?;
    let fallback_up = by_zone_up
        .first()
        .and_then(|v| v.first())
        .cloned()
        .unwrap_or_else(|| fallback_down.clone());

    let mut clips = Vec::new();
    let mut zone_down = std::array::from_fn(|_| 0..0);
    let mut zone_up = std::array::from_fn(|_| 0..0);

    for (idx, zone) in KeyZone::ALL.into_iter().enumerate() {
        let d_start = clips.len();
        if let Some(bucket) = by_zone_down.get_mut(zone.index())
            && !bucket.is_empty()
        {
            clips.append(bucket);
        } else {
            clips.push(fallback_down.clone());
        }
        if let Some(slot) = zone_down.get_mut(idx) {
            *slot = d_start..clips.len();
        }

        let u_start = clips.len();
        if let Some(bucket) = by_zone_up.get_mut(zone.index())
            && !bucket.is_empty()
        {
            clips.append(bucket);
        } else {
            clips.push(fallback_up.clone());
        }
        if let Some(slot) = zone_up.get_mut(idx) {
            *slot = u_start..clips.len();
        }
    }

    let mouse = load_embedded_mouse_clips()?;
    let mouse_down_index = clips.len();
    clips.push(SoundClip {
        samples: mouse.down,
    });
    let mouse_up_index = clips.len();
    clips.push(SoundClip { samples: mouse.up });
    let scroll_tick_index = clips.len();
    clips.push(SoundClip {
        samples: mouse.scroll,
    });

    Ok(SoundBank {
        switch_id: profile.slug.to_owned(),
        custom: false,
        clips,
        zone_down,
        zone_up,
        mouse_down_index,
        mouse_up_index,
        scroll_tick_index,
    })
}

pub fn load_embedded_mouse_clips() -> Result<MouseClips, String> {
    let raw_clips = decode_klk1(PACK_MOUSE)?;
    let mut down = None;
    let mut up = None;
    let mut scroll = None;
    for clip in raw_clips {
        match clip.zone_id {
            ZONE_MOUSE_DOWN if down.is_none() => down = Some(clip.samples),
            ZONE_MOUSE_UP if up.is_none() => up = Some(clip.samples),
            ZONE_SCROLL_TICK if scroll.is_none() => scroll = Some(clip.samples),
            _ => {}
        }
    }
    Ok(MouseClips {
        down: down.ok_or_else(|| "embedded mouse.klk1 missing mouse_down clip".to_owned())?,
        up: up.ok_or_else(|| "embedded mouse.klk1 missing mouse_up clip".to_owned())?,
        scroll: scroll.ok_or_else(|| "embedded mouse.klk1 missing scroll_tick clip".to_owned())?,
    })
}

fn decode_klk1(compressed: &[u8]) -> Result<Vec<DecodedKlkClip>, String> {
    let mut decoder = DeflateDecoder::new(compressed);
    let mut raw = Vec::new();
    decoder
        .read_to_end(&mut raw)
        .map_err(|err| format!("KLK1 deflate decode failed: {err}"))?;

    if raw.len() < 10 {
        return Err("KLK1 payload truncated (< 10 bytes)".to_owned());
    }
    if raw.get(0..4) != Some(KLK1_MAGIC.as_slice()) {
        return Err("KLK1 header magic mismatch".to_owned());
    }
    let sample_rate = read_u32_le(&raw, 4)?;
    if sample_rate != SAMPLE_RATE_U32 {
        return Err(format!(
            "unsupported KLK1 sample rate {sample_rate} (expected {SAMPLE_RATE_U32})"
        ));
    }
    let clip_count = usize::from(read_u16_le(&raw, 8)?);
    let mut clips = Vec::with_capacity(clip_count);
    let mut cursor = 10_usize;

    for _ in 0..clip_count {
        let zone_id = *raw.get(cursor).ok_or("KLK1 truncated reading zone_id")?;
        let is_down_byte = *raw
            .get(cursor.saturating_add(1))
            .ok_or("KLK1 truncated reading is_down")?;
        let sample_count = usize::try_from(read_u32_le(&raw, cursor.saturating_add(2))?)
            .map_err(|_| "KLK1 sample_count overflows usize")?;
        cursor = cursor.saturating_add(6);

        let byte_len = sample_count
            .checked_mul(2)
            .ok_or("KLK1 sample byte length overflow")?;
        let end = cursor.checked_add(byte_len).ok_or("KLK1 cursor overflow")?;
        let pcm_bytes = raw
            .get(cursor..end)
            .ok_or("KLK1 truncated reading PCM samples")?;

        let mut samples = Vec::with_capacity(sample_count);
        for pair in pcm_bytes.chunks_exact(2) {
            let b: [u8; 2] = pair.try_into().map_err(|_| "KLK1 truncated i16 sample")?;
            samples.push(f32::from(i16::from_le_bytes(b)) / 32_768.0);
        }
        clips.push(DecodedKlkClip {
            zone_id,
            is_down: is_down_byte != 0,
            samples,
        });
        cursor = end;
    }

    Ok(clips)
}

fn read_u16_le(buf: &[u8], offset: usize) -> Result<u16, String> {
    let bytes: [u8; 2] = buf
        .get(offset..offset.saturating_add(2))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| "KLK1 unexpected EOF reading u16".to_owned())?;
    Ok(u16::from_le_bytes(bytes))
}

fn read_u32_le(buf: &[u8], offset: usize) -> Result<u32, String> {
    let bytes: [u8; 4] = buf
        .get(offset..offset.saturating_add(4))
        .and_then(|s| s.try_into().ok())
        .ok_or_else(|| "KLK1 unexpected EOF reading u32".to_owned())?;
    Ok(u32::from_le_bytes(bytes))
}
