//! Animations and transitions of a presentation, reduced to what the slide
//! show plays. Effects it doesn't know become a fade.

use serde::Serialize;

use super::xml::Node;

/// One animation on a slide, in the order they play.
#[derive(Serialize, Default, Debug, Clone, PartialEq)]
pub struct Effect {
    /// Id of the shape it changes.
    pub shape: i64,
    /// "in" | "out" | "stress" | "move"
    pub class: &'static str,
    /// in and out: "appear" | "fly" | "fade" | "wipe" | "zoom" | "spin" |
    /// "float" | "bounce". stress: "grow" | "spin" | "pulse".
    pub kind: &'static str,
    /// Where it comes from: top 1, right 2, bottom 4, left 8, added up.
    pub from: u8,
    /// "click" | "with" | "after" the one before it.
    pub start: &'static str,
    pub delay: f64,
    pub dur: f64,
    /// First and last paragraph, when it is for some of the text only.
    pub lines: Option<[i64; 2]>,
    /// How much it grows (1 is not at all) or turns, in degrees.
    pub by: f64,
    /// Where a move ends, in slide widths and heights.
    pub to: [f64; 2],
    /// Goes back to how it was.
    pub back: bool,
}

/// How a slide comes in.
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Transition {
    /// "none" | "fade" | "push" | "wipe" | "cover" | "pull" | "zoom"
    pub kind: &'static str,
    /// Way it moves: "l" | "r" | "u" | "d"
    pub dir: String,
    pub dur: f64,
    /// Milliseconds until the next slide comes by itself, or -1.
    pub after: f64,
}

impl Default for Transition {
    fn default() -> Self {
        Transition {
            kind: "none",
            dir: "l".into(),
            dur: 0.0,
            after: -1.0,
        }
    }
}

pub fn transition(slide: &Node) -> Transition {
    // Newer ones come with a stand-in for older programs.
    let node = slide.kid("transition").or_else(|| {
        slide.all("AlternateContent").find_map(|a| {
            a.all("Choice")
                .chain(a.all("Fallback"))
                .find_map(|c| c.kid("transition"))
        })
    });
    let mut out = Transition::default();
    let Some(n) = node else { return out };
    if let Some(ms) = n.num("advTm") {
        out.after = ms.clamp(0.0, 3_600_000.0);
    }
    let Some(way) = n
        .kids
        .iter()
        .find(|k| !matches!(k.tag(), "" | "sndAc" | "extLst"))
    else {
        return out;
    };
    out.kind = match way.tag() {
        "cut" => "none",
        "push" | "pan" | "ferris" | "conveyor" | "gallery" => "push",
        "wipe" | "split" | "blinds" | "comb" | "strips" => "wipe",
        "cover" => "cover",
        "pull" | "reveal" => "pull",
        "zoom" | "warp" | "flythrough" | "newsflash" | "circle" | "box" => "zoom",
        _ => "fade",
    };
    if let Some(d) = way.attr("dir").and_then(|d| d.get(..1)) {
        if matches!(d, "l" | "r" | "u" | "d") {
            out.dir = d.into();
        }
    }
    out.dur = n
        .num("dur")
        .unwrap_or(match n.attr("spd") {
            Some("slow") => 900.0,
            Some("med") => 650.0,
            _ => 450.0,
        })
        .clamp(100.0, 5000.0);
    out
}

pub fn effects(slide: &Node) -> Vec<Effect> {
    let mut out = Vec::new();
    if let Some(main) = slide.kid("timing").and_then(main_sequence) {
        collect(main, &mut out);
    }
    out
}

/// The animations that play in order; ones waiting for a click on a certain
/// shape are left out.
fn main_sequence(n: &Node) -> Option<&Node> {
    n.kids.iter().find_map(|k| {
        if k.tag() == "cTn" && k.attr("nodeType") == Some("mainSeq") {
            Some(k)
        } else {
            main_sequence(k)
        }
    })
}

fn collect(n: &Node, out: &mut Vec<Effect>) {
    for k in &n.kids {
        if k.tag() == "cTn" && k.attr("presetClass").is_some() {
            out.extend(effect(k));
        } else {
            collect(k, out);
        }
    }
}

fn effect(n: &Node) -> Option<Effect> {
    let id = n.num("presetID").unwrap_or(0.0) as i64;
    let target = n.find("spTgt")?;
    let mut e = Effect {
        shape: target.num("spid")? as i64,
        start: match n.attr("nodeType") {
            Some("clickEffect") => "click",
            Some("afterEffect") => "after",
            _ => "with",
        },
        delay: n
            .at(&["stCondLst", "cond"])
            .and_then(|c| c.num("delay"))
            .unwrap_or(0.0)
            .clamp(0.0, 60_000.0),
        dur: longest(n).clamp(1.0, 60_000.0),
        lines: target
            .at(&["txEl", "pRg"])
            .and_then(|r| Some([r.num("st")? as i64, r.num("end")? as i64])),
        from: (n.num("presetSubtype").unwrap_or(0.0) as i64 & 15) as u8,
        by: 1.0,
        back: n.attr("autoRev") == Some("1"),
        ..Default::default()
    };
    match n.attr("presetClass")? {
        c @ ("entr" | "exit") => {
            e.class = if c == "entr" { "in" } else { "out" };
            e.kind = match id {
                1 => "appear",
                2 | 7 | 12 => "fly",
                22 => "wipe",
                23 | 50 | 53 => "zoom",
                15 | 19 | 31 | 35 | 45 | 49 => "spin",
                30 | 37 | 42 | 47 => "float",
                26 => "bounce",
                _ => "fade",
            };
            // These have their direction in the effect, not in its subtype.
            if e.kind == "float" {
                e.from = if id == 47 { 1 } else { 4 };
            }
        }
        "emph" => {
            e.class = "stress";
            let big = n.find("animScale").and_then(|s| s.kid("by"));
            let turn = n.find("animRot").and_then(|r| r.num("by"));
            (e.kind, e.by) = match (big.and_then(|b| b.num("x")), turn) {
                (Some(x), _) => ("grow", (x / 100_000.0).clamp(0.05, 10.0)),
                (None, Some(t)) => ("spin", t / 60_000.0),
                _ => ("pulse", 1.0),
            };
        }
        "path" => {
            e.class = "move";
            e.to = path_end(n.find("animMotion")?.attr("path")?)?;
        }
        _ => return None,
    }
    Some(e)
}

/// The effect's length: that of its longest part.
fn longest(n: &Node) -> f64 {
    n.kids
        .iter()
        .map(|k| {
            let own = if k.tag() == "cTn" {
                k.num("dur").unwrap_or(0.0)
            } else {
                0.0
            };
            own.max(longest(k))
        })
        .fold(0.0, f64::max)
}

/// Last point of a motion path such as "M 0 0 L 0.25 -0.1 E".
fn path_end(path: &str) -> Option<[f64; 2]> {
    let nums: Vec<f64> = path
        .split(|c: char| c.is_whitespace() || c == ',')
        .filter_map(|w| {
            w.trim_matches(|c: char| c.is_ascii_alphabetic())
                .parse()
                .ok()
        })
        .collect();
    match nums[..] {
        [.., x, y] => Some([x, y]),
        _ => None,
    }
}
