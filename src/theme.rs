//! System appearance, dark mode detection, and wallpaper palettes.

use std::fs;
use std::path::{Path, PathBuf};

fn run_cmd_stdout(cmd: &str, args: &[&str]) -> Option<String> {
    let output = std::process::Command::new(cmd).args(args).output().ok()?;
    if !output.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

fn dark_from_gsettings() -> Option<bool> {
    let out = run_cmd_stdout(
        "gsettings",
        &["get", "org.gnome.desktop.interface", "color-scheme"],
    )?;
    let s = out.to_lowercase();
    if s.contains("prefer-dark") {
        Some(true)
    } else if s.contains("prefer-light") {
        Some(false)
    } else {
        // "default"/unset means "no preference": try the next source.
        None
    }
}

fn dark_from_portal() -> Option<bool> {
    let out = run_cmd_stdout(
        "gdbus",
        &[
            "call",
            "--session",
            "--dest",
            "org.freedesktop.portal.Desktop",
            "--object-path",
            "/org/freedesktop/portal/desktop",
            "--method",
            "org.freedesktop.portal.Settings.Read",
            "org.freedesktop.appearance",
            "color-scheme",
        ],
    )?;
    // Reply shape: (<uint32 1>,) where 0 = no preference, 1 = prefer dark, 2 = prefer light.
    if out.contains("uint32 1") {
        Some(true)
    } else if out.contains("uint32 2") {
        Some(false)
    } else {
        None
    }
}

fn dark_from_gtk_settings() -> Option<bool> {
    let home = std::env::var("HOME").unwrap_or_default();
    let candidates = [
        std::env::var("XDG_CONFIG_HOME")
            .ok()
            .map(|c| PathBuf::from(c).join("gtk-3.0/settings.ini")),
        std::env::var("XDG_CONFIG_HOME")
            .ok()
            .map(|c| PathBuf::from(c).join("gtk-4.0/settings.ini")),
        Some(PathBuf::from(&home).join(".config/gtk-3.0/settings.ini")),
        Some(PathBuf::from(&home).join(".config/gtk-4.0/settings.ini")),
    ];

    for candidate in candidates.into_iter().flatten() {
        let Ok(content) = fs::read_to_string(&candidate) else {
            continue;
        };
        for line in content.lines() {
            let line = line.trim();
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            if key.trim() != "gtk-application-prefer-dark-theme" {
                continue;
            }
            let v = value.trim().to_lowercase();
            if v == "1" || v == "true" || v == "yes" || v == "on" {
                return Some(true);
            }
            if v == "0" || v == "false" || v == "no" || v == "off" {
                return Some(false);
            }
        }
    }
    None
}

/// Detection order: gsettings -> XDG desktop portal -> GTK settings.ini -> dark.
pub fn detect_system_dark_mode() -> bool {
    if let Some(dark) = dark_from_gsettings() {
        return dark;
    }
    if let Some(dark) = dark_from_portal() {
        return dark;
    }
    if let Some(dark) = dark_from_gtk_settings() {
        return dark;
    }
    true
}

pub fn read_system_hostname() -> String {
    if let Ok(s) = fs::read_to_string("/proc/sys/kernel/hostname") {
        let trimmed = s.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    "PC".to_string()
}

pub(crate) fn parse_hex(s: &str) -> Option<(u8, u8, u8)> {
    let s = s.trim().trim_start_matches('#');
    if s.len() == 3 {
        let r = u8::from_str_radix(&s[0..1], 16).ok()? * 17;
        let g = u8::from_str_radix(&s[1..2], 16).ok()? * 17;
        let b = u8::from_str_radix(&s[2..3], 16).ok()? * 17;
        Some((r, g, b))
    } else if s.len() == 6 {
        let r = u8::from_str_radix(&s[0..2], 16).ok()?;
        let g = u8::from_str_radix(&s[2..4], 16).ok()?;
        let b = u8::from_str_radix(&s[4..6], 16).ok()?;
        Some((r, g, b))
    } else {
        None
    }
}

pub(crate) fn to_hex((r, g, b): (u8, u8, u8)) -> String {
    format!("#{:02x}{:02x}{:02x}", r, g, b)
}

pub(crate) fn rgb_to_hsl((r, g, b): (u8, u8, u8)) -> (f32, f32, f32) {
    let rf = (r as f32) / 255.0;
    let gf = (g as f32) / 255.0;
    let bf = (b as f32) / 255.0;
    let max = rf.max(gf).max(bf);
    let min = rf.min(gf).min(bf);
    let d = max - min;
    let l = (max + min) / 2.0;
    if d.abs() < 1e-4 {
        return (0.0, 0.0, l);
    }
    let s = if l > 0.5 {
        d / (2.0 - max - min)
    } else {
        d / (max + min)
    };
    let mut h = if (max - rf).abs() < 1e-4 {
        (gf - bf) / d + (if gf < bf { 6.0 } else { 0.0 })
    } else if (max - gf).abs() < 1e-4 {
        (bf - rf) / d + 2.0
    } else {
        (rf - gf) / d + 4.0
    };
    h *= 60.0;
    (h, s, l)
}

fn hue_to_rgb(p: f32, q: f32, mut t: f32) -> f32 {
    if t < 0.0 {
        t += 1.0;
    }
    if t > 1.0 {
        t -= 1.0;
    }
    if t < 1.0 / 6.0 {
        return p + (q - p) * 6.0 * t;
    }
    if t < 1.0 / 2.0 {
        return q;
    }
    if t < 2.0 / 3.0 {
        return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
    }
    p
}

pub(crate) fn hsl_to_rgb((h, s, l): (f32, f32, f32)) -> (u8, u8, u8) {
    let l_clamped = l.clamp(0.0, 1.0);
    if s <= 1e-4 {
        let val = (l_clamped * 255.0).round() as u8;
        return (val, val, val);
    }
    let q = if l_clamped < 0.5 {
        l_clamped * (1.0 + s)
    } else {
        l_clamped + s - l_clamped * s
    };
    let p = 2.0 * l_clamped - q;
    let h_norm = (h.rem_euclid(360.0)) / 360.0;
    let r = (hue_to_rgb(p, q, h_norm + 1.0 / 3.0).clamp(0.0, 1.0) * 255.0).round() as u8;
    let g = (hue_to_rgb(p, q, h_norm).clamp(0.0, 1.0) * 255.0).round() as u8;
    let b = (hue_to_rgb(p, q, h_norm - 1.0 / 3.0).clamp(0.0, 1.0) * 255.0).round() as u8;
    (r, g, b)
}

fn channel_lum(c: u8) -> f32 {
    let v = (c as f32) / 255.0;
    if v <= 0.04045 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

fn relative_lum(rgb: (u8, u8, u8)) -> f32 {
    0.2126 * channel_lum(rgb.0) + 0.7152 * channel_lum(rgb.1) + 0.0722 * channel_lum(rgb.2)
}

pub(crate) fn contrast_ratio(c1: (u8, u8, u8), c2: (u8, u8, u8)) -> f32 {
    let l1 = relative_lum(c1);
    let l2 = relative_lum(c2);
    let (bright, dark) = if l1 > l2 { (l1, l2) } else { (l2, l1) };
    (bright + 0.05) / (dark + 0.05)
}

fn ensure_contrast(text_hex: &str, bg_hex: &str, min_contrast: f32, prefer_light: bool) -> String {
    let Some(bg_rgb) = parse_hex(bg_hex) else {
        return text_hex.to_string();
    };
    let Some(text_rgb) = parse_hex(text_hex) else {
        return text_hex.to_string();
    };
    if contrast_ratio(text_rgb, bg_rgb) >= min_contrast {
        return text_hex.to_string();
    }
    let (h, s, _) = rgb_to_hsl(text_rgb);
    for i in 1..25 {
        let candidate_l = if prefer_light {
            (0.5 + i as f32 * 0.02).clamp(0.04, 0.98)
        } else {
            (0.5 - i as f32 * 0.02).clamp(0.04, 0.98)
        };
        let candidate_rgb = hsl_to_rgb((h, s * 0.7, candidate_l));
        if contrast_ratio(candidate_rgb, bg_rgb) >= min_contrast {
            return to_hex(candidate_rgb);
        }
    }
    let fallback_l = if prefer_light { 0.96 } else { 0.08 };
    to_hex(hsl_to_rgb((h, s * 0.5, fallback_l)))
}

/// Keep a container on its own side of the theme. Some palettes (Material's
/// expressive and content schemes) give a pale container in dark mode or a deep
/// one in light mode, but Loaf puts the normal text colour on containers.
fn tame_container(container_hex: &str, text_hex: &str, dark: bool) -> String {
    const MIN_CONTRAST: f32 = 6.0;
    let (Some(rgb), Some(text)) = (parse_hex(container_hex), parse_hex(text_hex)) else {
        return container_hex.to_string();
    };
    if contrast_ratio(rgb, text) >= MIN_CONTRAST {
        return container_hex.to_string();
    }
    // A pale colour's saturation turns garish once it is darkened.
    let (h, s, l) = rgb_to_hsl(rgb);
    let s = s.min(if dark { 0.32 } else { 0.6 });
    let mut l = l;
    loop {
        l += if dark { -0.01 } else { 0.01 };
        let candidate = hsl_to_rgb((h, s, l));
        if contrast_ratio(candidate, text) >= MIN_CONTRAST || !(0.05..=0.97).contains(&l) {
            return to_hex(candidate);
        }
    }
}

fn str_from<'a>(obj: &'a serde_json::Map<String, serde_json::Value>, key: &str) -> Option<&'a str> {
    obj.get(key).and_then(|v| v.as_str())
}

/// Pick the most representative swatch from a generated palette (pywal's
/// `colors.colorN` or an array such as Aether's `palette`). A fixed index like
/// `color4` is arbitrary and is frequently a muddy brown; prefer a saturated
/// colour in the mid-lightness range instead.
fn representative_accent(val: &serde_json::Value) -> Option<String> {
    let mut best: Option<(f32, String)> = None;
    let mut consider = |hex: &str| {
        let Some(rgb) = parse_hex(hex) else { return };
        let (_, s, l) = rgb_to_hsl(rgb);
        if s < 0.12 || !(0.15..=0.85).contains(&l) {
            return;
        }
        let score = s * (1.0 - (l - 0.5).abs() * 1.2);
        if best.as_ref().is_none_or(|(top, _)| score > *top) {
            best = Some((score, hex.to_string()));
        }
    };
    if let Some(obj) = val.get("colors").and_then(|c| c.as_object()) {
        for (key, value) in obj {
            if key.starts_with("color") {
                if let Some(hex) = value.as_str() {
                    consider(hex);
                }
            }
        }
    }
    if let Some(arr) = val.get("palette").and_then(|p| p.as_array()) {
        for value in arr {
            if let Some(hex) = value.as_str() {
                consider(hex);
            }
        }
    }
    best.map(|(_, hex)| hex)
}

pub fn normalize_wallpaper_colors(content: &str) -> String {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(content) else {
        return content.to_string();
    };

    // If source already has nested colors.dark and colors.light (e.g. DMS / Matugen multi-mode)
    let nested_dark = val
        .get("colors")
        .and_then(|c| c.get("dark"))
        .and_then(|d| d.as_object());
    let nested_light = val
        .get("colors")
        .and_then(|c| c.get("light"))
        .and_then(|l| l.as_object());

    // Otherwise pywal's 16 colors.
    let pywal_colors = val.get("colors").and_then(|c| c.as_object());
    let pywal_special = val.get("special").and_then(|s| s.as_object());

    // Extract seed primary and background. Generated palettes rarely expose a
    // `primary` token, so fall back to their most representative swatch before
    // considering a fixed index.
    let representative = representative_accent(&val);
    let raw_primary = val
        .get("primary")
        .and_then(|v| v.as_str())
        .or_else(|| nested_dark.and_then(|d| str_from(d, "primary")))
        .or_else(|| nested_light.and_then(|l| str_from(l, "primary")))
        .or_else(|| pywal_colors.and_then(|c| str_from(c, "primary")))
        .or(representative.as_deref())
        .or_else(|| val.get("color4").and_then(|v| v.as_str()))
        .or_else(|| pywal_colors.and_then(|c| str_from(c, "color4")))
        .or_else(|| val.get("color1").and_then(|v| v.as_str()))
        .or_else(|| pywal_colors.and_then(|c| str_from(c, "color1")))
        .unwrap_or("#9aa0a6");

    let raw_bg = val
        .get("background")
        .and_then(|v| v.as_str())
        .or_else(|| nested_dark.and_then(|d| str_from(d, "background")))
        .or_else(|| pywal_special.and_then(|s| str_from(s, "background")))
        .or_else(|| pywal_colors.and_then(|c| str_from(c, "background")))
        .or_else(|| pywal_colors.and_then(|c| str_from(c, "color0")))
        .or_else(|| val.get("color0").and_then(|v| v.as_str()))
        .unwrap_or("#141417");

    let primary_rgb = parse_hex(raw_primary).unwrap_or((154, 160, 166));
    let (p_h, p_s, _) = rgb_to_hsl(primary_rgb);
    let bg_rgb = parse_hex(raw_bg).unwrap_or((20, 20, 23));
    let (bg_h, bg_s, _) = rgb_to_hsl(bg_rgb);

    // A dark (or near-white) background has a tiny, arbitrary hue — usually
    // orange/brown from one channel being a couple of steps higher. Derive
    // tints from the accent's hue instead, and only use the background hue
    // when the accent itself is achromatic.
    let tint_h = if p_s >= 0.12 {
        p_h
    } else if bg_s >= 0.12 {
        bg_h
    } else {
        240.0
    };
    let tint_s = if p_s >= 0.12 {
        p_s.clamp(0.06, 0.25)
    } else {
        bg_s.clamp(0.04, 0.18)
    };

    // Light source colors (e.g. matugen in light mode)?
    let source_is_light = relative_lum(bg_rgb) > 0.40;

    // Build dark palette:
    // A light source can't lend its surfaces to the dark palette: derive dark tones instead.
    let dark_bg = if source_is_light {
        val.get("inverse_surface")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "background")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.07))))
    } else {
        raw_bg.to_string()
    };

    let dark_surf_lowest = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.04)))
    } else {
        val.get("surface_container_lowest")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container_lowest")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s, 0.04))))
    };

    let dark_surf_low = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.09)))
    } else {
        val.get("surface_container_low")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container_low")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s, 0.09))))
    };

    let dark_surf = if source_is_light {
        val.get("inverse_surface")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.13))))
    } else {
        val.get("surface_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s, 0.13))))
    };

    let dark_surf_high = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.17)))
    } else {
        val.get("surface_container_high")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container_high")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s, 0.17))))
    };

    let dark_surf_highest = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, tint_s * 0.8, 0.22)))
    } else {
        val.get("surface_container_highest")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "surface_container_highest")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s, 0.22))))
    };

    let dark_primary = if source_is_light {
        val.get("inverse_primary")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "primary")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, p_s.max(0.4), 0.76))))
    } else {
        raw_primary.to_string()
    };

    let dark_on_primary = if source_is_light {
        to_hex(hsl_to_rgb((p_h, p_s * 0.7, 0.14)))
    } else {
        val.get("on_primary")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_primary")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, p_s * 0.7, 0.14))))
    };

    let dark_container = if source_is_light {
        to_hex(hsl_to_rgb((p_h, p_s * 0.6, 0.28)))
    } else {
        val.get("primary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "primary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, p_s * 0.6, 0.28))))
    };

    let dark_on_container = if source_is_light {
        to_hex(hsl_to_rgb((p_h, p_s * 0.5, 0.92)))
    } else {
        val.get("on_primary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_primary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, p_s * 0.5, 0.92))))
    };

    let dark_sec_container = if source_is_light {
        to_hex(hsl_to_rgb((
            (p_h + 25.0) % 360.0,
            (p_s * 0.5).max(0.12),
            0.24,
        )))
    } else {
        val.get("secondary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "secondary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.5).max(0.12),
                    0.24,
                )))
            })
    };

    let dark_on_sec_container = if source_is_light {
        to_hex(hsl_to_rgb((
            (p_h + 25.0) % 360.0,
            (p_s * 0.4).max(0.1),
            0.90,
        )))
    } else {
        val.get("on_secondary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_secondary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.4).max(0.1),
                    0.90,
                )))
            })
    };

    let dark_tertiary_container = if source_is_light {
        to_hex(hsl_to_rgb((
            (p_h + 50.0) % 360.0,
            (p_s * 0.4).max(0.1),
            0.22,
        )))
    } else {
        val.get("tertiary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "tertiary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 50.0) % 360.0,
                    (p_s * 0.4).max(0.1),
                    0.22,
                )))
            })
    };

    let raw_dark_text = if source_is_light {
        val.get("inverse_on_surface")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_surface")))
            .unwrap_or("#e6e2dd")
    } else {
        val.get("on_surface")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_surface")))
            .or_else(|| pywal_special.and_then(|s| str_from(s, "foreground")))
            .or_else(|| pywal_colors.and_then(|c| str_from(c, "foreground")))
            .or_else(|| val.get("foreground").and_then(|v| v.as_str()))
            .unwrap_or("#e6e2dd")
    };

    let raw_dark_muted = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, 0.12, 0.72)))
    } else {
        val.get("on_surface_variant")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "on_surface_variant")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.12, 0.72))))
    };

    let dark_text = ensure_contrast(raw_dark_text, &dark_surf, 9.0, true);
    let dark_muted = ensure_contrast(&raw_dark_muted, &dark_surf, 4.5, true);
    let dark_container = tame_container(&dark_container, &dark_text, true);
    let dark_sec_container = tame_container(&dark_sec_container, &dark_text, true);
    let dark_tertiary_container = tame_container(&dark_tertiary_container, &dark_text, true);
    let dark_on_container = ensure_contrast(&dark_on_container, &dark_container, 4.5, true);
    let dark_on_sec_container =
        ensure_contrast(&dark_on_sec_container, &dark_sec_container, 4.5, true);

    let dark_outline = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, 0.10, 0.56)))
    } else {
        val.get("outline")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "outline")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.10, 0.56))))
    };

    let dark_outline_variant = if source_is_light {
        to_hex(hsl_to_rgb((tint_h, 0.15, 0.28)))
    } else {
        val.get("outline_variant")
            .and_then(|v| v.as_str())
            .or_else(|| nested_dark.and_then(|d| str_from(d, "outline_variant")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.15, 0.28))))
    };

    // Build light palette:
    // A light source already has light tokens: use them as is.
    let light_bg = if source_is_light {
        val.get("background")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "background")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.98))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "background"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.98))))
    };

    let light_surf_lowest = if source_is_light {
        val.get("surface_container_lowest")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "surface_container_lowest")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| "#ffffff".to_string())
    } else {
        nested_light
            .and_then(|l| str_from(l, "surface_container_lowest"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| "#ffffff".to_string())
    };

    let light_surf_low = if source_is_light {
        val.get("surface_container_low")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "surface_container_low")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.96))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "surface_container_low"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.96))))
    };

    let light_surf = if source_is_light {
        val.get("surface_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "surface_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.93))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "surface_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.93))))
    };

    let light_surf_high = if source_is_light {
        val.get("surface_container_high")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "surface_container_high")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.89))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "surface_container_high"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.89))))
    };

    let light_surf_highest = if source_is_light {
        val.get("surface_container_highest")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "surface_container_highest")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.85))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "surface_container_highest"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, tint_s * 0.6, 0.85))))
    };

    let light_primary = if source_is_light {
        raw_primary.to_string()
    } else {
        val.get("inverse_primary")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string())
            .or_else(|| {
                nested_light
                    .and_then(|l| str_from(l, "primary"))
                    .map(|s| s.to_string())
            })
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, p_s.max(0.65), 0.38))))
    };

    let light_on_primary = if source_is_light {
        val.get("on_primary")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "on_primary")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| "#ffffff".to_string())
    } else {
        nested_light
            .and_then(|l| str_from(l, "on_primary"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| "#ffffff".to_string())
    };

    let light_container = if source_is_light {
        val.get("primary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "primary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, (p_s * 0.55).max(0.15), 0.88))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "primary_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, (p_s * 0.55).max(0.15), 0.88))))
    };

    let light_on_container = if source_is_light {
        val.get("on_primary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "on_primary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, (p_s * 0.75).max(0.3), 0.14))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "on_primary_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((p_h, (p_s * 0.75).max(0.3), 0.14))))
    };

    let light_sec_container = if source_is_light {
        val.get("secondary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "secondary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.45).max(0.12),
                    0.87,
                )))
            })
    } else {
        nested_light
            .and_then(|l| str_from(l, "secondary_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.45).max(0.12),
                    0.87,
                )))
            })
    };

    let light_on_sec_container = if source_is_light {
        val.get("on_secondary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "on_secondary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.7).max(0.25),
                    0.15,
                )))
            })
    } else {
        nested_light
            .and_then(|l| str_from(l, "on_secondary_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 25.0) % 360.0,
                    (p_s * 0.7).max(0.25),
                    0.15,
                )))
            })
    };

    let light_tertiary_container = if source_is_light {
        val.get("tertiary_container")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "tertiary_container")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 50.0) % 360.0,
                    (p_s * 0.35).max(0.1),
                    0.88,
                )))
            })
    } else {
        nested_light
            .and_then(|l| str_from(l, "tertiary_container"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| {
                to_hex(hsl_to_rgb((
                    (p_h + 50.0) % 360.0,
                    (p_s * 0.35).max(0.1),
                    0.88,
                )))
            })
    };

    let raw_light_text = if source_is_light {
        val.get("on_surface")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "on_surface")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| "#1d1b19".to_string())
    } else {
        nested_light
            .and_then(|l| str_from(l, "on_surface"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.12, 0.12))))
    };

    let raw_light_muted = if source_is_light {
        val.get("on_surface_variant")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "on_surface_variant")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.15, 0.36))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "on_surface_variant"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.15, 0.36))))
    };

    let light_text = ensure_contrast(&raw_light_text, &light_surf, 9.0, false);
    let light_muted = ensure_contrast(&raw_light_muted, &light_surf, 4.5, false);
    let light_container = tame_container(&light_container, &light_text, false);
    let light_sec_container = tame_container(&light_sec_container, &light_text, false);
    let light_tertiary_container = tame_container(&light_tertiary_container, &light_text, false);
    let light_on_container = ensure_contrast(&light_on_container, &light_container, 4.5, false);
    let light_on_sec_container =
        ensure_contrast(&light_on_sec_container, &light_sec_container, 4.5, false);

    let light_outline = if source_is_light {
        val.get("outline")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "outline")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.12, 0.48))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "outline"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.12, 0.48))))
    };

    let light_outline_variant = if source_is_light {
        val.get("outline_variant")
            .and_then(|v| v.as_str())
            .or_else(|| nested_light.and_then(|l| str_from(l, "outline_variant")))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.15, 0.78))))
    } else {
        nested_light
            .and_then(|l| str_from(l, "outline_variant"))
            .map(|s| s.to_string())
            .unwrap_or_else(|| to_hex(hsl_to_rgb((tint_h, 0.15, 0.78))))
    };

    let mut dark_map = serde_json::Map::new();
    dark_map.insert("background".to_string(), serde_json::json!(dark_bg));
    dark_map.insert(
        "surface_container_lowest".to_string(),
        serde_json::json!(dark_surf_lowest),
    );
    dark_map.insert(
        "surface_container_low".to_string(),
        serde_json::json!(dark_surf_low),
    );
    dark_map.insert(
        "surface_container".to_string(),
        serde_json::json!(dark_surf),
    );
    dark_map.insert(
        "surface_container_high".to_string(),
        serde_json::json!(dark_surf_high),
    );
    dark_map.insert(
        "surface_container_highest".to_string(),
        serde_json::json!(dark_surf_highest),
    );
    dark_map.insert("primary".to_string(), serde_json::json!(dark_primary));
    dark_map.insert("on_primary".to_string(), serde_json::json!(dark_on_primary));
    dark_map.insert(
        "primary_container".to_string(),
        serde_json::json!(dark_container),
    );
    dark_map.insert(
        "on_primary_container".to_string(),
        serde_json::json!(dark_on_container),
    );
    dark_map.insert(
        "secondary_container".to_string(),
        serde_json::json!(dark_sec_container),
    );
    dark_map.insert(
        "on_secondary_container".to_string(),
        serde_json::json!(dark_on_sec_container),
    );
    dark_map.insert(
        "tertiary_container".to_string(),
        serde_json::json!(dark_tertiary_container),
    );
    dark_map.insert("on_surface".to_string(), serde_json::json!(dark_text));
    dark_map.insert(
        "on_surface_variant".to_string(),
        serde_json::json!(dark_muted),
    );
    dark_map.insert("outline".to_string(), serde_json::json!(dark_outline));
    dark_map.insert(
        "outline_variant".to_string(),
        serde_json::json!(dark_outline_variant),
    );

    let mut light_map = serde_json::Map::new();
    light_map.insert("background".to_string(), serde_json::json!(light_bg));
    light_map.insert(
        "surface_container_lowest".to_string(),
        serde_json::json!(light_surf_lowest),
    );
    light_map.insert(
        "surface_container_low".to_string(),
        serde_json::json!(light_surf_low),
    );
    light_map.insert(
        "surface_container".to_string(),
        serde_json::json!(light_surf),
    );
    light_map.insert(
        "surface_container_high".to_string(),
        serde_json::json!(light_surf_high),
    );
    light_map.insert(
        "surface_container_highest".to_string(),
        serde_json::json!(light_surf_highest),
    );
    light_map.insert("primary".to_string(), serde_json::json!(light_primary));
    light_map.insert(
        "on_primary".to_string(),
        serde_json::json!(light_on_primary),
    );
    light_map.insert(
        "primary_container".to_string(),
        serde_json::json!(light_container),
    );
    light_map.insert(
        "on_primary_container".to_string(),
        serde_json::json!(light_on_container),
    );
    light_map.insert(
        "secondary_container".to_string(),
        serde_json::json!(light_sec_container),
    );
    light_map.insert(
        "on_secondary_container".to_string(),
        serde_json::json!(light_on_sec_container),
    );
    light_map.insert(
        "tertiary_container".to_string(),
        serde_json::json!(light_tertiary_container),
    );
    light_map.insert("on_surface".to_string(), serde_json::json!(light_text));
    light_map.insert(
        "on_surface_variant".to_string(),
        serde_json::json!(light_muted),
    );
    light_map.insert("outline".to_string(), serde_json::json!(light_outline));
    light_map.insert(
        "outline_variant".to_string(),
        serde_json::json!(light_outline_variant),
    );

    let mut out = dark_map.clone();
    out.insert("dark".to_string(), serde_json::Value::Object(dark_map));
    out.insert("light".to_string(), serde_json::Value::Object(light_map));

    serde_json::to_string(&out).unwrap_or_else(|_| content.to_string())
}

