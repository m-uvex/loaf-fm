//! Light video editing for the video tab: probing, timeline thumbnails and
//! exporting an edited cut (clips in any order, each with its own volume,
//! speed and crop) through ffmpeg. The original file is never changed.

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
    /// Frames per second as ffmpeg writes it, like "30000/1001".
    pub fps: String,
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
    #[serde(default = "one")]
    pub speed: f64,
    /// The part of the picture that is kept: x, y, width, height, as
    /// fractions of the frame.
    #[serde(default)]
    pub crop: Option<[f64; 4]>,
}

impl Clip {
    fn speed(&self) -> f64 {
        if self.speed.is_finite() && self.speed > 0.0 {
            self.speed.clamp(0.1, 10.0)
        } else {
            1.0
        }
    }

    fn crop(&self) -> Option<[f64; 4]> {
        let [x, y, w, h] = self.crop?;
        let (x, y) = (x.clamp(0.0, 0.98), y.clamp(0.0, 0.98));
        let (w, h) = (w.clamp(0.02, 1.0 - x), h.clamp(0.02, 1.0 - y));
        (w < 0.9995 || h < 0.9995).then_some([x, y, w, h])
    }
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
        "format=duration:stream=codec_type,width,height,r_frame_rate:stream_side_data=rotation",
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
                out.fps = s["r_frame_rate"].as_str().unwrap_or("").to_string();
                // Phones store upright videos on their side.
                let turned = s["side_data_list"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .find_map(|d| d["rotation"].as_f64());
                if turned.is_some_and(|r| (r.abs() % 180.0 - 90.0).abs() < 1.0) {
                    std::mem::swap(&mut out.width, &mut out.height);
                }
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

/// What `filter_graph` needs to know about the source.
#[derive(Default, Clone)]
pub struct Source {
    pub video: bool,
    pub audio: bool,
    pub width: u32,
    pub height: u32,
    pub fps: String,
}

/// The ffmpeg filter graph that cuts, crops, speeds up, reorders and joins
/// the clips.
pub fn filter_graph(clips: &[Clip], src: &Source) -> String {
    let (has_video, has_audio) = (src.video, src.audio);
    let mut parts = Vec::new();
    let mut joins = String::new();
    // Joined clips must be the same size. When all are cropped the same way
    // the video takes that shape, otherwise they fit into the full frame.
    let cropped = clips.iter().any(|c| c.crop().is_some());
    let alike = clips.windows(2).all(|p| p[0].crop() == p[1].crop());
    let even = |v: u32| (v / 2).max(1) * 2;
    let (fw, fh) = (even(src.width), even(src.height));
    let retimed = clips.iter().any(|c| c.speed() != 1.0);
    for (i, c) in clips.iter().enumerate() {
        let (s, e) = (c.start / 1000.0, c.end / 1000.0);
        let speed = c.speed();
        if has_video {
            let pts = if speed == 1.0 {
                "PTS-STARTPTS".to_string()
            } else {
                format!("(PTS-STARTPTS)/{speed:.4}")
            };
            let mut f = format!("[0:v]trim=start={s:.3}:end={e:.3},setpts={pts}");
            // Faster clips would carry extra frames, slower ones too few.
            if retimed && src.fps.contains('/') && !src.fps.starts_with('0') {
                f.push_str(&format!(",fps={}", src.fps));
            }
            if let Some([x, y, w, h]) = c.crop() {
                f.push_str(&format!(
                    ",crop=w=max(2\\,trunc(iw*{w:.5}/2)*2):h=max(2\\,trunc(ih*{h:.5}/2)*2):x=iw*{x:.5}:y=ih*{y:.5}"
                ));
            }
            if cropped && !alike && src.width > 0 {
                f.push_str(&format!(
                    ",scale={fw}:{fh}:force_original_aspect_ratio=decrease:force_divisible_by=2,pad={fw}:{fh}:(ow-iw)/2:(oh-ih)/2"
                ));
            }
            if cropped {
                f.push_str(",setsar=1");
            }
            parts.push(format!("{f}[v{i}]"));
            joins.push_str(&format!("[v{i}]"));
        }
        if has_audio {
            let mut f = format!("[0:a]atrim=start={s:.3}:end={e:.3},asetpts=PTS-STARTPTS");
            // One atempo goes down to half speed; slower ones are chained.
            let mut left = speed;
            while left < 0.5 {
                f.push_str(",atempo=0.5");
                left /= 0.5;
            }
            if (left - 1.0).abs() > 1e-6 {
                f.push_str(&format!(",atempo={left:.4}"));
            }
            parts.push(format!("{f},volume={:.3}[a{i}]", c.volume.clamp(0.0, 4.0)));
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

/// Length of the edited video.
pub fn total_ms(clips: &[Clip]) -> f64 {
    clips
        .iter()
        .map(|c| (c.end - c.start).max(0.0) / c.speed())
        .sum()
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
        .arg(filter_graph(
            &clips,
            &Source {
                video,
                audio: info.has_audio,
                width: info.width,
                height: info.height,
                fps: info.fps.clone(),
            },
        ));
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
        let clips = vec![clip(5000.0, 8000.0, 0.5), clip(0.0, 2000.0, 1.0)];
        let source = |video, audio| Source {
            video,
            audio,
            width: 640,
            height: 360,
            fps: "30/1".into(),
        };
        let g = filter_graph(&clips, &source(true, true));
        assert!(g.contains("[0:v]trim=start=5.000:end=8.000,setpts=PTS-STARTPTS[v0]"));
        assert!(g.contains("volume=0.500[a0]"));
        assert!(g.ends_with("[v0][a0][v1][a1]concat=n=2:v=1:a=1[v][a]"));
        let silent = filter_graph(&clips, &source(true, false));
        assert!(!silent.contains("atrim"));
        assert!(silent.ends_with("[v0][v1]concat=n=2:v=1:a=0[v]"));
        let sound = filter_graph(&clips, &source(false, true));
        assert!(!sound.contains("[0:v]"));
        assert!(sound.ends_with("[a0][a1]concat=n=2:v=0:a=1[a]"));
        assert_eq!(total_ms(&clips), 5000.0);

        let mut changed = clips.clone();
        changed[0].speed = 0.25;
        changed[1].crop = Some([0.25, 0.0, 0.5, 1.0]);
        let g = filter_graph(&changed, &source(true, true));
        assert!(g.contains("setpts=(PTS-STARTPTS)/0.2500,fps=30/1"), "{g}");
        assert!(g.contains("atempo=0.5,atempo=0.5000,volume=0.500"), "{g}");
        assert!(g.contains("x=iw*0.25000:y=ih*0.00000,scale=640:360"), "{g}");
        assert_eq!(total_ms(&changed), 14000.0);
        // Everything cropped alike: the video itself gets that shape.
        changed[0].crop = changed[1].crop;
        assert!(!filter_graph(&changed, &source(true, true)).contains("pad="));
    }

    fn clip(start: f64, end: f64, volume: f64) -> Clip {
        Clip {
            start,
            end,
            volume,
            speed: 1.0,
            crop: None,
        }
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
        let mut clips = vec![clip(2000.0, 3000.0, 0.2), clip(0.0, 1000.0, 1.0)];
        export(&src, &clips, &dest, &|_| {}, &|| false).unwrap();
        let out = probe(&dest);
        assert!((out.duration_ms - 2000.0).abs() < 300.0, "{out:?}");
        clips[0].speed = 2.0;
        clips[1].speed = 0.25;
        clips[0].crop = Some([0.0, 0.0, 0.5, 1.0]);
        export(&src, &clips, &dest, &|_| {}, &|| false).unwrap();
        let out = probe(&dest);
        assert!((out.duration_ms - 4500.0).abs() < 400.0, "{out:?}");
        assert_eq!((out.width, out.height), (160, 120));
        clips[1].crop = clips[0].crop;
        export(&src, &clips, &dest, &|_| {}, &|| false).unwrap();
        let out = probe(&dest);
        assert_eq!((out.width, out.height), (80, 120));
        assert_eq!(export_name(&src).file_name().unwrap(), "in (edited).mp4");
        let _ = fs::remove_dir_all(&base);
    }
}
