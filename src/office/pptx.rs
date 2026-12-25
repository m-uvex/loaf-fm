//! PowerPoint presentations: every slide as a list of placed items.

use serde::Serialize;
use std::collections::HashMap;

use super::html::{self, Look, Para};
use super::motion::{self, Effect, Transition};
use super::xml::Node;
use super::{Office, Package, Rel};

#[derive(Serialize, Default, Debug)]
pub struct Slide {
    pub back: String,
    /// Second colour of a gradient background.
    pub back2: String,
    pub picture: String,
    pub items: Vec<Item>,
    pub transition: Transition,
    pub effects: Vec<Effect>,
}

/// One thing on a slide, in pixels from the slide's top left.
#[derive(Serialize, Default, Debug, Clone)]
pub struct Item {
    /// Its shape and the groups around it, which animations refer to.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub ids: Vec<i64>,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub rot: f64,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub flip_h: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub flip_v: bool,
    /// "rect" | "ellipse" | "path"
    pub shape: &'static str,
    pub radius: f64,
    pub path: String,
    pub fill: String,
    pub fill2: String,
    /// Gradient runs across instead of down.
    pub across: bool,
    pub line: String,
    pub line_w: f64,
    pub picture: String,
    /// Parts of the picture cut off, as fractions: left, top, right, bottom.
    pub crop: [f64; 4],
    pub html: String,
    /// "top" | "middle" | "bottom"
    pub anchor: &'static str,
    /// Space around the text: left, top, right, bottom.
    pub inset: [f64; 4],
    pub wrap: bool,
}

pub fn emu(v: f64) -> f64 {
    v / 9525.0
}

/// Points, in hundredths, to pixels.
fn points(v: f64) -> f64 {
    v / 100.0 * 96.0 / 72.0
}

#[derive(Default, Clone)]
struct Colors {
    theme: HashMap<String, String>,
    map: HashMap<String, String>,
}

impl Colors {
    fn scheme(&self, name: &str) -> Option<String> {
        let name = self.map.get(name).map(String::as_str).unwrap_or(name);
        let name = match name {
            "tx1" => "dk1",
            "bg1" => "lt1",
            "tx2" => "dk2",
            "bg2" => "lt2",
            n => n,
        };
        self.theme.get(name).cloned()
    }

    /// The colour inside `n` (a solidFill, a gradient stop, ...), as
    /// "#rrggbb" or "#aarrggbb".
    fn of(&self, n: &Node) -> Option<String> {
        n.kids.iter().find_map(|c| {
            let base = match c.tag() {
                "srgbClr" => html::hex(c.attr("val")?)?,
                "sysClr" => html::hex(c.attr("lastClr").unwrap_or("000000"))?,
                "schemeClr" => self.scheme(c.attr("val")?)?,
                "prstClr" => match c.attr("val")? {
                    "white" => "#ffffff",
                    "black" => "#000000",
                    "red" => "#ff0000",
                    "green" => "#008000",
                    "blue" => "#0000ff",
                    "yellow" => "#ffff00",
                    _ => "#808080",
                }
                .to_string(),
                _ => return None,
            };
            Some(adjust(&base, c))
        })
    }
}

fn channels(hex: &str) -> [f64; 3] {
    let v = |i: usize| {
        hex.get(i..i + 2)
            .and_then(|h| u8::from_str_radix(h, 16).ok())
            .unwrap_or(0) as f64
            / 255.0
    };
    [v(1), v(3), v(5)]
}

/// Applies the changes listed under a colour (darker, lighter, see-through).
fn adjust(base: &str, c: &Node) -> String {
    let mut rgb = channels(base);
    let mut alpha = 1.0;
    for k in &c.kids {
        let v = k.num("val").unwrap_or(100_000.0) / 100_000.0;
        match k.tag() {
            "alpha" => alpha = v,
            "shade" => rgb = rgb.map(|x| x * v),
            "tint" => rgb = rgb.map(|x| x * v + 1.0 - v),
            "lumMod" | "lumOff" => {
                let (h, s, l) = to_hsl(rgb);
                let l = if k.tag() == "lumMod" { l * v } else { l + v };
                rgb = from_hsl(h, s, l.clamp(0.0, 1.0));
            }
            _ => {}
        }
    }
    let b = rgb.map(|x| (x.clamp(0.0, 1.0) * 255.0).round() as u8);
    if alpha < 0.999 {
        let a = (alpha.clamp(0.0, 1.0) * 255.0).round() as u8;
        format!("#{a:02x}{:02x}{:02x}{:02x}", b[0], b[1], b[2])
    } else {
        format!("#{:02x}{:02x}{:02x}", b[0], b[1], b[2])
    }
}

