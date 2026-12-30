//! Client for the short share links at loaf.muvex.dev, a small Cloudflare
//! Worker (`cloudflare/share-links`) that redirects a code to the tunnel URL.
//! Every failure is silent: the tunnel URL works without it.

use crate::util;
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const SERVICE: &str = "https://loaf.muvex.dev/share";
/// A link is left to lapse this long after Loaf dies without deleting it, so it
/// survives a suspended laptop but not forever.
const MAX_TTL: u64 = 48 * 3600;
const MIN_TTL: u64 = 60;
const RENEW_EVERY: Duration = Duration::from_secs(3600);

#[derive(Clone)]
pub struct Registration {
    pub url: String,
    code: String,
    token: String,
}

/// Seconds to ask for, given when the share expires (0 for never).
fn ttl_for(expires_at: u64, now: u64) -> u64 {
    if expires_at == 0 {
        return MAX_TTL;
    }
    expires_at.saturating_sub(now).clamp(MIN_TTL, MAX_TTL)
}

fn ttl_now(expires_at: u64) -> u64 {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    ttl_for(expires_at, now)
}

fn quoted(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}

/// Options for `curl -K -`. The target and token are secrets, so they go
/// through stdin and never show in the process list.
fn curl_config(method: &str, url: &str, token: Option<&str>, body: Option<&str>) -> String {
    let mut config = format!("request = {}\nurl = {}\n", quoted(method), quoted(url));
    if let Some(token) = token {
        config.push_str(&format!(
            "header = {}\n",
            quoted(&format!("Authorization: Bearer {token}"))
        ));
    }
    if let Some(body) = body {
        config.push_str("header = \"Content-Type: application/json\"\n");
        config.push_str(&format!("data = {}\n", quoted(body)));
    }
    config
}

/// Response body and status code.
fn call(method: &str, url: &str, token: Option<&str>, body: Option<&str>) -> Option<(String, u16)> {
    let mut cmd = Command::new(util::which("curl")?);
    cmd.args([
        "-s",
        "--connect-timeout",
        "3",
        "--max-time",
        "6",
        "-w",
        "\n%{http_code}",
        "-K",
        "-",
    ]);
    let config = curl_config(method, url, token, body);
    let (ok, out, _) = util::run_capture(cmd, Some(config.as_bytes()));
    let (body, status) = out.rsplit_once('\n')?;
    ok.then(|| status.trim().parse().ok().map(|s| (body.to_string(), s)))?
}

fn parse_registration(body: &str) -> Option<Registration> {
    let v: serde_json::Value = serde_json::from_str(body).ok()?;
    let field = |k: &str| {
        let s = v.get(k)?.as_str()?;
        (!s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric())).then(|| s.to_string())
    };
    let code = field("code")?;
    Some(Registration {
        url: format!("{SERVICE}/{code}"),
        token: field("token")?,
        code,
    })
}

/// Returns None when the service is unreachable or not deployed.
pub fn register(target: &str, expires_at: u64) -> Option<Registration> {
    // Until the Worker is deployed this path is some other web server, which
    // must not be handed the share address.
    let (_, status) = call("GET", &format!("{SERVICE}/api/health"), None, None)?;
    if status != 204 {
        return None;
    }
    let body = serde_json::json!({ "target": target, "ttl": ttl_now(expires_at) }).to_string();
    let (reply, status) = call("POST", &format!("{SERVICE}/api/links"), None, Some(&body))?;
    (status == 201).then(|| parse_registration(&reply))?
}

impl Registration {
    fn api(&self) -> String {
        format!("{SERVICE}/api/links/{}", self.code)
    }

    /// Points the short link at a replacement tunnel without changing its URL.
    pub fn retarget(&self, target: &str, expires_at: u64) {
        let link = self.clone();
        let target = target.to_string();
        thread::spawn(move || {
            let body =
                serde_json::json!({ "target": target, "ttl": ttl_now(expires_at) }).to_string();
            call("PUT", &link.api(), Some(&link.token), Some(&body));
        });
    }

    /// Extends links that outlive one TTL until the share stops.
    pub fn keep_alive(&self, expires_at: u64, stop: Arc<AtomicBool>) {
        if expires_at != 0 && ttl_now(expires_at) < MAX_TTL {
            return;
        }
        let link = self.clone();
        thread::spawn(move || loop {
            thread::sleep(RENEW_EVERY);
            if stop.load(Ordering::SeqCst) {
                return;
            }
            let body = serde_json::json!({ "ttl": ttl_now(expires_at) }).to_string();
            call("PUT", &link.api(), Some(&link.token), Some(&body));
        });
    }

    /// Deletes the link without holding up the caller.
    pub fn delete(self) {
        thread::spawn(move || {
            call("DELETE", &self.api(), Some(&self.token), None);
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ttl_follows_the_share_within_bounds() {
        assert_eq!(ttl_for(0, 1000), MAX_TTL);
        assert_eq!(ttl_for(1000 + 3600, 1000), 3600);
        assert_eq!(ttl_for(1010, 1000), MIN_TTL);
        assert_eq!(ttl_for(1000 + 90 * 24 * 3600, 1000), MAX_TTL);
    }

    #[test]
    fn curl_config_escapes_the_body() {
        let c = curl_config("PUT", "https://x/y", Some("t"), Some(r#"{"a":"b\c"}"#));
        assert!(c.contains(r#"data = "{\"a\":\"b\\c\"}""#));
        assert!(c.contains("header = \"Authorization: Bearer t\"\n"));
    }

    #[test]
    fn registration_rejects_codes_that_could_change_the_url() {
        let ok = parse_registration(r#"{"code":"abc23","token":"ff00"}"#).unwrap();
        assert_eq!(ok.url, "https://loaf.muvex.dev/share/abc23");
        assert!(parse_registration(r#"{"code":"../x","token":"ff"}"#).is_none());
        assert!(parse_registration(r#"{"code":"abc"}"#).is_none());
        assert!(parse_registration("<html>").is_none());
    }
}