fn parse_rgb_triplet(s: &str) -> Option<String> {
    let mut parts = s.split(',').map(str::trim);
    let r = parts.next()?.parse::<u8>().ok()?;
    let g = parts.next()?.parse::<u8>().ok()?;
    let b = parts.next()?.parse::<u8>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some(to_hex((r, g, b)))
}

fn normalize_caelestia_scheme(content: &str) -> Option<String> {
    let val: serde_json::Value = serde_json::from_str(content).ok()?;
    let colours = val
        .get("colours")
        .or_else(|| val.get("colors"))
        .and_then(|v| v.as_object())?;
    if !colours.contains_key("surfaceContainer") && !colours.contains_key("surfaceContainerLowest")
    {
        return None;
    }

    let token = |key: &str| {
        colours
            .get(key)
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| {
                if s.starts_with('#') {
                    s.to_string()
                } else {
                    format!("#{s}")
                }
            })
    };

    const MAP: &[(&str, &str)] = &[
        ("background", "background"),
        ("surfaceContainerLowest", "surface_container_lowest"),
        ("surfaceContainerLow", "surface_container_low"),
        ("surfaceContainer", "surface_container"),
        ("surfaceContainerHigh", "surface_container_high"),
        ("surfaceContainerHighest", "surface_container_highest"),
        ("primary", "primary"),
        ("onPrimary", "on_primary"),
        ("primaryContainer", "primary_container"),
        ("onPrimaryContainer", "on_primary_container"),
        ("secondaryContainer", "secondary_container"),
        ("onSecondaryContainer", "on_secondary_container"),
        ("tertiaryContainer", "tertiary_container"),
        ("onSurface", "on_surface"),
        ("onSurfaceVariant", "on_surface_variant"),
        ("outline", "outline"),
        ("outlineVariant", "outline_variant"),
        ("inverseSurface", "inverse_surface"),
        ("inversePrimary", "inverse_primary"),
        ("inverseOnSurface", "inverse_on_surface"),
    ];

    let mut flat = serde_json::Map::new();
    for (src, dst) in MAP {
        if let Some(v) = token(src) {
            flat.insert((*dst).to_string(), serde_json::json!(v));
        }
    }
    if flat.is_empty() {
        return None;
    }

    if let Some(bg) = flat.get("inverse_surface").and_then(|v| v.as_str()) {
        if parse_hex(bg)
            .map(|rgb| relative_lum(rgb) > 0.5)
            .unwrap_or(false)
        {
            let mut light = serde_json::Map::new();
            light.insert("background".to_string(), serde_json::json!(bg));
            if let Some(p) = flat.get("inverse_primary").cloned() {
                light.insert("primary".to_string(), p);
            }
            flat.insert("colors".to_string(), serde_json::json!({ "light": light }));
        }
    }

    Some(normalize_wallpaper_colors(
        &serde_json::Value::Object(flat).to_string(),
    ))
}

