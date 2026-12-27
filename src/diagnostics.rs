//! Runtime details for the Dev Options tab: the paths Loaf uses on disk and
//! the environment variables that change how it starts.

use serde_json::{Map, Value};

/// Variables that shape Qt and Loaf's startup, besides every `LOAF_*` one.
const TRACKED_ENV: &[&str] = &[
    "QT_QPA_PLATFORM",
    "QT_QUICK_BACKEND",
    "QSG_RHI_BACKEND",
    "QT_SCALE_FACTOR",
    "XDG_SESSION_TYPE",
    "XDG_CURRENT_DESKTOP",
    "XDG_SESSION_DESKTOP",
    "DESKTOP_SESSION",
    "WAYLAND_DISPLAY",
    "DISPLAY",
    "LANG",
    "LC_ALL",
    "LANGUAGE",
];

fn state_home() -> std::path::PathBuf {
    match std::env::var("XDG_STATE_HOME") {
        Ok(x) if !x.is_empty() => std::path::PathBuf::from(x),
        _ => crate::util::home().join(".local/state"),
    }
}

fn env_map(vars: &[(String, String)]) -> Map<String, Value> {
    let mut keys: Vec<&str> = Vec::new();
    for (key, value) in vars {
        if value.is_empty() {
            continue;
        }
        if (key.starts_with("LOAF_") || TRACKED_ENV.contains(&key.as_str()))
            && !keys.contains(&key.as_str())
        {
            keys.push(key.as_str());
        }
    }
    keys.sort_unstable();
    let mut out = Map::new();
    for key in keys {
        if let Some((_, value)) = vars.iter().find(|(k, _)| k == key) {
            out.insert(key.to_string(), Value::String(value.clone()));
        }
    }
    out
}

pub fn diagnostics_json() -> String {
    let vars: Vec<(String, String)> = std::env::vars().collect();
    diagnostics_json_from(&vars)
}

pub fn diagnostics_json_from(vars: &[(String, String)]) -> String {
    let config = crate::util::config_home().join("loaf");
    let data = crate::util::data_home().join("loaf");
    let cache = crate::util::cache_home().join("loaf");
    let state = state_home().join("loaf");
    let doc = serde_json::json!({
        "env": Value::Object(env_map(vars)),
        "config_dir": config.to_string_lossy(),
        "data_dir": data.to_string_lossy(),
        "cache_dir": cache.to_string_lossy(),
        "state_dir": state.to_string_lossy(),
    });
    doc.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_only_loaf_and_tracked_variables() {
        let vars = vec![
            ("LOAF_VERBOSE".to_string(), "1".to_string()),
            ("QT_QPA_PLATFORM".to_string(), "wayland".to_string()),
            ("SECRET_TOKEN".to_string(), "nope".to_string()),
            ("WAYLAND_DISPLAY".to_string(), "".to_string()),
        ];
        let doc: Value = serde_json::from_str(&diagnostics_json_from(&vars)).unwrap();
        let env = doc["env"].as_object().unwrap();
        assert_eq!(env.get("LOAF_VERBOSE").and_then(|v| v.as_str()), Some("1"));
        assert_eq!(
            env.get("QT_QPA_PLATFORM").and_then(|v| v.as_str()),
            Some("wayland")
        );
        assert!(!env.contains_key("SECRET_TOKEN"));
        assert!(!env.contains_key("WAYLAND_DISPLAY"));
        assert!(doc["config_dir"]
            .as_str()
            .is_some_and(|p| p.ends_with("/loaf")));
        assert!(doc["state_dir"]
            .as_str()
            .is_some_and(|p| p.ends_with("/loaf")));
    }
}
