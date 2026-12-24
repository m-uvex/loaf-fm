//! Light video editing for the video tab: probing, timeline thumbnails and
//! exporting an edited cut (clips in any order, each with its own volume)
//! through ffmpeg. The original file is never changed.

use serde::{Deserialize, Serialize};
use std::fs;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::util;

#[derive(Serialize, Default, Debug)]
pub struct Probe {
    pub ok: bool,
    pub error: String,
    pub duration_ms: f64,
    pub has_audio: bool,
    pub width: u32,
    pub height: u32,
    /// ffmpeg is there, so the edit can be exported.
    pub can_export: bool,
}

/// One piece of the source on the timeline, in source milliseconds.
#[derive(Deserialize, Serialize, Debug, Clone, PartialEq)]
pub struct Clip {
    pub start: f64,
    pub end: f64,
    #[serde(default = "one")]
    pub volume: f64,
}

fn one() -> f64 {
    1.0
}

pub fn probe(path: &Path) -> Probe {
    let mut out = Probe {
        can_export: util::which("ffmpeg").is_some(),
        ..Default::default()
    };
    let Some(ffprobe) = util::which("ffprobe") else {
        out.error = "Install ffmpeg to edit videos.".into();
        return out;
    };
    let mut cmd = Command::new(ffprobe);
    cmd.args([
        "-v",
        "error",
        "-show_entries",
        "format=duration:stream=codec_type,width,height",
        "-of",
        "json",
    ])
    .arg(path);
    let (ok, stdout, err) = util::run_capture(cmd, None);
    if !ok {
        out.error = err.lines().last().unwrap_or("ffprobe failed").to_string();
        return out;
    }
    let v: serde_json::Value = serde_json::from_str(&stdout).unwrap_or_default();
    out.duration_ms = v["format"]["duration"]
        .as_str()
        .and_then(|d| d.parse::<f64>().ok())
        .unwrap_or(0.0)
        * 1000.0;
    for s in v["streams"].as_array().cloned().unwrap_or_default() {
        match s["codec_type"].as_str() {
            Some("audio") => out.has_audio = true,
            Some("video") if out.width == 0 => {
                out.width = s["width"].as_u64().unwrap_or(0) as u32;
                out.height = s["height"].as_u64().unwrap_or(0) as u32;
            }
            _ => {}
        }
    }
    out.ok = out.duration_ms > 0.0;
    if !out.ok {
        out.error = "Couldn't read the video's length.".into();
    }
    out
}

fn thumbs_dir(path: &Path) -> PathBuf {
    let mtime = fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0);
    util::cache_home()
        .join("loaf")
        .join("video-strip")
        .join(format!(
            "{}-{}",
            crate::pane::hex_path(&path.to_string_lossy()),
            mtime
        ))
}

/// Starts making `count` evenly spaced frames (0.jpg, 1.jpg, ...) in the
/// background and returns their folder. Frames already made are kept.
pub fn thumbs(path: &Path, count: u32, duration_ms: f64) -> PathBuf {
    let dir = thumbs_dir(path);
    let _ = fs::create_dir_all(&dir);
    let Some(ffmpeg) = util::which("ffmpeg") else {
        return dir;
    };
    let src = path.to_path_buf();
    let out = dir.clone();
    std::thread::spawn(move || {
        for i in 0..count {
            let target = out.join(format!("{i}.jpg"));
            if target.exists() {
                continue;
            }
            let at = duration_ms * (i as f64 + 0.5) / count as f64 / 1000.0;
            let tmp = out.join(format!("{i}.part.jpg"));
            let mut cmd = Command::new(&ffmpeg);
            cmd.args(["-v", "error", "-y", "-ss"])
                .arg(format!("{at:.3}"))
                .arg("-i")
                .arg(&src)
                .args(["-frames:v", "1", "-vf", "scale=-2:96", "-q:v", "6"])
                .arg(&tmp)
                .stdin(Stdio::null());
            if util::run_capture(cmd, None).0 {
                let _ = fs::rename(&tmp, &target);
            }
        }
    });
    dir
}

/// Container for an edited copy: videos become MP4, audio keeps its format
/// when ffmpeg can write it.
pub fn export_ext(src: &Path) -> &'static str {
    let ext = src
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if !crate::listing::is_audio_ext(&ext) {
        return "mp4";
    }
    match ext.as_str() {
        "flac" => "flac",
        "wav" => "wav",
        "ogg" => "ogg",
        "opus" => "opus",
        "m4a" | "aac" | "m4b" => "m4a",
        _ => "mp3",
    }
}