fn to_hsl([r, g, b]: [f64; 3]) -> (f64, f64, f64) {
    let (max, min) = (r.max(g).max(b), r.min(g).min(b));
    let l = (max + min) / 2.0;
    let d = max - min;
    if d < 1e-9 {
        return (0.0, 0.0, l);
    }
    let s = if l > 0.5 {
        d / (2.0 - max - min)
    } else {
        d / (max + min)
    };
    let h = if max == r {
        (g - b) / d + if g < b { 6.0 } else { 0.0 }
    } else if max == g {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    (h / 6.0, s, l)
}

fn from_hsl(h: f64, s: f64, l: f64) -> [f64; 3] {
    let q = if l < 0.5 {
        l * (1.0 + s)
    } else {
        l + s - l * s
    };
    let p = 2.0 * l - q;
    [h + 1.0 / 3.0, h, h - 1.0 / 3.0].map(|t| {
        let t = t.rem_euclid(1.0);
        if t < 1.0 / 6.0 {
            p + (q - p) * 6.0 * t
        } else if t < 0.5 {
            q
        } else if t < 2.0 / 3.0 {
            p + (q - p) * (2.0 / 3.0 - t) * 6.0
        } else {
            p
        }
    })
}

/// Text colours can't be see-through in rich text; drop the alpha.
fn solid(c: String) -> String {
    match c.len() {
        9 => format!("#{}", &c[3..]),
        _ => c,
    }
}

#[derive(Default, Clone)]
struct Level {
    look: Look,
    para: Para,
    /// None: not set. Some(""): no bullet. "#fmt": numbered.
    bullet: Option<String>,
}

impl Level {
    fn with(&self, o: &Level) -> Level {
        Level {
            look: self.look.with(&o.look),
            para: self.para.with(&o.para),
            bullet: o.bullet.clone().or_else(|| self.bullet.clone()),
        }
    }
}

fn run_look(r: &Node, colors: &Colors) -> Look {
    let flag = |a: &str| r.attr(a).map(|v| v == "1" || v == "true");
    Look {
        bold: flag("b"),
        italic: flag("i"),
        underline: r.attr("u").map(|v| v != "none"),
        strike: r.attr("strike").map(|v| v != "noStrike"),
        caps: r.attr("cap").map(|v| v == "all"),
        size: r.num("sz").map(points),
        color: r
            .kid("solidFill")
            .or_else(|| r.at(&["gradFill", "gsLst", "gs"]))
            .and_then(|f| colors.of(f))
            .map(solid),
        back: r.kid("highlight").and_then(|f| colors.of(f)).map(solid),
        font: r
            .kid("latin")
            .and_then(|l| l.attr("typeface"))
            .filter(|f| !f.starts_with('+'))
            .map(str::to_string),
        raised: match r.num("baseline") {
            Some(v) if v > 0.0 => Some("super"),
            Some(v) if v < 0.0 => Some("sub"),
            _ => None,
        },
    }
}

/// A paragraph's own settings, or one level of a list style.
fn level(p: &Node, colors: &Colors) -> Level {
    let pts = |tag: &str| {
        p.at(&[tag, "spcPts"])
            .and_then(|n| n.num("val"))
            .map(points)
    };
    let bullet = p.kids.iter().find_map(|k| match k.tag() {
        "buNone" => Some(String::new()),
        "buChar" => k.attr("char").map(html::bullet),
        "buAutoNum" => Some(format!("#{}", k.attr("type").unwrap_or("arabicPeriod"))),
        _ => None,
    });
    Level {
        look: p
            .kid("defRPr")
            .map(|r| run_look(r, colors))
            .unwrap_or_default(),
        para: Para {
            align: match p.attr("algn") {
                Some("ctr") => Some("center"),
                Some("r") => Some("right"),
                Some("just" | "dist") => Some("justify"),
                Some(_) => Some("left"),
                None => None,
            },
            left: p.num("marL").map(emu),
            first: p.num("indent").map(emu),
            before: pts("spcBef"),
            after: pts("spcAft"),
            line: p
                .at(&["lnSpc", "spcPct"])
                .and_then(|n| n.num("val"))
                .map(|v| v / 1000.0),
            ..Default::default()
        },
        bullet,
    }
}

fn level_at(list: Option<&Node>, n: usize, colors: &Colors) -> Level {
    list.and_then(|l| l.kid(&format!("lvl{}pPr", n + 1)))
        .map(|p| level(p, colors))
        .unwrap_or_default()
}

fn placeholder(sp: &Node) -> Option<(&str, Option<&str>)> {
    let ph = sp.kids.iter().find_map(|k| k.at(&["nvPr", "ph"]))?;
    let kind = match ph.attr("type").unwrap_or("body") {
        "ctrTitle" => "title",
        "subTitle" | "obj" => "body",
        k => k,
    };
    Some((kind, ph.attr("idx")))
}

/// The shape a placeholder takes its place and looks from.
fn matching<'a>(tree: Option<&'a Node>, sp: &Node) -> Option<&'a Node> {
    let (kind, idx) = placeholder(sp)?;
    let shapes = || {
        tree.into_iter()
            .flat_map(|t| t.kids.iter())
            .filter_map(|s| Some((s, placeholder(s)?)))
    };
    idx.and_then(|_| shapes().find(|(_, p)| p.1 == idx))
        .or_else(|| shapes().find(|(_, p)| p.0 == kind))
        .map(|(s, _)| s)
}

