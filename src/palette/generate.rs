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

/// OKLCH to `#rrggbb`, giving up chroma until the colour fits in sRGB.
fn oklch(l: f32, c: f32, h: f32) -> String {
    let (sin, cos) = h.to_radians().sin_cos();
    let mut c = c;
    loop {
        let (a, b) = (c * cos, c * sin);
        let lms = [
            (l + 0.396_337_78 * a + 0.215_803_76 * b).powi(3),
            (l - 0.105_561_346 * a - 0.063_854_17 * b).powi(3),
            (l - 0.089_484_18 * a - 1.291_485_5 * b).powi(3),
        ];
        let linear = [
            4.076_741_7 * lms[0] - 3.307_711_6 * lms[1] + 0.230_969_94 * lms[2],
            -1.268_438 * lms[0] + 2.609_757_4 * lms[1] - 0.341_319_4 * lms[2],
            -0.004_196_086 * lms[0] - 0.703_418_6 * lms[1] + 1.707_614_7 * lms[2],
        ];
        if c <= 0.0 || linear.iter().all(|v| (-0.001..=1.001).contains(v)) {
            let [r, g, b] = linear.map(|v| {
                let v = v.clamp(0.0, 1.0);
                let srgb = if v <= 0.003_130_8 {
                    12.92 * v
                } else {
                    1.055 * v.powf(1.0 / 2.4) - 0.055
                };
                (srgb * 255.0).round() as u8
            });
            return to_hex((r, g, b));
        }
        c = (c - 0.005).max(0.0);
    }
}

/// Lightness, chroma and hue of a colour in OKLCH.
fn to_oklch((r, g, b): (u8, u8, u8)) -> (f32, f32, f32) {
    let [r, g, b] = [r, g, b].map(|v| {
        let v = f32::from(v) / 255.0;
        if v <= 0.040_45 {
            v / 12.92
        } else {
            ((v + 0.055) / 1.055).powf(2.4)
        }
    });
    let l = (0.412_221_47 * r + 0.536_332_54 * g + 0.051_445_99 * b).cbrt();
    let m = (0.211_903_5 * r + 0.680_699_5 * g + 0.107_396_96 * b).cbrt();
    let s = (0.088_302_46 * r + 0.281_718_85 * g + 0.629_978_7 * b).cbrt();
    let light = 0.210_454_26 * l + 0.793_617_8 * m - 0.004_072_047 * s;
    let a = 1.977_998_5 * l - 2.428_592_2 * m + 0.450_593_7 * s;
    let b = 0.025_904_037 * l + 0.782_771_77 * m - 0.808_675_77 * s;
    (light, a.hypot(b), b.atan2(a).to_degrees())
}

/// A palette mode rebuilt from its accent in one of the Material 3 colour
/// styles. Error colours stay as the palette has them.
fn restyle(base: &Colors, style: &str, dark: bool) -> Colors {
    let Some(accent) = base.get("primary").and_then(|v| parse_hex(v)) else {
        return base.clone();
    };
    let (accent_l, chroma, hue) = to_oklch(accent);
    // Chroma of primary, secondary and surfaces; hue turns of primary,
    // secondary, surfaces and tertiary.
    let (p, s, n, turn) = match style {
        "tonal" => (0.095, 0.045, 0.012, [0.0, 0.0, 0.0, 60.0]),
        "vibrant" => (0.21, 0.10, 0.03, [0.0, 15.0, 0.0, 50.0]),
        "expressive" => (0.14, 0.09, 0.032, [240.0, 20.0, 15.0, 120.0]),
        "fidelity" => (chroma, chroma * 0.5, chroma * 0.15, [0.0, 0.0, 0.0, 60.0]),
        "neutral" => (0.045, 0.018, 0.003, [0.0, 0.0, 0.0, 40.0]),
        "monochrome" => (0.0, 0.0, 0.0, [0.0; 4]),
        _ => return base.clone(),
    };
    // A grey accent has no hue of its own to amplify.
    let grey = chroma < 0.02;
    let (p, s, n) = if grey { (0.0, 0.0, 0.0) } else { (p, s, n) };
    let [ph, sh, nh, th] = turn.map(|t| (hue + t) % 360.0);
    let mut c = base.clone();
    let mut set = |key: &str, value: String| {
        c.insert(key.to_string(), value);
    };
    let surfaces = if dark {
        [0.178, 0.150, 0.208, 0.232, 0.275, 0.322]
    } else {
        [0.982, 1.0, 0.962, 0.942, 0.918, 0.893]
    };
    for (token, level) in TOKENS.iter().zip(surfaces) {
        set(token, oklch(level, n, nh));
    }
    let pick = |d: f32, l: f32| if dark { d } else { l };
    let primary_l = match style {
        "fidelity" => accent_l.clamp(pick(0.65, 0.40), pick(0.88, 0.62)),
        "monochrome" => pick(0.92, 0.25),
        _ => pick(0.82, 0.52),
    };
    set("primary", oklch(primary_l, p, ph));
    set("on_primary", oklch(pick(0.25, 1.0), p * 0.5, ph));
    let (container, on) = (pick(0.42, 0.90), pick(0.94, 0.27));
    set(
        "primary_container",
        oklch(container, p * pick(0.8, 0.65), ph),
    );
    set("on_primary_container", oklch(on, p * 0.5, ph));
    set("secondary_container", oklch(pick(0.37, 0.90), s, sh));
    set("on_secondary_container", oklch(on, s * 0.6, sh));
    set("tertiary_container", oklch(container, p * 0.6, th));
    set("on_surface", oklch(pick(0.94, 0.22), n.min(0.015), nh));
    set(
        "on_surface_variant",
        oklch(pick(0.80, 0.43), n.min(0.03), nh),
    );
    set("outline", oklch(pick(0.64, 0.57), n, nh));
    set("outline_variant", oklch(pick(0.40, 0.82), n, nh));
    enforce(&mut c);
    c
}

/// Both modes of a palette, given as `{"dark": {...}, "light": {...}}`, in a
/// colour style.
pub fn restyle_json(palette: &str, style: &str) -> String {
    #[derive(Deserialize, Default)]
    #[serde(default)]
    struct Modes {
        dark: Colors,
        light: Colors,
    }
    let modes: Modes = serde_json::from_str(palette).unwrap_or_default();
    serde_json::json!({
        "dark": restyle(&modes.dark, style, true),
        "light": restyle(&modes.light, style, false),
    })
    .to_string()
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
    fn every_colour_style_keeps_text_readable() {
        for accent in ["#f5bd6d", "#88c0d0", "#808080", "#0000ff"] {
            let seed = Seed {
                accent: accent.into(),
                ..Seed::default()
            };
            for style in [
                "tonal",
                "vibrant",
                "expressive",
                "fidelity",
                "neutral",
                "monochrome",
            ] {
                for dark in [true, false] {
                    let c = restyle(&scheme(&seed, dark), style, dark);
                    for (text, on) in [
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
