//! Optional media metadata for the Properties dialog.
//!
//! `exiftool` is used when installed; otherwise a tiny pure-Rust header parser
//! supplies image dimensions. All work happens off the GUI thread (see
//! `Core::start_metadata`) and no Cargo dependency is added.

use serde_json::{json, Value};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::process::{Command, Stdio};

/// Curated exiftool tags in display order: (key emitted with `-G1`, label).
const EXIF_FIELDS: &[(&str, &str)] = &[
    ("EXIF:Make", "Camera make"),
    ("EXIF:Model", "Camera model"),
    ("EXIF:DateTimeOriginal", "Date taken"),
    ("EXIF:ExposureTime", "Exposure"),
    ("EXIF:FNumber", "Aperture"),
    ("EXIF:ISO", "ISO speed"),
    ("EXIF:FocalLength", "Focal length"),
    ("EXIF:Flash", "Flash"),
    ("EXIF:WhiteBalance", "White balance"),
    ("EXIF:ColorSpace", "Colour space"),
    ("XMP:Title", "Title"),
    ("XMP:Creator", "Creator"),
];

fn u16le(b: &[u8]) -> u16 {
    u16::from_le_bytes([b[0], b[1]])
}

fn u16be(b: &[u8]) -> u16 {
    u16::from_be_bytes([b[0], b[1]])
}

fn u32le(b: &[u8]) -> u32 {
    u32::from_le_bytes([b[0], b[1], b[2], b[3]])
}

fn u24le(b: &[u8]) -> u32 {
    u32::from(b[0]) | (u32::from(b[1]) << 8) | (u32::from(b[2]) << 16)
}

/// Reads image dimensions straight from the file header, without a decoder.
pub fn dimensions_from_header(bytes: &[u8]) -> Option<(u32, u32)> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        let (w, h) = (bytes.get(16..20)?, bytes.get(20..24)?);
        return Some((
            u32::from_be_bytes([w[0], w[1], w[2], w[3]]),
            u32::from_be_bytes([h[0], h[1], h[2], h[3]]),
        ));
    }
    if bytes.starts_with(b"GIF8") {
        let (w, h) = (bytes.get(6..8)?, bytes.get(8..10)?);
        return Some((u32::from(u16le(w)), u32::from(u16le(h))));
    }
    if bytes.starts_with(b"BM") {
        let (w, h) = (bytes.get(18..22)?, bytes.get(22..26)?);
        return Some((u32le(w), u32le(h)));
    }
    if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(&b"WEBP"[..]) {
        match bytes.get(12..16)? {
            b"VP8X" => {
                let (w, h) = (bytes.get(24..27)?, bytes.get(27..30)?);
                return Some((u24le(w) + 1, u24le(h) + 1));
            }
            b"VP8 " => {
                let (w, h) = (bytes.get(26..28)?, bytes.get(28..30)?);
                return Some((u32::from(u16le(w) & 0x3fff), u32::from(u16le(h) & 0x3fff)));
            }
            b"VP8L" => {
                let b = bytes.get(21..25)?;
                let w = u32::from(b[0]) | ((u32::from(b[1]) & 0x3f) << 8);
                let h = (u32::from(b[1]) >> 6)
                    | (u32::from(b[2]) << 2)
                    | ((u32::from(b[3]) & 0x0f) << 10);
                return Some((w + 1, h + 1));
            }
            _ => return None,
        }
    }
    if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        return jpeg_dimensions(bytes);
    }
    None
}

fn jpeg_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    let mut i = 2;
    while i + 4 <= bytes.len() {
        if bytes[i] != 0xff {
            i += 1;
            continue;
        }
        let marker = bytes[i + 1];
        if marker == 0xd8 || marker == 0x01 || (0xd0..=0xd7).contains(&marker) {
            i += 2;
            continue;
        }
        if marker == 0xd9 || marker == 0xda {
            break;
        }
        let len = usize::from(u16be(bytes.get(i + 2..i + 4)?));
        if len < 2 || i + 2 + len > bytes.len() {
            break;
        }
        let is_sof = matches!(marker, 0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf);
        if is_sof && len >= 7 {
            let h = u32::from(u16be(bytes.get(i + 5..i + 7)?));
            let w = u32::from(u16be(bytes.get(i + 7..i + 9)?));
            if w > 0 && h > 0 {
                return Some((w, h));
            }
        }
        i += 2 + len;
    }
    None
}

fn detect_dimensions(path: &Path) -> Option<(u32, u32)> {
    let mut file = File::open(path).ok()?;
    let mut buf = vec![0u8; 64 * 1024];
    let read = file.read(&mut buf).ok()?;
    dimensions_from_header(&buf[..read])
}

/// Seconds to `M:SS` / `H:MM:SS`; empty when absent or nonsensical.
pub fn format_duration(seconds: f64) -> String {
    if !seconds.is_finite() || seconds <= 0.0 {
        return String::new();
    }
    let total = seconds.round() as u64;
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60);
    if h > 0 {
        format!("{}:{:02}:{:02}", h, m, s)
    } else {
        format!("{}:{:02}", m, s)
    }
}