fn tree(part: &Node) -> Option<&Node> {
    part.at(&["cSld", "spTree"])
}

/// How a group maps its children onto the slide.
#[derive(Clone, Copy)]
struct Place {
    dx: f64,
    dy: f64,
    sx: f64,
    sy: f64,
}

impl Place {
    const WHOLE: Place = Place {
        dx: 0.0,
        dy: 0.0,
        sx: 1.0,
        sy: 1.0,
    };

    fn put(&self, xfrm: &Node, item: &mut Item) -> Option<()> {
        let (off, ext) = (xfrm.kid("off")?, xfrm.kid("ext")?);
        item.x = self.dx + emu(off.num("x")?) * self.sx;
        item.y = self.dy + emu(off.num("y")?) * self.sy;
        item.w = emu(ext.num("cx")?) * self.sx;
        item.h = emu(ext.num("cy")?) * self.sy;
        item.rot = xfrm.num("rot").unwrap_or(0.0) / 60_000.0;
        item.flip_h = xfrm.attr("flipH") == Some("1");
        item.flip_v = xfrm.attr("flipV") == Some("1");
        Some(())
    }

    fn inside(&self, xfrm: &Node) -> Place {
        let mut it = Item::default();
        if self.put(xfrm, &mut it).is_none() {
            return *self;
        }
        let get = |t: &str, a: &str| xfrm.kid(t).and_then(|n| n.num(a)).map(emu);
        let (cw, ch) = (
            get("chExt", "cx").unwrap_or(0.0),
            get("chExt", "cy").unwrap_or(0.0),
        );
        let sx = if cw > 0.0 { it.w / cw } else { self.sx };
        let sy = if ch > 0.0 { it.h / ch } else { self.sy };
        Place {
            dx: it.x - get("chOff", "x").unwrap_or(0.0) * sx,
            dy: it.y - get("chOff", "y").unwrap_or(0.0) * sy,
            sx,
            sy,
        }
    }
}

/// A slide, layout or master, with what its pictures refer to.
struct Part {
    x: Node,
    rels: HashMap<String, Rel>,
}

impl Part {
    fn load(pack: &Package, name: &str) -> Option<Part> {
        Some(Part {
            x: pack.xml(name)?,
            rels: pack.rels(name),
        })
    }

    fn related(&self, kind: &str) -> Option<&str> {
        self.rels
            .values()
            .find(|r| r.kind == kind)
            .map(|r| r.target.as_str())
    }
}

struct Ctx<'a> {
    pack: &'a Package<'a>,
    colors: Colors,
    defaults: Option<&'a Node>,
    layout: Option<&'a Part>,
    master: Option<&'a Part>,
}