fn kde_accent_palette() -> Option<String> {
    let home = std::env::var("HOME").ok()?;
    let content = fs::read_to_string(Path::new(&home).join(".config/kdeglobals")).ok()?;
    normalize_kde_globals(&content)
}

fn normalize_kde_globals(content: &str) -> Option<String> {
    let mut group = String::new();
    let mut accent = None;
    let mut background = None;
    let mut foreground = None;
    for line in content.lines() {
        let line = line.trim();
        if let Some(inner) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            group = inner.to_string();
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let value = value.trim();
        if value.is_empty() {
            continue;
        }
        match (group.as_str(), key.trim()) {
            ("General", "AccentColor") => {
                accent = parse_rgb_triplet(value).or_else(|| Some(value.to_string()));
            }
            ("Colors:Window", "BackgroundNormal") => background = Some(value.to_string()),
            ("Colors:Window", "ForegroundNormal") => foreground = Some(value.to_string()),
            _ => {}
        }
    }

    let mut flat = serde_json::Map::new();
    flat.insert("primary".to_string(), serde_json::json!(accent?));
    if let Some(bg) = background {
        flat.insert("background".to_string(), serde_json::json!(bg));
    }
    if let Some(fg) = foreground {
        flat.insert("on_surface".to_string(), serde_json::json!(fg));
    }
    Some(normalize_wallpaper_colors(
        &serde_json::Value::Object(flat).to_string(),
    ))
}