fn exif_text(obj: &Value, key: &str) -> Option<String> {
    match obj.get(key)? {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

fn exif_number(obj: &Value, key: &str) -> Option<f64> {
    obj.get(key)?.as_f64()
}

fn exif_dimensions(obj: &Value) -> Option<(u32, u32)> {
    let w = exif_number(obj, "File:ImageWidth")
        .or_else(|| exif_number(obj, "EXIF:ExifImageWidth"))
        .or_else(|| exif_number(obj, "Composite:ImageWidth"))?;
    let h = exif_number(obj, "File:ImageHeight")
        .or_else(|| exif_number(obj, "EXIF:ExifImageHeight"))
        .or_else(|| exif_number(obj, "Composite:ImageHeight"))?;
    if w > 0.0 && h > 0.0 {
        Some((w as u32, h as u32))
    } else {
        None
    }
}

/// Maps the curated EXIF tags into label/value rows; skips empty and `-`.
pub fn exif_rows(obj: &Value) -> Vec<(String, String)> {
    EXIF_FIELDS
        .iter()
        .filter_map(|&(key, label)| {
            let value = exif_text(obj, key)?;
            let value = value.trim();
            if value.is_empty() || value == "-" {
                None
            } else {
                Some((label.to_string(), value.to_string()))
            }
        })
        .collect()
}

fn run_exiftool(path: &Path) -> Option<Value> {
    let output = Command::new("exiftool")
        .args(["-j", "-n", "-G1", "-q", "-q", "--"])
        .arg(path)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let parsed: Vec<Value> = serde_json::from_slice(&output.stdout).ok()?;
    parsed.into_iter().next()
}

/// Collects metadata rows for one file. Returns a JSON object with `source`
/// ("exiftool", "built-in" or "none") and a `rows` array of label/value pairs.
pub fn read(path: &Path) -> Value {
    let mut rows: Vec<(String, String)> = Vec::new();
    if let Ok(meta) = std::fs::metadata(path) {
        rows.push(("Size".to_string(), crate::util::format_size(meta.len())));
    }
    let mime = crate::native::mime_type(path, true);
    if !mime.is_empty() {
        rows.push(("Format".to_string(), mime));
    }

    let builtin_dims = detect_dimensions(path);
    let exif = run_exiftool(path);
    let source = if exif.is_some() {
        "exiftool"
    } else if builtin_dims.is_some() {
        "built-in"
    } else {
        "none"
    };

    if let Some((w, h)) = exif.as_ref().and_then(exif_dimensions).or(builtin_dims) {
        rows.push(("Dimensions".to_string(), format!("{} × {} px", w, h)));
    }
    if let Some(obj) = exif.as_ref() {
        rows.extend(exif_rows(obj));
        let seconds = exif_number(obj, "Composite:Duration")
            .or_else(|| exif_number(obj, "QuickTime:Duration"))
            .or_else(|| exif_number(obj, "File:Duration"));
        if let Some(duration) = seconds.and_then(|s| {
            let text = format_duration(s);
            (!text.is_empty()).then_some(text)
        }) {
            rows.push(("Duration".to_string(), duration));
        }
    }

    let rows: Vec<Value> = rows
        .into_iter()
        .map(|(label, value)| json!({ "label": label, "value": value }))
        .collect();
    json!({ "source": source, "rows": rows })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dimensions_from_common_headers() {
        let mut png = b"\x89PNG\r\n\x1a\n".to_vec();
        png.extend_from_slice(&13u32.to_be_bytes()); // IHDR chunk length
        png.extend_from_slice(b"IHDR");
        png.extend_from_slice(&400u32.to_be_bytes());
        png.extend_from_slice(&300u32.to_be_bytes());
        assert_eq!(dimensions_from_header(&png), Some((400, 300)));

        let gif = b"GIF89a\x40\x01\x2c\x00";
        assert_eq!(dimensions_from_header(gif), Some((320, 44)));

        let mut jpeg = vec![0xff, 0xd8, 0xff, 0xe0, 0x00, 0x04, 0x00, 0x00];
        // SOF0 marker: length 11, precision 8, 300x400, one component.
        jpeg.extend_from_slice(&[0xff, 0xc0, 0x00, 0x0b, 0x08, 0x01, 0x2c, 0x01, 0x90]);
        jpeg.extend_from_slice(&[0x01, 0x01, 0x11, 0x00]);
        assert_eq!(dimensions_from_header(&jpeg), Some((400, 300)));
    }

    #[test]
    fn exif_rows_are_curated_and_ordered() {
        let obj: Value = serde_json::from_str(
            r#"{"EXIF:Make":"Canon","EXIF:Model":"EOS R6","EXIF:ISO":"-","XMP:Title":"Trip"}"#,
        )
        .unwrap();
        assert_eq!(
            exif_rows(&obj),
            vec![
                ("Camera make".to_string(), "Canon".to_string()),
                ("Camera model".to_string(), "EOS R6".to_string()),
                ("Title".to_string(), "Trip".to_string()),
            ]
        );
    }

    #[test]
    fn duration_format() {
        assert_eq!(format_duration(75.0), "1:15");
        assert_eq!(format_duration(3723.0), "1:02:03");
        assert_eq!(format_duration(f64::NAN), "");
    }
}