impl Ctx<'_> {
    fn fill(&self, n: &Node, rels: &HashMap<String, Rel>, item: &mut Item) -> bool {
        for k in &n.kids {
            match k.tag() {
                "noFill" => return true,
                "solidFill" => {
                    item.fill = self.colors.of(k).unwrap_or_default();
                    return true;
                }
                "gradFill" => {
                    let stops: Vec<String> = k
                        .kid("gsLst")
                        .map(|l| l.all("gs").filter_map(|g| self.colors.of(g)).collect())
                        .unwrap_or_default();
                    item.fill = stops.first().cloned().unwrap_or_default();
                    item.fill2 = stops.last().cloned().unwrap_or_default();
                    let angle = k.kid("lin").and_then(|l| l.num("ang")).unwrap_or(5.4e6) / 60_000.0;
                    let turned = (angle % 180.0 - 90.0).abs() > 45.0;
                    item.across = turned;
                    if (135.0..315.0).contains(&angle) {
                        std::mem::swap(&mut item.fill, &mut item.fill2);
                    }
                    return true;
                }
                "blipFill" => {
                    self.blip(k, rels, item);
                    return true;
                }
                "pattFill" => {
                    item.fill = k
                        .kid("bgClr")
                        .and_then(|c| self.colors.of(c))
                        .unwrap_or_default();
                    return true;
                }
                _ => {}
            }
        }
        false
    }

    fn blip(&self, n: &Node, rels: &HashMap<String, Rel>, item: &mut Item) {
        let blip = n.kid("blip");
        // An SVG picture carries a PNG copy, which always shows right.
        if let Some(url) = blip
            .and_then(|b| b.attr("r:embed"))
            .and_then(|id| rels.get(id))
            .and_then(|r| self.pack.picture(&r.target))
        {
            item.picture = url;
        }
        if let Some(r) = n.kid("srcRect") {
            item.crop = ["l", "t", "r", "b"]
                .map(|a| (r.num(a).unwrap_or(0.0) / 100_000.0).clamp(0.0, 0.95));
        }
    }

    fn outline(&self, ln: &Node, item: &mut Item) -> bool {
        if ln.kid("noFill").is_some() {
            item.line.clear();
            return true;
        }
        if let Some(w) = ln.num("w") {
            item.line_w = emu(w).max(0.5);
        }
        match ln.kid("solidFill").and_then(|f| self.colors.of(f)) {
            Some(c) => {
                item.line = c;
                if item.line_w == 0.0 {
                    item.line_w = 1.0;
                }
                true
            }
            None => false,
        }
    }

    fn shapes(
        &self,
        tree: &Node,
        rels: &HashMap<String, Rel>,
        place: Place,
        own: bool,
        out: &mut Vec<Item>,
    ) {
        for k in &tree.kids {
            // Placeholders of a layout only say where things go.
            if !own && placeholder(k).is_some() {
                continue;
            }
            let first = out.len();
            match k.tag() {
                "sp" | "cxnSp" => self.shape(k, rels, place, out),
                "pic" => {
                    let mut item = Item {
                        shape: "rect",
                        ..Default::default()
                    };
                    let Some(pr) = k.kid("spPr") else { continue };
                    let xfrm = pr.kid("xfrm").or_else(|| self.inherited(k, "xfrm"));
                    if xfrm.and_then(|x| place.put(x, &mut item)).is_none() {
                        continue;
                    }
                    geometry(pr, &mut item);
                    if let Some(b) = k.kid("blipFill") {
                        self.blip(b, rels, &mut item);
                    }
                    if let Some(l) = pr.kid("ln") {
                        self.outline(l, &mut item);
                    }
                    if !item.picture.is_empty() {
                        out.push(item);
                    }
                }
                "grpSp" => {
                    let inner = k
                        .at(&["grpSpPr", "xfrm"])
                        .map(|x| place.inside(x))
                        .unwrap_or(place);
                    self.shapes(k, rels, inner, own, out);
                }
                "graphicFrame" => self.frame(k, rels, place, out),
                "AlternateContent" => {
                    if let Some(c) = k.kid("Choice").or_else(|| k.kid("Fallback")) {
                        self.shapes(c, rels, place, own, out);
                    }
                }
                _ => {}
            }
            let id = k
                .kids
                .iter()
                .find_map(|n| n.kid("cNvPr"))
                .and_then(|n| n.num("id"));
            if let Some(id) = id.filter(|_| own) {
                out[first..].iter_mut().for_each(|i| i.ids.push(id as i64));
            }
        }
    }

    /// The same placeholder on the layout, then on the master.
    fn parents(&self, sp: &Node) -> [Option<&Node>; 2] {
        let on_layout = matching(self.layout.and_then(|l| tree(&l.x)), sp);
        let on_master = matching(
            self.master.and_then(|m| tree(&m.x)),
            on_layout.unwrap_or(sp),
        );
        [on_layout, on_master]
    }

    fn inherited(&self, sp: &Node, tag: &str) -> Option<&Node> {
        self.parents(sp)
            .into_iter()
            .flatten()
            .find_map(|p| p.at(&["spPr", tag]))
    }

    fn shape(&self, sp: &Node, rels: &HashMap<String, Rel>, place: Place, out: &mut Vec<Item>) {
        let empty = Node::default();
        let pr = sp.kid("spPr").unwrap_or(&empty);
        let mut item = Item {
            shape: "rect",
            anchor: "top",
            wrap: true,
            ..Default::default()
        };
        let xfrm = pr.kid("xfrm").or_else(|| self.inherited(sp, "xfrm"));
        if xfrm.and_then(|x| place.put(x, &mut item)).is_none() {
            return;
        }
        geometry(pr, &mut item);
        let parents = self.parents(sp);
        let style = sp.kid("style");
        if !self.fill(pr, rels, &mut item) {
            let from_parent = parents
                .iter()
                .flatten()
                .filter_map(|p| p.kid("spPr"))
                .any(|p| self.fill(p, rels, &mut item));
            if !from_parent && sp.tag() == "sp" {
                if let Some(f) = style
                    .and_then(|s| s.kid("fillRef"))
                    .filter(|f| f.num("idx") != Some(0.0))
                {
                    item.fill = self.colors.of(f).unwrap_or_default();
                }
            }
        }
        if let Some(f) = style
            .and_then(|s| s.kid("lnRef"))
            .filter(|f| f.num("idx") != Some(0.0))
        {
            item.line = self.colors.of(f).unwrap_or_default();
            item.line_w = 1.0;
        }
        if let Some(l) = pr.kid("ln") {
            self.outline(l, &mut item);
        }
        if item.path.is_empty() && item.shape == "path" {
            item.shape = "rect";
        }
        if sp.tag() == "cxnSp" {
            item.fill.clear();
        }
        if let Some(tx) = sp.kid("txBody") {
            self.text(sp, tx, &parents, rels, &mut item);
        }
        if !(item.fill.is_empty()
            && item.line.is_empty()
            && item.html.is_empty()
            && item.picture.is_empty())
        {
            out.push(item);
        }
    }

    fn text(
        &self,
        sp: &Node,
        tx: &Node,
        parents: &[Option<&Node>; 2],
        rels: &HashMap<String, Rel>,
        item: &mut Item,
    ) {
        // Nearest first: the shape, its layout, its master.
        let bodies: Vec<&Node> = std::iter::once(Some(tx))
            .chain(parents.iter().map(|p| p.and_then(|p| p.kid("txBody"))))
            .flatten()
            .collect();
        let body = |a: &str| {
            bodies
                .iter()
                .find_map(|b| b.kid("bodyPr").and_then(|p| p.attr(a)))
        };
        let side =
            |a: &str, normal: f64| emu(body(a).and_then(|v| v.parse().ok()).unwrap_or(normal));
        item.inset = [
            side("lIns", 91440.0),
            side("tIns", 45720.0),
            side("rIns", 91440.0),
            side("bIns", 45720.0),
        ];
        item.anchor = match body("anchor") {
            Some("ctr") => "middle",
            Some("b") => "bottom",
            _ => "top",
        };
        item.wrap = body("wrap") != Some("none");
        let scale = tx
            .at(&["bodyPr", "normAutofit"])
            .and_then(|n| n.num("fontScale"))
            .unwrap_or(100_000.0)
            / 100_000.0;
        let styles = self.master.and_then(|m| m.x.kid("txStyles"));
        let kind = placeholder(sp).map(|p| p.0);
        let master_list = styles.and_then(|s| match kind {
            Some("title") => s.kid("titleStyle"),
            Some("body") => s.kid("bodyStyle"),
            _ => s.kid("otherStyle"),
        });
        let mut color = self.colors.scheme("tx1");
        if let Some(f) = sp.at(&["style", "fontRef"]) {
            color = self.colors.of(f).or(color);
        }
        let mut lists: Vec<Option<&Node>> = vec![self.defaults, master_list];
        lists.extend(bodies.iter().rev().map(|b| b.kid("lstStyle")));
        item.html = self.paragraphs(tx, &lists, color, scale, rels);
    }

    fn paragraphs(
        &self,
        tx: &Node,
        lists: &[Option<&Node>],
        color: Option<String>,
        scale: f64,
        rels: &HashMap<String, Rel>,
    ) -> String {
        let mut counters = [0i64; 9];
        let mut out = String::new();
        let mut any = false;
        for p in tx.all("p") {
            let ppr = p.kid("pPr");
            let n = ppr
                .and_then(|n| n.num("lvl"))
                .unwrap_or(0.0)
                .clamp(0.0, 8.0) as usize;
            let mut l = Level {
                look: Look {
                    size: Some(24.0),
                    color: color.clone(),
                    ..Default::default()
                },
                ..Default::default()
            };
            for list in lists {
                l = l.with(&level_at(*list, n, &self.colors));
            }
            if let Some(ppr) = ppr {
                l = l.with(&level(ppr, &self.colors));
            }
            let sized = |mut look: Look| {
                look.size = look.size.map(|s| s * scale);
                look
            };
            let mut inner = String::new();
            for r in &p.kids {
                let look = match r.kid("rPr") {
                    Some(rpr) => sized(l.look.with(&run_look(rpr, &self.colors))),
                    None => sized(l.look.clone()),
                };
                match r.tag() {
                    "r" | "fld" => {
                        let link = r
                            .at(&["rPr", "hlinkClick"])
                            .and_then(|h| h.attr("r:id"))
                            .and_then(|id| rels.get(id))
                            .filter(|r| r.external)
                            .map(|r| r.target.as_str());
                        let t = r.kid("t").map(|t| t.all_text()).unwrap_or_default();
                        inner.push_str(&html::span(&t, &look, link));
                    }
                    "br" => inner.push_str("<br/>"),
                    _ => {}
                }
            }
            any |= !inner.is_empty();
            let mark = match l.bullet.as_deref() {
                Some(b) if !inner.is_empty() && !b.is_empty() => match b.strip_prefix('#') {
                    Some(f) => {
                        counters[n] += 1;
                        let end = if f.ends_with("ParenR") || f.ends_with("ParenBoth") {
                            ")"
                        } else {
                            "."
                        };
                        format!("{}{end}", html::list_number(counters[n], f))
                    }
                    None => b.to_string(),
                },
                _ => String::new(),
            };
            if !mark.starts_with(|c: char| c.is_ascii_digit()) {
                counters.iter_mut().skip(n + 1).for_each(|c| *c = 0);
            }
            let look = sized(l.look.clone());
            if mark.is_empty() {
                // Without a bullet the hanging indent has nothing to hang.
                if l.para.first.is_some_and(|f| f < 0.0) {
                    l.para.left = Some(l.para.left.unwrap_or(0.0) + l.para.first.unwrap_or(0.0));
                    l.para.first = None;
                }
            } else {
                inner = html::span(&format!("{mark}\u{a0}\u{a0}"), &look, None) + &inner;
            }
            out.push_str(&l.para.wrap(&inner, &look));
        }
        if any {
            out
        } else {
            String::new()
        }
    }

    /// Tables, and a stand-in for charts and diagrams.
    fn frame(&self, f: &Node, rels: &HashMap<String, Rel>, place: Place, out: &mut Vec<Item>) {
        let mut at = Item::default();
        if f.kid("xfrm").and_then(|x| place.put(x, &mut at)).is_none() {
            return;
        }
        let Some(tbl) = f.find("tbl") else {
            let label = if f.find("chart").is_some() {
                "Chart"
            } else {
                "Diagram"
            };
            out.push(Item {
                shape: "rect",
                radius: 12.0,
                fill: "#14808080".into(),
                line: "#40808080".into(),
                line_w: 1.0,
                html: format!(
                    "<p align=\"center\">{}</p>",
                    html::span(
                        label,
                        &Look {
                            size: Some(18.0),
                            color: Some("#808080".into()),
                            ..Default::default()
                        },
                        None
                    )
                ),
                anchor: "middle",
                wrap: true,
                ..at
            });
            return;
        };
        let props = tbl.kid("tblPr");
        let flag = |a: &str| props.and_then(|p| p.attr(a)) == Some("1");
        let styled = props.is_some_and(|p| p.kid("tableStyleId").is_some());
        let accent = self.colors.scheme("accent1");
        let cols: Vec<f64> = tbl
            .kid("tblGrid")
            .map(|g| {
                g.all("gridCol")
                    .map(|c| emu(c.num("w").unwrap_or(0.0)) * place.sx)
                    .collect()
            })
            .unwrap_or_default();
        let rows: Vec<(f64, &Node)> = tbl
            .all("tr")
            .map(|r| (emu(r.num("h").unwrap_or(0.0)) * place.sy, r))
            .collect();
        let mut y = at.y;
        for (ri, (h, tr)) in rows.iter().enumerate() {
            let mut x = at.x;
            for (ci, tc) in tr.all("tc").enumerate() {
                let w = cols.get(ci).copied().unwrap_or(0.0);
                let left = x;
                x += w;
                if tc.attr("hMerge") == Some("1") || tc.attr("vMerge") == Some("1") {
                    continue;
                }
                let many = |a: &str| tc.num(a).unwrap_or(1.0).clamp(1.0, 500.0) as usize;
                let pr = tc.kid("tcPr");
                let side = |a: &str, normal: f64| emu(pr.and_then(|p| p.num(a)).unwrap_or(normal));
                let mut item = Item {
                    x: left,
                    y,
                    w: cols.iter().skip(ci).take(many("gridSpan")).sum(),
                    h: rows
                        .iter()
                        .skip(ri)
                        .take(many("rowSpan"))
                        .map(|r| r.0)
                        .sum(),
                    shape: "rect",
                    anchor: match pr.and_then(|p| p.attr("anchor")) {
                        Some("ctr") => "middle",
                        Some("b") => "bottom",
                        _ => "top",
                    },
                    inset: [
                        side("marL", 91440.0),
                        side("marT", 45720.0),
                        side("marR", 91440.0),
                        side("marB", 45720.0),
                    ],
                    wrap: true,
                    ..Default::default()
                };
                let head = styled && flag("firstRow") && ri == 0;
                if !pr.is_some_and(|p| self.fill(p, rels, &mut item)) && styled {
                    if let Some(a) = &accent {
                        let odd = ri % 2 == usize::from(flag("firstRow"));
                        item.fill = if head {
                            a.clone()
                        } else {
                            let t = if flag("bandRow") && odd { 0.4 } else { 0.2 };
                            let c = channels(a).map(|v| ((v * t + 1.0 - t) * 255.0) as u8);
                            format!("#{:02x}{:02x}{:02x}", c[0], c[1], c[2])
                        };
                        item.line = "#ffffff".into();
                        item.line_w = 1.0;
                    }
                }
                if let Some(l) = pr.and_then(|p| p.kid("lnB").or_else(|| p.kid("lnT"))) {
                    self.outline(l, &mut item);
                }
                if let Some(tx) = tc.kid("txBody") {
                    let color = self.colors.scheme(if head { "bg1" } else { "tx1" });
                    item.html = self.paragraphs(tx, &[self.defaults], color, 1.0, rels);
                    if head {
                        item.html = format!("<b>{}</b>", item.html);
                    }
                }
                out.push(item);
            }
            y += h;
        }
    }
}