pub fn export_name(src: &Path) -> PathBuf {
    crate::editor::edited_name(src, export_ext(src))
}

fn audio_codec(ext: &str) -> &'static [&'static str] {
    match ext {
        "flac" => &["-c:a", "flac"],
        "wav" => &["-c:a", "pcm_s16le"],
        "ogg" => &["-c:a", "libvorbis", "-q:a", "6"],
        "opus" => &["-c:a", "libopus", "-b:a", "160k"],
        "mp3" => &["-c:a", "libmp3lame", "-q:a", "2"],
        _ => &["-c:a", "aac", "-b:a", "192k"],
    }
}

/// Starts drawing the whole file's waveform in the background and returns
/// where the picture will be. `color` is "rrggbb".
pub fn waveform(path: &Path, color: &str) -> PathBuf {
    let dir = thumbs_dir(path);
    let color: String = color
        .chars()
        .filter(char::is_ascii_hexdigit)
        .take(6)
        .collect();
    let target = dir.join(format!("wave-{color}.png"));
    if target.exists() || fs::create_dir_all(&dir).is_err() {
        return target;
    }
    if let Some(ffmpeg) = util::which("ffmpeg") {
        let (src, out) = (path.to_path_buf(), target.clone());
        std::thread::spawn(move || {
            let tmp = out.with_extension("part.png");
            let mut cmd = Command::new(ffmpeg);
            cmd.args(["-v", "error", "-y", "-i"])
                .arg(&src)
                .arg("-filter_complex")
                .arg(format!(
                    "[0:a]aformat=channel_layouts=mono,showwavespic=s=4000x160:scale=sqrt:colors=0x{color}"
                ))
                .args(["-frames:v", "1"])
                .arg(&tmp)
                .stdin(Stdio::null());
            if util::run_capture(cmd, None).0 {
                let _ = fs::rename(&tmp, &out);
            }
        });
    }
    target
}

/// The ffmpeg filter graph that cuts, reorders and joins the clips.
pub fn filter_graph(clips: &[Clip], has_video: bool, has_audio: bool) -> String {
    let mut parts = Vec::new();
    let mut joins = String::new();
    for (i, c) in clips.iter().enumerate() {
        let (s, e) = (c.start / 1000.0, c.end / 1000.0);
        if has_video {
            parts.push(format!(
                "[0:v]trim=start={s:.3}:end={e:.3},setpts=PTS-STARTPTS[v{i}]"
            ));
            joins.push_str(&format!("[v{i}]"));
        }
        if has_audio {
            parts.push(format!(
                "[0:a]atrim=start={s:.3}:end={e:.3},asetpts=PTS-STARTPTS,volume={:.3}[a{i}]",
                c.volume.clamp(0.0, 4.0)
            ));
            joins.push_str(&format!("[a{i}]"));
        }
    }
    let (video, audio) = (has_video as u8, has_audio as u8);
    let outs = match (has_video, has_audio) {
        (true, true) => "[v][a]",
        (false, _) => "[a]",
        _ => "[v]",
    };
    parts.push(format!(
        "{joins}concat=n={}:v={video}:a={audio}{outs}",
        clips.len()
    ));
    parts.join(";")
}

pub fn total_ms(clips: &[Clip]) -> f64 {
    clips.iter().map(|c| (c.end - c.start).max(0.0)).sum()
}