/// Omarchy stores the palette Aether generated for the active wallpaper in
/// this simple `key = "value"` TOML file.
fn normalize_omarchy_colors(content: &str) -> Option<String> {
    let mut accent = None;
    let mut background = None;
    let mut foreground = None;
    for line in content.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let value = value.trim().trim_matches('"').trim_matches('\'');
        if value.is_empty() {
            continue;
        }
        match key.trim() {
            "accent" => accent = Some(value.to_string()),
            "background" => background = Some(value.to_string()),
            "foreground" => foreground = Some(value.to_string()),
            _ => {}
        }
    }
    let mut flat = serde_json::Map::new();
    flat.insert("primary".to_string(), serde_json::json!(accent?));
    if let Some(bg) = background {
        flat.insert("background".to_string(), serde_json::json!(bg));
    }
    if let Some(fg) = foreground {
        flat.insert("on_surface".to_string(), serde_json::json!(fg));
    }
    Some(normalize_wallpaper_colors(
        &serde_json::Value::Object(flat).to_string(),
    ))
}

fn wallpaper_mtime(path: &Path) -> u64 {
    fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// How a single wallpaper palette source yields its colors.
enum SourceKind {
    /// A JSON palette file read from disk.
    JsonFile,
    /// KDE `kdeglobals` accent / window colors.
    Kde,
    /// Omarchy's Aether-generated accent for the active wallpaper.
    Omarchy,
    /// A wallpaper image; the palette is seeded from its dominant colour.
    Image,
}

/// A single detected wallpaper palette source.
pub struct WallpaperSourceEntry {
    pub id: String,
    pub label: String,
    /// Generated palette JSON or KDE globals file path.
    pub path: String,
    pub mtime: u64,
    kind: SourceKind,
}

/// Every wallpaper palette source detected on this host, in preference order.
pub fn wallpaper_color_sources(home: &Path) -> Vec<WallpaperSourceEntry> {
    let mut out: Vec<WallpaperSourceEntry> = Vec::new();

    // Omarchy: the accent Aether derived for the active wallpaper. This is the
    // most faithful palette on Hyprland setups, where hyprpaper often is not
    // running and gsettings still points at the distro default wallpaper.
    let omarchy_colors = home.join(".local/state/omarchy/current/theme/colors.toml");
    if omarchy_colors.is_file()
        && fs::read_to_string(&omarchy_colors)
            .ok()
            .and_then(|c| normalize_omarchy_colors(&c))
            .is_some()
    {
        out.push(WallpaperSourceEntry {
            id: "omarchy-accent".to_string(),
            label: "Omarchy accent".to_string(),
            path: omarchy_colors.to_string_lossy().into_owned(),
            mtime: wallpaper_mtime(&omarchy_colors),
            kind: SourceKind::Omarchy,
        });
    }

    // JSON palette files, grouped by family so the list stays short.
    let json_families: &[(&str, &str, &[&str])] = &[
        (
            "quickshell",
            "Quickshell",
            &[".local/state/quickshell/user/generated/colors.json"],
        ),
        (
            "caelestia",
            "Caelestia",
            &[
                ".local/state/caelestia/scheme.json",
                ".cache/caelestia/scheme.json",
            ],
        ),
        ("wal", "pywal / Wal", &[".cache/wal/colors.json"]),
        ("wallust", "Wallust", &[".cache/wallust/colors.json"]),
        ("hellwal", "Hellwal", &[".cache/hellwal/colors.json"]),
        (
            "matugen",
            "Matugen",
            &[
                ".cache/matugen/colors.json",
                ".config/matugen/colors.json",
                ".config/matugen/generated/colors.json",
                ".local/state/matugen/colors.json",
                ".local/share/matugen/colors.json",
            ],
        ),
        (
            "dms",
            "Dank Material Shell",
            &[
                ".cache/dms/dms-colors.json",
                ".cache/DankMaterialShell/dms-colors.json",
            ],
        ),
        (
            "current-wallpaper-palette",
            "Current Wallpaper Palette",
            &[".cache/current_wallpaper_palette.json"],
        ),
    ];
    for (id, label, rel_paths) in json_families {
        for rel in rel_paths.iter().copied() {
            let path = home.join(rel);
            if !path.is_file() {
                continue;
            }
            let valid = fs::read_to_string(&path)
                .ok()
                .and_then(|c| serde_json::from_str::<serde_json::Value>(&c).ok())
                .map(|v| v.is_object() && v.as_object().map(|o| !o.is_empty()).unwrap_or(false))
                .unwrap_or(false);
            if valid {
                out.push(WallpaperSourceEntry {
                    id: id.to_string(),
                    label: label.to_string(),
                    path: path.to_string_lossy().into_owned(),
                    mtime: wallpaper_mtime(&path),
                    kind: SourceKind::JsonFile,
                });
                break; // only the first existing path per family
            }
        }
    }

    // The actual wallpaper image, from whichever wallpaper tool is running.
    // Live daemons first, then desktop environments' saved wallpaper. Each
    // probe shells out or scans /proc; time them so LOAF_TIMING can show which
    // one dominates startup.
    let hyprpaper = hyprpaper_wallpaper(home);
    let awww = awww_wallpaper();
    let swaybg = swaybg_wallpaper();
    let omarchy = omarchy_wallpaper(home);
    let kde = kde_wallpaper(home);
    let gnome = gnome_wallpaper();
    let image_sources: [(&str, &str, Option<PathBuf>); 6] = [
        ("hyprpaper", "hyprpaper", hyprpaper),
        ("awww", "awww", awww),
        ("swaybg", "swaybg", swaybg),
        ("omarchy-wallpaper", "Omarchy wallpaper", omarchy),
        ("kde-wallpaper", "KDE Plasma wallpaper", kde),
        ("gnome-wallpaper", "GNOME wallpaper", gnome),
    ];
    for (id, label, path) in image_sources {
        if let Some(path) = path.filter(|p| p.is_file()) {
            out.push(WallpaperSourceEntry {
                id: id.to_string(),
                label: label.to_string(),
                mtime: wallpaper_mtime(&path),
                path: path.to_string_lossy().into_owned(),
                kind: SourceKind::Image,
            });
        }
    }

    // KDE accent fallback.
    let kde_path = home.join(".config/kdeglobals");
    if kde_path.is_file() {
        out.push(WallpaperSourceEntry {
            id: "kde".to_string(),
            label: "KDE".to_string(),
            path: kde_path.to_string_lossy().into_owned(),
            mtime: wallpaper_mtime(&kde_path),
            kind: SourceKind::Kde,
        });
    }

    out
}

/// Load and normalize the colors for a single source entry.
fn load_source(entry: &WallpaperSourceEntry) -> Option<String> {
    match &entry.kind {
        SourceKind::JsonFile => {
            let path = Path::new(&entry.path);
            let raw_content = fs::read_to_string(path).ok()?;
            let is_object = serde_json::from_str::<serde_json::Value>(&raw_content)
                .ok()
                .map(|v| v.is_object() && v.as_object().map(|o| !o.is_empty()).unwrap_or(false))
                .unwrap_or(false);
            if !is_object {
                return None;
            }
            Some(
                normalize_caelestia_scheme(&raw_content)
                    .unwrap_or_else(|| normalize_wallpaper_colors(&raw_content)),
            )
        }
        SourceKind::Kde => kde_accent_palette(),
        SourceKind::Omarchy => {
            let content = fs::read_to_string(Path::new(&entry.path)).ok()?;
            normalize_omarchy_colors(&content)
        }
        SourceKind::Image => {
            let seed = image_seed_cached(&entry.path, entry.mtime)?;
            Some(normalize_wallpaper_colors(
                &serde_json::json!({ "primary": seed }).to_string(),
            ))
        }
    }
}

type SeedCache = Option<(String, u64, u64, String)>;

/// A cached seed is only reusable for the exact same file revision. mtime has
/// one-second resolution, so size is part of the key as well: a symlink can be
/// repointed (or a file replaced) without changing its timestamp.
fn seed_cache_is_fresh(cache: &SeedCache, path: &str, mtime: u64, size: u64) -> bool {
    cache
        .as_ref()
        .is_some_and(|(p, m, s, _)| p == path && *m == mtime && *s == size)
}

/// Seed colour for an image, cached by (path, mtime, size) so polling stays cheap.
/// Image decoding is slow; the cache lock must not be held while it runs or
/// parallel palette reads queue up behind a single decode.
fn image_seed_cached(path: &str, mtime: u64) -> Option<String> {
    cached_seed(path, mtime, || crate::native::ffi::image_seed_color(path))
}

fn cached_seed(path: &str, mtime: u64, decode: impl FnOnce() -> String) -> Option<String> {
    use std::sync::Mutex;
    static CACHE: Mutex<SeedCache> = Mutex::new(None);
    // A missing file must still reach the decode hook: callers (and tests)
    // may supply a synthetic path, and the cache key only needs a stable size.
    let size = fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    let cached = {
        let cache = crate::util::lock(&CACHE);
        if seed_cache_is_fresh(&cache, path, mtime, size) {
            cache.as_ref().map(|(_, _, _, seed)| seed.clone())
        } else {
            None
        }
    };
    if let Some(seed) = cached {
        return Some(seed);
    }
    let seed = decode();
    if seed.is_empty() {
        return None;
    }
    *crate::util::lock(&CACHE) = Some((path.to_string(), mtime, size, seed.clone()));
    Some(seed)
}

fn expand_home(raw: &str, home: &Path) -> PathBuf {
    let raw = raw.trim().trim_matches('"').trim_matches('\'');
    let raw = raw.strip_prefix("file://").unwrap_or(raw);
    match raw.strip_prefix("~/") {
        Some(rest) => home.join(rest),
        None => PathBuf::from(raw),
    }
}

fn command_stdout(program: &str, args: &[&str]) -> Option<String> {
    let bin = crate::util::which(program)?;
    let out = std::process::Command::new(bin)
        .args(args)
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// hyprpaper: ask the running daemon via `hyprctl`, else read its config.
fn hyprpaper_wallpaper(home: &Path) -> Option<PathBuf> {
    if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some() {
        if let Some(out) = command_stdout("hyprctl", &["hyprpaper", "listactive"]) {
            if let Some(p) = parse_hyprpaper_active(&out) {
                return Some(expand_home(&p, home));
            }
        }
    }
    let conf = fs::read_to_string(home.join(".config/hypr/hyprpaper.conf")).ok()?;
    parse_hyprpaper_conf(&conf).map(|p| expand_home(&p, home))
}

/// `hyprctl hyprpaper listactive` lines look like `DP-1 = /path/img.png`.
pub fn parse_hyprpaper_active(out: &str) -> Option<String> {
    out.lines()
        .filter_map(|l| l.split_once(" = ").map(|(_, p)| p.trim().to_string()))
        .find(|p| !p.is_empty())
}

/// hyprpaper.conf: `wallpaper = monitor,path` (classic) or a
/// `wallpaper { path = ... }` block (0.8+).
pub fn parse_hyprpaper_conf(conf: &str) -> Option<String> {
    let mut in_block = false;
    for line in conf.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.starts_with("wallpaper") && line.ends_with('{') {
            in_block = true;
            continue;
        }
        if in_block && line == "}" {
            in_block = false;
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let (key, value) = (key.trim(), value.trim());
        if in_block && key == "path" && !value.is_empty() {
            return Some(value.to_string());
        }
        if !in_block && key == "wallpaper" {
            if let Some((_, path)) = value.split_once(',') {
                if !path.trim().is_empty() {
                    return Some(path.trim().to_string());
                }
            }
        }
    }
    None
}

/// awww (formerly swww): `awww query` reports `... image: /path` per output.
fn awww_wallpaper() -> Option<PathBuf> {
    let out = command_stdout("awww", &["query"]).or_else(|| command_stdout("swww", &["query"]))?;
    parse_awww_query(&out).map(PathBuf::from)
}

pub fn parse_awww_query(out: &str) -> Option<String> {
    out.lines()
        .filter_map(|l| l.split_once("image: ").map(|(_, p)| p.trim().to_string()))
        .find(|p| !p.is_empty())
}

/// swaybg has no IPC; read the image argument of the running process.
fn swaybg_wallpaper() -> Option<PathBuf> {
    for entry in fs::read_dir("/proc").ok()?.flatten() {
        let dir = entry.path();
        if !fs::read_to_string(dir.join("comm")).is_ok_and(|c| c.trim() == "swaybg") {
            continue;
        }
        let Ok(raw) = fs::read(dir.join("cmdline")) else {
            continue;
        };
        let args: Vec<String> = raw
            .split(|b| *b == 0)
            .map(|a| String::from_utf8_lossy(a).into_owned())
            .collect();
        if let Some(p) = parse_swaybg_args(&args) {
            return Some(PathBuf::from(p));
        }
    }
    None
}

pub fn parse_swaybg_args(args: &[String]) -> Option<String> {
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if a == "-i" || a == "--image" {
            return it.next().cloned();
        }
        if let Some(p) = a.strip_prefix("--image=") {
            return Some(p.to_string());
        }
    }
    None
}

/// KDE Plasma: the image plugin's `Image=` in the desktop applets config.
fn kde_wallpaper(home: &Path) -> Option<PathBuf> {
    let conf =
        fs::read_to_string(home.join(".config/plasma-org.kde.plasma.desktop-appletsrc")).ok()?;
    parse_kde_appletsrc(&conf).map(|p| expand_home(&p, home))
}

pub fn parse_kde_appletsrc(conf: &str) -> Option<String> {
    let mut in_image = false;
    for line in conf.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_image = line.ends_with("[Wallpaper][org.kde.image][General]");
            continue;
        }
        if in_image {
            if let Some(v) = line.strip_prefix("Image=") {
                if !v.is_empty() {
                    return Some(v.to_string());
                }
            }
        }
    }
    None
}