/// Outline of a shape. Ones Loaf doesn't know stay rectangles.
fn geometry(pr: &Node, item: &mut Item) {
    if let Some(c) = pr.kid("custGeom") {
        item.shape = "path";
        item.path = custom_path(c, item.w, item.h);
        return;
    }
    let Some(g) = pr.kid("prstGeom") else { return };
    let (w, h) = (item.w, item.h);
    let adj = |i: usize, normal: f64| {
        g.kid("avLst")
            .and_then(|l| l.all("gd").nth(i))
            .and_then(|d| d.attr("fmla"))
            .and_then(|f| f.strip_prefix("val "))
            .and_then(|v| v.trim().parse::<f64>().ok())
            .unwrap_or(normal)
            / 100_000.0
    };
    let min = w.min(h);
    let poly = |pts: &[(f64, f64)]| {
        let mut p = String::new();
        for (i, (x, y)) in pts.iter().enumerate() {
            p.push_str(&format!(
                "{}{:.2} {:.2} ",
                if i == 0 { "M" } else { "L" },
                x * w,
                y * h
            ));
        }
        p + "Z"
    };
    let path = match g.attr("prst").unwrap_or("rect") {
        "roundRect" => {
            item.radius = min * adj(0, 16_667.0).min(0.5);
            return;
        }
        "round2SameRect" | "round1Rect" | "flowChartAlternateProcess" => {
            item.radius = min * 0.16;
            return;
        }
        "flowChartTerminator" => {
            item.radius = min / 2.0;
            return;
        }
        "ellipse" | "flowChartConnector" => {
            item.shape = "ellipse";
            return;
        }
        "line" | "straightConnector1" => format!("M0 0 L{w:.2} {h:.2}"),
        "bentConnector3" => {
            let m = w * adj(0, 50_000.0);
            format!("M0 0 L{m:.2} 0 L{m:.2} {h:.2} L{w:.2} {h:.2}")
        }
        "triangle" | "flowChartExtract" => poly(&[(adj(0, 50_000.0), 0.0), (1.0, 1.0), (0.0, 1.0)]),
        "rtTriangle" => poly(&[(0.0, 0.0), (1.0, 1.0), (0.0, 1.0)]),
        "diamond" | "flowChartDecision" => poly(&[(0.5, 0.0), (1.0, 0.5), (0.5, 1.0), (0.0, 0.5)]),
        "parallelogram" => {
            let a = (adj(0, 25_000.0) * min / w.max(1.0)).min(1.0);
            poly(&[(a, 0.0), (1.0, 0.0), (1.0 - a, 1.0), (0.0, 1.0)])
        }
        "hexagon" => {
            let a = (adj(0, 25_000.0) * min / w.max(1.0)).min(0.5);
            poly(&[
                (a, 0.0),
                (1.0 - a, 0.0),
                (1.0, 0.5),
                (1.0 - a, 1.0),
                (a, 1.0),
                (0.0, 0.5),
            ])
        }
        "chevron" => {
            let a = (adj(0, 50_000.0) * min / w.max(1.0)).min(1.0);
            poly(&[
                (0.0, 0.0),
                (1.0 - a, 0.0),
                (1.0, 0.5),
                (1.0 - a, 1.0),
                (0.0, 1.0),
                (a, 0.5),
            ])
        }
        "homePlate" => {
            let a = (adj(0, 50_000.0) * min / w.max(1.0)).min(1.0);
            poly(&[
                (0.0, 0.0),
                (1.0 - a, 0.0),
                (1.0, 0.5),
                (1.0 - a, 1.0),
                (0.0, 1.0),
            ])
        }
        dir @ ("rightArrow" | "leftArrow" | "upArrow" | "downArrow") => {
            let upright = matches!(dir, "upArrow" | "downArrow");
            let long = if upright { h } else { w };
            let t = (1.0 - adj(0, 50_000.0)) / 2.0;
            let head = 1.0 - (adj(1, 50_000.0) * min / long.max(1.0)).min(1.0);
            let right = [
                (0.0, t),
                (head, t),
                (head, 0.0),
                (1.0, 0.5),
                (head, 1.0),
                (head, 1.0 - t),
                (0.0, 1.0 - t),
            ];
            poly(&right.map(|(x, y)| match dir {
                "leftArrow" => (1.0 - x, y),
                "downArrow" => (y, x),
                "upArrow" => (y, 1.0 - x),
                _ => (x, y),
            }))
        }
        _ => return,
    };
    item.shape = "path";
    item.path = path;
}

