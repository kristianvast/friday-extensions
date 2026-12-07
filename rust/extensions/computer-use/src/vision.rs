use std::io::Cursor;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use friday_ext_common::arg_f64;
use friday_plugin_abi::HostClient;
use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::{ImageFormat, ImageReader};
use serde_json::{Value, json};

pub(crate) fn capture_jpeg(max_width: f64, quality: f64) -> Option<Vec<u8>> {
    let reply = HostClient.call_value(&json!({
        "op": "capture",
        "maxWidth": max_width,
        "quality": quality
    }));
    let encoded = reply.get("jpeg").and_then(Value::as_str)?;
    BASE64.decode(encoded).ok()
}

pub(crate) fn zoomed(arguments: &Value) -> Option<Vec<u8>> {
    let x1 = arg_f64(arguments, "x1", 0.0).max(0.0);
    let y1 = arg_f64(arguments, "y1", 0.0).max(0.0);
    let x2 = arg_f64(arguments, "x2", 0.0).min(1000.0);
    let y2 = arg_f64(arguments, "y2", 0.0).min(1000.0);
    if x2 - x1 < 5.0 || y2 - y1 < 5.0 {
        return None;
    }
    let sharp = capture_jpeg(3456.0, 0.9)?;
    let decoded = image::load_from_memory_with_format(&sharp, ImageFormat::Jpeg).ok()?;
    let w = f64::from(decoded.width());
    let h = f64::from(decoded.height());
    let rx = to_u32_clamped(x1 / 1000.0 * w);
    let ry = to_u32_clamped(y1 / 1000.0 * h);
    let rw = to_u32_clamped((x2 - x1) / 1000.0 * w).max(1);
    let rh = to_u32_clamped((y2 - y1) / 1000.0 * h).max(1);
    let cropped = decoded.crop_imm(rx, ry, rw, rh);
    let scale = (1400.0 / f64::from(rw)).min(4.0);
    let target_w = to_u32_clamped((f64::from(rw) * scale).round()).max(1);
    let target_h = to_u32_clamped((f64::from(rh) * scale).round()).max(1);
    let enlarged = cropped.resize_exact(target_w, target_h, FilterType::CatmullRom);
    let mut out = Vec::new();
    let mut encoder = JpegEncoder::new_with_quality(&mut out, 85);
    encoder.encode_image(&enlarged).ok()?;
    Some(out)
}

pub(crate) fn jpeg_dimensions(bytes: &[u8]) -> (u32, u32) {
    let reader = ImageReader::with_format(Cursor::new(bytes), ImageFormat::Jpeg);
    reader
        .into_dimensions()
        .map_or((1000, 1000), |(w, h)| (w.max(1), h.max(1)))
}

pub(crate) fn inline_jpeg(bytes: &[u8]) -> Value {
    json!({
        "inlineData": {
            "mimeType": "image/jpeg",
            "data": BASE64.encode(bytes)
        }
    })
}

fn to_u32_clamped(value: f64) -> u32 {
    if !value.is_finite() || value <= 0.0 {
        return 0;
    }
    #[expect(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "clamped to non-negative finite range below u32::MAX"
    )]
    let out = value.min(f64::from(u32::MAX)) as u32;
    out
}