/// Runs the export. `progress(done_ms)` is called as ffmpeg goes;
/// `cancelled()` stops it and removes the half-written file.
pub fn export(
    src: &Path,
    clips: &[Clip],
    dest: &Path,
    progress: &dyn Fn(f64),
    cancelled: &dyn Fn() -> bool,
) -> Result<(), String> {
    let clips: Vec<Clip> = clips.iter().filter(|c| c.end > c.start).cloned().collect();
    if clips.is_empty() {
        return Err("The timeline is empty.".into());
    }
    let ffmpeg = util::which("ffmpeg").ok_or("Install ffmpeg to export videos.")?;
    let info = probe(src);
    let ext = export_ext(src);
    let video = ext == "mp4";
    let mut cmd = Command::new(ffmpeg);
    cmd.args(["-v", "error", "-y", "-nostats", "-progress", "pipe:1", "-i"])
        .arg(src)
        .arg("-filter_complex")
        .arg(filter_graph(&clips, video, info.has_audio));
    if info.has_audio {
        cmd.args(["-map", "[a]"]).args(audio_codec(ext));
    }
    if video {
        cmd.args(["-map", "[v]"]).args([
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-crf",
            "20",
            "-pix_fmt",
            "yuv420p",
            "-movflags",
            "+faststart",
        ]);
    } else {
        cmd.args(["-map_metadata", "0"]);
    }
    cmd.arg(dest)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    let stdout = child.stdout.take().ok_or("no ffmpeg output")?;
    let stderr = child.stderr.take();
    let err_thread = std::thread::spawn(move || {
        let mut s = String::new();
        if let Some(mut e) = stderr {
            let _ = std::io::Read::read_to_string(&mut e, &mut s);
        }
        s
    });
    for line in BufReader::new(stdout).lines().map_while(Result::ok) {
        if cancelled() {
            let _ = child.kill();
            break;
        }
        if let Some(us) = line.strip_prefix("out_time_us=") {
            if let Ok(v) = us.trim().parse::<f64>() {
                progress(v / 1000.0);
            }
        }
    }
    let status = child.wait().map_err(|e| e.to_string())?;
    let err = err_thread.join().unwrap_or_default();
    if cancelled() {
        let _ = fs::remove_file(dest);
        return Err("Export cancelled.".into());
    }
    if !status.success() {
        let _ = fs::remove_file(dest);
        return Err(err
            .lines()
            .rfind(|l| !l.trim().is_empty())
            .unwrap_or("ffmpeg failed")
            .to_string());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_filter_graph() {
        let clips = vec![
            Clip {
                start: 5000.0,
                end: 8000.0,
                volume: 0.5,
            },
            Clip {
                start: 0.0,
                end: 2000.0,
                volume: 1.0,
            },
        ];
        let g = filter_graph(&clips, true, true);
        assert!(g.contains("[0:v]trim=start=5.000:end=8.000,setpts=PTS-STARTPTS[v0]"));
        assert!(g.contains("volume=0.500[a0]"));
        assert!(g.ends_with("[v0][a0][v1][a1]concat=n=2:v=1:a=1[v][a]"));
        let silent = filter_graph(&clips, true, false);
        assert!(!silent.contains("atrim"));
        assert!(silent.ends_with("[v0][v1]concat=n=2:v=1:a=0[v]"));
        let sound = filter_graph(&clips, false, true);
        assert!(!sound.contains("[0:v]"));
        assert!(sound.ends_with("[a0][a1]concat=n=2:v=0:a=1[a]"));
        assert_eq!(total_ms(&clips), 5000.0);
    }

    #[test]
    fn exports_a_cut() {
        let Some(ffmpeg) = util::which("ffmpeg") else {
            return;
        };
        let base = std::env::temp_dir().join(format!("loaf-video-test-{}", std::process::id()));
        fs::create_dir_all(&base).unwrap();
        let src = base.join("in.mp4");
        let mut make = Command::new(ffmpeg);
        make.args([
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc=duration=4:size=160x120:rate=10",
            "-f",
            "lavfi",
            "-i",
            "sine=duration=4",
            "-shortest",
            "-c:v",
            "libx264",
            "-c:a",
            "aac",
        ])
        .arg(&src);
        if !util::run_capture(make, None).0 {
            let _ = fs::remove_dir_all(&base);
            return;
        }
        let p = probe(&src);
        assert!(p.ok && p.has_audio, "{p:?}");
        let dest = base.join("out.mp4");
        let clips = vec![
            Clip {
                start: 2000.0,
                end: 3000.0,
                volume: 0.2,
            },
            Clip {
                start: 0.0,
                end: 1000.0,
                volume: 1.0,
            },
        ];
        export(&src, &clips, &dest, &|_| {}, &|| false).unwrap();
        let out = probe(&dest);
        assert!((out.duration_ms - 2000.0).abs() < 300.0, "{out:?}");
        assert_eq!(export_name(&src).file_name().unwrap(), "in (edited).mp4");
        let _ = fs::remove_dir_all(&base);
    }
}
