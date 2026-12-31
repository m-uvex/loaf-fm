//! Fills a whole palette from two or three colours, for the creator's simple
//! mode. Whatever the seeds, text comes out readable on what it sits on.

use std::collections::BTreeMap;

use serde::Deserialize;

use super::{Colors, DEFAULT_DARK, DEFAULT_LIGHT, TOKENS};
use crate::theme::{
    contrast_ratio, hsl_to_rgb, normalize_wallpaper_colors, parse_hex, rgb_to_hsl, to_hex,
};

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Seed {
    pub accent: String,
    /// Tone of the backgrounds; the accent's hue when empty.
    pub surface: String,
    pub secondary: String,
    /// "material", "tinted", "muted" or "neutral".
    pub style: String,
}

/// Lightness of each surface role, in `TOKENS` order for the first six.
const DARK_SURFACES: [f32; 6] = [0.075, 0.055, 0.095, 0.125, 0.165, 0.215];
const LIGHT_SURFACES: [f32; 6] = [0.975, 1.0, 0.955, 0.93, 0.905, 0.88];

fn hex(h: f32, s: f32, l: f32) -> String {
    to_hex(hsl_to_rgb((h, s, l)))
}

fn ratio(a: &str, b: &str) -> f32 {
    match (parse_hex(a), parse_hex(b)) {
        (Some(a), Some(b)) => contrast_ratio(a, b),
        _ => 1.0,
    }
}

/// `color` moved in lightness until it reaches `floor` against `on`, away from
/// whichever side `on` is on.
fn readable(color: &str, on: &str, floor: f32) -> String {
    if ratio(color, on) >= floor {
        return color.to_string();
    }
    let Some(rgb) = parse_hex(color) else {
        return color.to_string();
    };
    let (h, s, l) = rgb_to_hsl(rgb);
    let lighten = ratio("#ffffff", on) >= ratio("#000000", on);
    let step = if lighten { 0.01 } else { -0.01 };
    let mut l = l;
    for _ in 0..100 {
        l = (l + step).clamp(0.0, 1.0);
        let candidate = hex(h, s, l);
        if ratio(&candidate, on) >= floor {
            return candidate;
        }
    }
    if lighten { "#ffffff" } else { "#000000" }.to_string()
}