/// GNOME: `picture-uri-dark` in dark mode, else `picture-uri`.
fn gnome_wallpaper() -> Option<PathBuf> {
    let dark = command_stdout(
        "gsettings",
        &["get", "org.gnome.desktop.interface", "color-scheme"],
    )
    .map(|s| s.contains("dark"))
    .unwrap_or(false);
    let keys: &[&str] = if dark {
        &["picture-uri-dark", "picture-uri"]
    } else {
        &["picture-uri"]
    };
    let home = PathBuf::from(std::env::var("HOME").unwrap_or_default());
    for key in keys {
        if let Some(out) =
            command_stdout("gsettings", &["get", "org.gnome.desktop.background", key])
        {
            let p = expand_home(&out, &home);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

/// Omarchy keeps the active wallpaper as a symlink in `current/`.
fn omarchy_wallpaper(home: &Path) -> Option<PathBuf> {
    let link = home.join(".local/state/omarchy/current/background");
    let target = fs::read_link(&link).ok()?;
    let path = if target.is_absolute() {
        target
    } else {
        link.parent()?.join(target)
    };
    path.is_file().then_some(path)
}

/// Returns (source_path, content, mtime_secs) for the first readable palette source.
pub fn read_wallpaper_colors_source() -> Option<(String, String, u64)> {
    read_wallpaper_colors_source_for("auto")
}

/// Returns (source_path, content, mtime_secs) for `preferred`, falling back to
/// the first available source when it is missing or `preferred` is "auto"/empty.
pub fn read_wallpaper_colors_source_for(preferred: &str) -> Option<(String, String, u64)> {
    read_source_for_inner(preferred)
}

fn read_source_for_inner(preferred: &str) -> Option<(String, String, u64)> {
    let home_string = std::env::var("HOME").unwrap_or_default();
    let home = Path::new(&home_string);
    read_source_for_home(preferred, home)
}

fn read_source_for_home(preferred: &str, home: &Path) -> Option<(String, String, u64)> {
    let sources = wallpaper_color_sources(home);
    if sources.is_empty() {
        return None;
    }
    let preferred = preferred.trim();
    let want_auto = preferred.is_empty() || preferred == "auto";

    // Order candidates so a named provider is tried first, then every source
    // in preference order as fallbacks.
    let mut candidates: Vec<&WallpaperSourceEntry> = Vec::new();
    if !want_auto {
        if let Some(chosen) = sources.iter().find(|s| s.id == preferred) {
            candidates.push(chosen);
        }
    }
    candidates.extend(sources.iter());

    for entry in candidates {
        if let Some(content) = load_source(entry) {
            return Some((entry.path.clone(), content, entry.mtime));
        }
    }
    None
}

/// JSON array of `{ id, label, path }` for every detected wallpaper palette source.
pub fn wallpaper_color_sources_json() -> String {
    let home_string = std::env::var("HOME").unwrap_or_default();
    let home = Path::new(&home_string);
    let sources = wallpaper_color_sources(home);
    let arr: Vec<serde_json::Value> = sources
        .into_iter()
        .map(|s| serde_json::json!({ "id": s.id, "label": s.label, "path": s.path }))
        .collect();
    serde_json::to_string(&arr).unwrap_or_else(|_| "[]".to_string())
}

/// Neutral palette used when no wallpaper source is available. Without this,
/// QML falls back to its hard-coded beige/brown "wallpaper" swatches.
fn neutral_wallpaper_colors() -> String {
    normalize_wallpaper_colors(
        &serde_json::json!({ "primary": "#9aa0a6", "background": "#141417" }).to_string(),
    )
}

pub fn read_wallpaper_colors() -> String {
    read_wallpaper_colors_for("auto")
}

pub fn read_wallpaper_colors_for(preferred: &str) -> String {
    read_wallpaper_colors_source_for(preferred)
        .map(|(_, content, _)| content)
        .unwrap_or_else(neutral_wallpaper_colors)
}

pub fn detect_device_type() -> &'static str {
    if let Ok(chassis) = fs::read_to_string("/sys/class/dmi/id/chassis_type") {
        match chassis.trim() {
            "8" | "9" | "10" | "11" | "14" | "30" | "31" | "32" => return "laptop",
            _ => {}
        }
    }
    if Path::new("/sys/class/power_supply/BAT0").exists()
        || Path::new("/sys/class/power_supply/BAT1").exists()
    {
        return "laptop";
    }
    "desktop"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn color_conversions_and_contrast() {
        let hex = "#381e72";
        let rgb = parse_hex(hex).expect("parse hex");
        assert_eq!(rgb, (56, 30, 114));
        assert_eq!(to_hex(rgb), hex);

        let white = (255, 255, 255);
        let black = (0, 0, 0);
        assert!((contrast_ratio(white, black) - 21.0).abs() < 0.1);

        let adjusted = ensure_contrast("#606060", "#101010", 4.5, true);
        let adj_rgb = parse_hex(&adjusted).expect("parse adjusted hex");
        assert!(contrast_ratio(adj_rgb, (16, 16, 16)) >= 4.5);
    }

    #[test]
    fn parses_wallpaper_tool_outputs() {
        assert_eq!(
            parse_hyprpaper_active("DP-1 = /w/a.png\neDP-1 = /w/b.png\n").as_deref(),
            Some("/w/a.png")
        );
        assert_eq!(
            parse_hyprpaper_conf("preload = ~/w.jpg\nwallpaper = ,~/w.jpg\n").as_deref(),
            Some("~/w.jpg")
        );
        assert_eq!(
            parse_hyprpaper_conf("wallpaper {\n    monitor = DP-1\n    path = ~/x.png # hi\n}\n")
                .as_deref(),
            Some("~/x.png")
        );
        assert_eq!(
            parse_awww_query("eDP-1: 1920x1080, scale: 1, currently displaying: image: /w/c.jpg\n")
                .as_deref(),
            Some("/w/c.jpg")
        );
        let args: Vec<String> = ["swaybg", "-m", "fill", "-i", "/w/d.png"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        assert_eq!(parse_swaybg_args(&args).as_deref(), Some("/w/d.png"));
        assert_eq!(
            parse_kde_appletsrc(
                "[Containments][1][Wallpaper][org.kde.image][General]\nImage=file:///w/e.png\n"
            )
            .as_deref(),
            Some("file:///w/e.png")
        );
        assert_eq!(
            expand_home("'file:///w/f.png'\n", Path::new("/h")),
            PathBuf::from("/w/f.png")
        );
    }

    #[test]
    fn normalizes_wallpaper_flat_and_pywal() {
        let pywal_input = serde_json::json!({
            "special": { "background": "#1b1923", "foreground": "#f8f8f2" },
            "colors": { "color0": "#1b1923", "color4": "#bd93f9", "color8": "#6272a4" }
        });
        let normalized = normalize_wallpaper_colors(&pywal_input.to_string());
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        assert!(val.get("dark").is_some());
        assert!(val.get("light").is_some());
        assert_eq!(val["dark"]["background"], "#1b1923");
        assert!(val["light"]["surface_container_lowest"] == "#ffffff");
    }

    #[test]
    fn wallpaper_tint_follows_accent_not_near_black_background() {
        let normalized = normalize_wallpaper_colors(
            &serde_json::json!({"primary": "#b96291", "background": "#141311"}).to_string(),
        );
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        let surface = val["dark"]["surface_container"]
            .as_str()
            .expect("dark surface");
        let (h, s, _) = rgb_to_hsl(parse_hex(surface).expect("surface hex"));
        let (primary_h, _, _) = rgb_to_hsl(parse_hex("#b96291").expect("primary hex"));
        let delta = (h - primary_h).abs().min(360.0 - (h - primary_h).abs());
        assert!(
            delta <= 20.0,
            "surface hue {h:.0} should follow accent hue {primary_h:.0}: {surface}"
        );
        assert!(s >= 0.10, "surface should carry accent chroma: {surface}");
    }

    #[test]
    fn containers_stay_readable_in_every_palette() {
        let check = |json: &str| {
            let out: serde_json::Value =
                serde_json::from_str(&normalize_wallpaper_colors(json)).unwrap();
            for mode in ["dark", "light"] {
                let get = |k: &str| parse_hex(out[mode][k].as_str().unwrap()).unwrap();
                for c in [
                    "primary_container",
                    "secondary_container",
                    "tertiary_container",
                ] {
                    let ratio = contrast_ratio(get(c), get("on_surface"));
                    assert!(ratio >= 4.5, "{mode} {c} {ratio} from {json}");
                }
                for c in ["primary_container", "secondary_container"] {
                    let ratio = contrast_ratio(get(c), get(&format!("on_{c}")));
                    assert!(ratio >= 4.4, "{mode} on_{c} {ratio} from {json}");
                }
            }
            out
        };
        // An expressive scheme: pale tertiary container in dark mode.
        let out = check(
            r##"{"background":"#0e0e12","surface_container":"#19191f","primary":"#c5c2ee",
            "primary_container":"#504e74","on_primary_container":"#e4e0ff",
            "secondary_container":"#3b394d","on_secondary_container":"#c0bcd5",
            "tertiary_container":"#fbcffa","on_surface":"#e7e4f0"}"##,
        );
        assert_eq!(out["dark"]["primary_container"], "#504e74");
        assert_ne!(out["dark"]["tertiary_container"], "#fbcffa");

        for hue in (0..360).step_by(15) {
            for l in [0.1, 0.35, 0.5, 0.65, 0.9] {
                for (bg, text) in [("#101014", "#e6e2ea"), ("#fbf8ff", "#1c1b20")] {
                    let c = to_hex(hsl_to_rgb((hue as f32, 0.9, l)));
                    check(&format!(
                        r##"{{"background":"{bg}","primary":"{c}","primary_container":"{c}",
                        "on_primary_container":"{c}","secondary_container":"{c}",
                        "on_secondary_container":"{c}","tertiary_container":"{c}",
                        "on_surface":"{text}"}}"##
                    ));
                }
            }
        }
    }

    #[test]
    fn pywal_picks_representative_accent_not_fixed_color4() {
        let input = serde_json::json!({
            "special": { "background": "#101014", "foreground": "#f2f2f2" },
            "colors": {
                "color4": "#7a5c33",
                "color1": "#6e4a2a",
                "color8": "#3da5ff",
                "color9": "#48b1ff"
            }
        });
        let normalized = normalize_wallpaper_colors(&input.to_string());
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        let primary = val["dark"]["primary"].as_str().expect("dark primary");
        let (h, s, _) = rgb_to_hsl(parse_hex(primary).expect("primary hex"));
        assert!(s >= 0.25, "accent should be vivid: {primary}");
        assert!(
            (190.0..=230.0).contains(&h),
            "accent should follow the vivid blue swatch, got {primary}"
        );
    }

    #[test]
    fn normalizes_caelestia_scheme() {
        let input = r##"{
            "colours": {
                "surfaceContainer": "#202020",
                "surfaceContainerLowest": "#101010",
                "primary": "#aabbcc"
            }
        }"##;
        let normalized =
            normalize_caelestia_scheme(input).expect("Caelestia scheme should be recognized");
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        assert_eq!(val["dark"]["primary"], "#aabbcc");
        assert!(val.get("light").is_some());
    }

    #[test]
    fn reads_kde_globals_accent_palette() {
        let content = "[General]\nAccentColor=65,105,225\n[Colors:Window]\nBackgroundNormal=20,20,20\nForegroundNormal=240,240,240\n";
        let normalized = normalize_kde_globals(content).expect("KDE accent color should load");
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        assert_eq!(val["dark"]["primary"], "#4169e1");
    }

    #[test]
    fn seed_cache_invalidates_on_path_mtime_or_size_change() {
        let cached = Some(("img.jpg".to_string(), 100u64, 500u64, "#123456".to_string()));
        assert!(seed_cache_is_fresh(&cached, "img.jpg", 100, 500));
        assert!(!seed_cache_is_fresh(&cached, "other.jpg", 100, 500));
        assert!(!seed_cache_is_fresh(&cached, "img.jpg", 101, 500));
        assert!(!seed_cache_is_fresh(&cached, "img.jpg", 100, 501));
    }

    #[test]
    fn reads_omarchy_theme_accent() {
        let content = "# Generated by Aether\nmode = \"dark\"\naccent = \"#b96291\"\nbackground = \"#060508\"\nforeground = \"#FDFCEF\"\n";
        let normalized = normalize_omarchy_colors(content).expect("Omarchy accent should load");
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        assert_eq!(val["dark"]["primary"], "#b96291");
        assert_eq!(val["dark"]["background"], "#060508");
    }

    #[test]
    fn discovers_omarchy_wallpaper_sources() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("system clock")
            .as_nanos();
        let home = std::env::temp_dir().join(format!(
            "loaf-theme-omarchy-{}-{unique}",
            std::process::id()
        ));
        let current = home.join(".local/state/omarchy/current");
        let theme = current.join("theme");
        let image = theme.join("backgrounds/1.jpg");
        fs::create_dir_all(image.parent().expect("wallpaper parent")).expect("create directories");
        fs::write(&image, b"wallpaper").expect("write wallpaper");
        fs::write(
            theme.join("colors.toml"),
            "accent = \"#b96291\"\nbackground = \"#060508\"\n",
        )
        .expect("write colors.toml");
        std::os::unix::fs::symlink(&image, current.join("background")).expect("link wallpaper");

        let sources = wallpaper_color_sources(&home);
        assert!(sources.iter().any(|s| s.id == "omarchy-accent"));
        let wallpaper = sources
            .iter()
            .find(|s| s.id == "omarchy-wallpaper")
            .expect("Omarchy wallpaper source");
        assert_eq!(Path::new(&wallpaper.path), image.as_path());

        fs::remove_dir_all(home).expect("remove temporary home");
    }

    #[test]
    fn neutral_fallback_is_not_brown() {
        let normalized = neutral_wallpaper_colors();
        let val: serde_json::Value = serde_json::from_str(&normalized).expect("valid json");
        let primary = val["dark"]["primary"].as_str().expect("primary");
        let (_, s, _) = rgb_to_hsl(parse_hex(primary).expect("primary hex"));
        assert!(s <= 0.15, "fallback should be neutral: {primary}");
    }

    #[test]
    fn discovers_generated_palette_json_and_kde_globals() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("system clock")
            .as_nanos();
        let home = std::env::temp_dir().join(format!(
            "loaf-theme-sources-{}-{unique}",
            std::process::id()
        ));
        fs::create_dir(&home).expect("create temporary home");

        for rel in [
            ".local/state/caelestia/scheme.json",
            ".cache/wallust/colors.json",
            ".cache/hellwal/colors.json",
            ".cache/matugen/colors.json",
        ] {
            let path = home.join(rel);
            fs::create_dir_all(path.parent().expect("palette parent"))
                .expect("create palette directory");
            fs::write(path, r##"{"primary":"#123456"}"##).expect("write palette");
        }
        let kdeglobals = home.join(".config/kdeglobals");
        fs::create_dir_all(kdeglobals.parent().expect("KDE parent")).expect("create KDE directory");
        fs::write(&kdeglobals, "[General]\nAccentColor=65,105,225\n").expect("write KDE globals");

        let sources = wallpaper_color_sources(&home);
        for id in ["caelestia", "wallust", "hellwal", "matugen", "kde"] {
            assert!(
                sources.iter().any(|source| source.id == id),
                "missing source: {id}"
            );
        }

        fs::remove_dir_all(home).expect("remove temporary home");
    }

    #[test]
    fn image_seed_cache_never_blocks_on_a_decode() {
        use std::sync::mpsc;
        use std::time::{Duration, Instant};

        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let slow = std::thread::spawn(move || {
            cached_seed("/loaf/test/slow-image.png", 1, || {
                entered_tx.send(()).expect("signal decode start");
                release_rx.recv().expect("wait for release");
                "#123456".to_string()
            })
        });
        entered_rx
            .recv_timeout(Duration::from_secs(5))
            .expect("slow decode started");

        let t = Instant::now();
        let fast = cached_seed("/loaf/test/fast-image.png", 1, || "#abcdef".to_string());
        let waited = t.elapsed();
        release_tx.send(()).expect("release slow decode");
        assert_eq!(fast.as_deref(), Some("#abcdef"));
        assert_eq!(
            slow.join().expect("slow decode thread").as_deref(),
            Some("#123456")
        );
        assert!(
            waited < Duration::from_millis(500),
            "cache lock blocked a reader for {waited:?}"
        );

        // A cache hit must not decode again.
        assert_eq!(
            cached_seed("/loaf/test/slow-image.png", 1, || "#000000".to_string()).as_deref(),
            Some("#123456")
        );
    }
}