/// A freeform shape as an SVG path, scaled to its size on the slide.
fn custom_path(c: &Node, w: f64, h: f64) -> String {
    let mut out = String::new();
    for p in c
        .kid("pathLst")
        .map(|l| l.all("path"))
        .into_iter()
        .flatten()
    {
        let pw = p.num("w").filter(|v| *v > 0.0);
        let ph = p.num("h").filter(|v| *v > 0.0);
        let sx = pw.map(|v| w / v).unwrap_or(1.0 / 9525.0);
        let sy = ph.map(|v| h / v).unwrap_or(1.0 / 9525.0);
        let mut at = (0.0, 0.0);
        for k in &p.kids {
            let pts: Vec<(f64, f64)> = k
                .all("pt")
                .map(|q| {
                    (
                        q.num("x").unwrap_or(0.0) * sx,
                        q.num("y").unwrap_or(0.0) * sy,
                    )
                })
                .collect();
            let cmd = match (k.tag(), pts.len()) {
                ("moveTo", 1) => "M",
                ("lnTo", 1) => "L",
                ("quadBezTo", 2) => "Q",
                ("cubicBezTo", 3) => "C",
                ("arcTo", _) => {
                    let get = |a: &str| k.num(a).unwrap_or(0.0);
                    let (rx, ry) = (get("wR") * sx, get("hR") * sy);
                    let from = (get("stAng") / 60_000.0).to_radians();
                    let sweep = (get("swAng") / 60_000.0).to_radians();
                    let end = (
                        at.0 + rx * ((from + sweep).cos() - from.cos()),
                        at.1 + ry * ((from + sweep).sin() - from.sin()),
                    );
                    out.push_str(&format!(
                        "A{rx:.2} {ry:.2} 0 {} {} {:.2} {:.2} ",
                        u8::from(sweep.abs() > std::f64::consts::PI),
                        u8::from(sweep > 0.0),
                        end.0,
                        end.1
                    ));
                    at = end;
                    continue;
                }
                ("close", _) => {
                    out.push_str("Z ");
                    continue;
                }
                _ => continue,
            };
            out.push_str(cmd);
            for (x, y) in &pts {
                out.push_str(&format!("{x:.2} {y:.2} "));
            }
            at = *pts.last().unwrap_or(&at);
        }
    }
    out
}