fn scheme(seed: &Seed, dark: bool) -> Colors {
    let accent = parse_hex(&seed.accent).unwrap_or((139, 92, 246));
    let (hue, saturation, _) = rgb_to_hsl(accent);
    let (tone_hue, tone_saturation) = match parse_hex(&seed.surface) {
        Some(rgb) => {
            let (h, s, _) = rgb_to_hsl(rgb);
            (h, s)
        }
        None => (hue, saturation),
    };
    let defaults = if dark { DEFAULT_DARK } else { DEFAULT_LIGHT };
    let mut c: Colors = TOKENS
        .iter()
        .zip(defaults)
        .map(|(t, v)| (t.to_string(), v.to_string()))
        .collect();
    let mut set = |key: &str, value: String| {
        c.insert(key.to_string(), value);
    };

    // How much colour the surfaces and the accent keep in each style.
    let (surface_s, accent_s) = match seed.style.as_str() {
        "neutral" => (0.0, saturation),
        "muted" => (tone_saturation.min(0.2), saturation.min(0.55)),
        "tinted" => (tone_saturation.min(0.35), saturation),
        _ => (tone_saturation.min(0.14), saturation),
    };
    let levels = if dark { DARK_SURFACES } else { LIGHT_SURFACES };
    for (token, level) in TOKENS.iter().zip(levels) {
        set(token, hex(tone_hue, surface_s, level));
    }
    let text_s = surface_s.min(0.18);
    let (primary_l, on_primary_l) = if dark { (0.78, 0.14) } else { (0.40, 1.0) };
    set("primary", hex(hue, accent_s, primary_l));
    set("on_primary", hex(hue, accent_s * 0.6, on_primary_l));
    let (container_l, on_container_l) = if dark { (0.28, 0.91) } else { (0.89, 0.13) };
    set("primary_container", hex(hue, accent_s * 0.65, container_l));
    set("on_primary_container", hex(hue, accent_s, on_container_l));
    let (second_hue, second_s) = match parse_hex(&seed.secondary) {
        Some(rgb) => {
            let (h, s, _) = rgb_to_hsl(rgb);
            (h, s.min(accent_s.max(0.3)))
        }
        None => (hue, accent_s * 0.3),
    };
    set(
        "secondary_container",
        hex(second_hue, second_s * 0.7, container_l),
    );
    set(
        "on_secondary_container",
        hex(second_hue, second_s, on_container_l),
    );
    set(
        "tertiary_container",
        hex((hue + 60.0) % 360.0, accent_s * 0.35, container_l),
    );
    set(
        "on_surface",
        hex(tone_hue, text_s, if dark { 0.90 } else { 0.11 }),
    );
    set(
        "on_surface_variant",
        hex(tone_hue, text_s, if dark { 0.73 } else { 0.32 }),
    );
    set(
        "outline",
        hex(tone_hue, text_s, if dark { 0.56 } else { 0.46 }),
    );
    set(
        "outline_variant",
        hex(tone_hue, text_s, if dark { 0.28 } else { 0.78 }),
    );

    // Loaf's existing Material derivation takes over the roles it produces.
    if seed.style.is_empty() || seed.style == "material" {
        let payload = serde_json::json!({ "primary": to_hex(accent) }).to_string();
        let derived: serde_json::Value =
            serde_json::from_str(&normalize_wallpaper_colors(&payload)).unwrap_or_default();
        let mode = &derived[if dark { "dark" } else { "light" }];
        for token in TOKENS {
            if let Some(value) = mode[token].as_str().filter(|v| parse_hex(v).is_some()) {
                c.insert(token.to_string(), value.to_lowercase());
            }
        }
    }
    enforce(&mut c);
    c
}

/// The contrast floor, applied to every style.
fn enforce(c: &mut BTreeMap<String, String>) {
    let mut floor = |token: &str, on: &str, ratio: f32| {
        let fixed = readable(&c[token], &c[on], ratio);
        c.insert(token.to_string(), fixed);
    };
    // The highest surface is the one text is hardest to read on.
    floor("on_surface", "surface_container_highest", 7.0);
    floor("on_surface_variant", "surface_container_highest", 4.5);
    floor("outline", "background", 3.0);
    floor("primary", "surface_container_high", 3.0);
    floor("on_primary", "primary", 4.5);
    floor("on_primary_container", "primary_container", 4.5);
    floor("on_secondary_container", "secondary_container", 4.5);
    floor("on_error", "error", 4.5);
    floor("on_error_container", "error_container", 4.5);
}

/// `{"dark": {...}, "light": {...}}` for a `Seed` given as JSON.
pub fn generate_json(seed: &str) -> String {
    let seed: Seed = serde_json::from_str(seed).unwrap_or_default();
    serde_json::json!({ "dark": scheme(&seed, true), "light": scheme(&seed, false) }).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn any_seed_keeps_text_readable_in_every_style() {
        for accent in ["#000000", "#ffffff", "#ffff00", "#1010f0", "#808080"] {
            for style in ["material", "tinted", "muted", "neutral"] {
                for dark in [true, false] {
                    let seed = Seed {
                        accent: accent.into(),
                        surface: "#ff0000".into(),
                        secondary: "#00ff00".into(),
                        style: style.into(),
                    };
                    let c = scheme(&seed, dark);
                    assert_eq!(c.len(), TOKENS.len());
                    for (text, on) in [
                        ("on_surface", "surface_container_highest"),
                        ("on_surface", "background"),
                        ("on_primary", "primary"),
                        ("on_primary_container", "primary_container"),
                        ("on_secondary_container", "secondary_container"),
                    ] {
                        assert!(
                            ratio(&c[text], &c[on]) >= 4.5,
                            "{accent} {style} dark={dark}: {text} on {on}"
                        );
                    }
                }
            }
        }
    }
}
