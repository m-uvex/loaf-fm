//! QR matrices for share links, handed to QML which draws them natively.

use qrcode::{Color, EcLevel, QrCode};

/// `{"size": n, "bits": "0101..."}` row-major, 1 = dark module.
pub fn matrix_json(text: &str) -> serde_json::Value {
    let Ok(code) = QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M) else {
        return serde_json::json!({ "size": 0, "bits": "" });
    };
    let bits: String = code
        .to_colors()
        .iter()
        .map(|c| if *c == Color::Dark { '1' } else { '0' })
        .collect();
    serde_json::json!({ "size": code.width(), "bits": bits })
}