fn theme_colors(pack: &Package, master: Option<&Part>) -> Colors {
    let mut c = Colors::default();
    let scheme = master
        .and_then(|m| m.related("theme"))
        .and_then(|t| pack.xml(t));
    if let Some(s) = scheme.as_ref().and_then(|t| t.find("clrScheme")) {
        for k in &s.kids {
            let v = k
                .kids
                .first()
                .and_then(|v| html::hex(v.attr("lastClr").or_else(|| v.attr("val"))?));
            if let Some(v) = v {
                c.theme.insert(k.tag().to_string(), v);
            }
        }
    }
    if let Some(m) = master.and_then(|m| m.x.kid("clrMap")) {
        c.map = m
            .attrs
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
    }
    c
}

pub fn read(pack: &Package) -> Result<Office, String> {
    let show = pack
        .xml("ppt/presentation.xml")
        .ok_or("This file is damaged.")?;
    let rels = pack.rels("ppt/presentation.xml");
    let size = |a: &str, normal: f64| {
        emu(show.kid("sldSz").and_then(|s| s.num(a)).unwrap_or(normal)).clamp(100.0, 10_000.0)
    };
    let mut out = Office {
        kind: "slides".into(),
        slide_width: size("cx", 12_192_000.0),
        slide_height: size("cy", 6_858_000.0),
        ..Default::default()
    };
    for id in show
        .kid("sldIdLst")
        .map(|l| l.all("sldId"))
        .into_iter()
        .flatten()
    {
        let Some(slide) = id
            .attr("r:id")
            .and_then(|r| rels.get(r))
            .and_then(|r| Part::load(pack, &r.target))
        else {
            continue;
        };
        if slide.x.attr("show") == Some("0") {
            continue;
        }
        let layout = slide
            .related("slideLayout")
            .and_then(|l| Part::load(pack, l));
        let master = layout
            .as_ref()
            .and_then(|l| l.related("slideMaster"))
            .and_then(|m| Part::load(pack, m));
        let ctx = Ctx {
            pack,
            colors: theme_colors(pack, master.as_ref()),
            defaults: show.kid("defaultTextStyle"),
            layout: layout.as_ref(),
            master: master.as_ref(),
        };
        let mut s = Slide::default();
        let chain = [Some(&slide), layout.as_ref(), master.as_ref()];
        for part in chain.into_iter().flatten() {
            let Some(bg) = part.x.at(&["cSld", "bg"]) else {
                continue;
            };
            let mut back = Item::default();
            let done = match (bg.kid("bgPr"), bg.kid("bgRef")) {
                (Some(p), _) => ctx.fill(p, &part.rels, &mut back),
                (None, Some(r)) => {
                    back.fill = ctx.colors.of(r).unwrap_or_default();
                    true
                }
                _ => false,
            };
            if done {
                (s.back, s.back2, s.picture) = (back.fill, back.fill2, back.picture);
                break;
            }
        }
        if s.back.is_empty() {
            s.back = "#ffffff".into();
        }
        let hides = |p: &Part| p.x.attr("showMasterSp") == Some("0");
        if let Some(m) = &master {
            if !hides(&slide) && !layout.as_ref().is_some_and(hides) {
                if let Some(t) = tree(&m.x) {
                    ctx.shapes(t, &m.rels, Place::WHOLE, false, &mut s.items);
                }
            }
        }
        if let Some(l) = layout.as_ref().filter(|_| !hides(&slide)) {
            if let Some(t) = tree(&l.x) {
                ctx.shapes(t, &l.rels, Place::WHOLE, false, &mut s.items);
            }
        }
        if let Some(t) = tree(&slide.x) {
            ctx.shapes(t, &slide.rels, Place::WHOLE, true, &mut s.items);
        }
        s.transition = motion::transition(&slide.x);
        s.effects = motion::effects(&slide.x);
        out.slides.push(s);
    }
    if out.slides.is_empty() {
        return Err("This presentation has no slides to show.".into());
    }
    Ok(out)
}
