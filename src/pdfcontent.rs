//! Editing what a PDF page already contains: finds its lines of text and
//! pictures, and moves, retypes or removes them in the page's own content.
//!
//! Every element is addressed by its position in the untouched page, so a
//! list of edits always applies to the original file.

use lopdf::content::{Content, Operation};
use lopdf::{Dictionary, Document, Encoding, Object, ObjectId, Stream};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};

/// A line of text or a picture, in fractions of the page as shown.
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Element {
    pub i: usize,
    pub kind: &'static str,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub text: String,
    /// Text height as a fraction of the page's width.
    pub fs: f64,
    pub color: String,
    /// Quarter turns are drawn upright; anything else can't be retyped in place.
    pub upright: bool,
}

#[derive(Deserialize, Debug, Clone, Default)]
#[serde(default)]
pub struct ElementEdit {
    pub i: usize,
    pub dx: f64,
    pub dy: f64,
    pub text: Option<String>,
    pub gone: bool,
}

type M = [f64; 6];
const ID: M = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];

/// `a` applied first, then `b`.
fn mul(a: &M, b: &M) -> M {
    [
        a[0] * b[0] + a[1] * b[2],
        a[0] * b[1] + a[1] * b[3],
        a[2] * b[0] + a[3] * b[2],
        a[2] * b[1] + a[3] * b[3],
        a[4] * b[0] + a[5] * b[2] + b[4],
        a[4] * b[1] + a[5] * b[3] + b[5],
    ]
}

fn at(m: &M, x: f64, y: f64) -> (f64, f64) {
    (x * m[0] + y * m[2] + m[4], x * m[1] + y * m[3] + m[5])
}

fn invert(m: &M) -> Option<M> {
    let d = m[0] * m[3] - m[1] * m[2];
    if d.abs() < 1e-9 {
        return None;
    }
    Some([
        m[3] / d,
        -m[1] / d,
        -m[2] / d,
        m[0] / d,
        (m[2] * m[5] - m[3] * m[4]) / d,
        (m[1] * m[4] - m[0] * m[5]) / d,
    ])
}

/// The visible page: its box in user space and its rotation in degrees.
#[derive(Clone, Copy)]
pub struct Frame {
    pub bounds: [f32; 4],
    pub turn: i64,
}

impl Frame {
    fn size(&self) -> (f64, f64) {
        let b = self.bounds.map(f64::from);
        ((b[2] - b[0]).max(1.0), (b[3] - b[1]).max(1.0))
    }
    /// Width of the page as shown, in points.
    fn shown_width(&self) -> f64 {
        let (w, h) = self.size();
        if self.turn % 180 == 0 {
            w
        } else {
            h
        }
    }
    pub fn to_shown(self, x: f64, y: f64) -> (f64, f64) {
        let (w, h) = self.size();
        let u = (x - f64::from(self.bounds[0])) / w;
        let v = (y - f64::from(self.bounds[1])) / h;
        match self.turn {
            90 => (v, u),
            180 => (1.0 - u, v),
            270 => (1.0 - v, 1.0 - u),
            _ => (u, 1.0 - v),
        }
    }
    /// A move on the shown page as a move in user space.
    pub fn delta(self, dx: f64, dy: f64) -> (f64, f64) {
        let (w, h) = self.size();
        match self.turn {
            90 => (dy * w, dx * h),
            180 => (-dx * w, dy * h),
            270 => (-dy * w, -dx * h),
            _ => (dx * w, -dy * h),
        }
    }
}

const HELVETICA: [u16; 95] = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556,
    556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667,
    611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667,
    667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500,
    222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
];
const TIMES: [u16; 95] = [
    250, 333, 408, 500, 500, 833, 778, 180, 333, 333, 500, 564, 250, 333, 250, 278, 500, 500, 500,
    500, 500, 500, 500, 500, 500, 500, 278, 278, 564, 564, 564, 444, 921, 722, 667, 667, 722, 611,
    556, 722, 722, 333, 389, 722, 611, 889, 722, 722, 556, 722, 667, 556, 611, 722, 722, 944, 722,
    722, 611, 333, 278, 333, 469, 500, 333, 444, 500, 444, 500, 444, 333, 500, 500, 278, 278, 500,
    278, 778, 500, 500, 500, 500, 333, 389, 278, 500, 500, 722, 500, 500, 444, 480, 200, 480, 541,
];

#[derive(Clone, Copy, PartialEq)]
enum Family {
    Sans,
    Serif,
    Mono,
}

fn family(name: &str) -> Family {
    let n = name.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|w| n.contains(w));
    if has(&["courier", "mono", "consol", "cmtt"]) {
        Family::Mono
    } else if has(&[
        "times",
        "roman",
        "georgia",
        "garamond",
        "palatino",
        "cambria",
        "minion",
        "cmr",
        "cmbx",
        "nimbusrom",
        "book",
    ]) || (n.contains("serif") && !n.contains("sans"))
    {
        Family::Serif
    } else {
        Family::Sans
    }
}

/// Width of a character in one of the standard fonts.
fn standard_width(family: Family, c: char) -> f64 {
    let base = match c {
        'à'..='å' | 'ā' | 'ă' | 'ą' => 'a',
        'À'..='Å' => 'A',
        'ç' | 'ć' | 'č' => 'c',
        'Ç' | 'Ć' | 'Č' => 'C',
        'è'..='ë' | 'ę' | 'ě' => 'e',
        'È'..='Ë' => 'E',
        'ì'..='ï' | 'ı' => 'i',
        'Ì'..='Ï' | 'İ' => 'I',
        'ğ' => 'g',
        'Ğ' => 'G',
        'ñ' | 'ń' => 'n',
        'ò'..='ö' | 'ø' => 'o',
        'Ò'..='Ö' | 'Ø' => 'O',
        'ş' | 'ś' | 'š' => 's',
        'Ş' | 'Ś' | 'Š' => 'S',
        'ù'..='ü' => 'u',
        'Ù'..='Ü' => 'U',
        '\u{a0}' => ' ',
        c => c,
    };
    if family == Family::Mono {
        return 600.0;
    }
    let table = if family == Family::Serif {
        &TIMES
    } else {
        &HELVETICA
    };
    (base as usize)
        .checked_sub(32)
        .and_then(|i| table.get(i))
        .map_or(556.0, |&w| f64::from(w))
}

fn number(o: &Object) -> Option<f64> {
    o.as_float().ok().map(f64::from)
}

struct Font<'a> {
    encoding: Option<Encoding<'a>>,
    name: String,
    two_bytes: bool,
    first: i64,
    widths: Vec<f64>,
    cid: HashMap<u32, f64>,
    missing: f64,
}

impl<'a> Font<'a> {
    fn new(doc: &'a Document, dict: &'a Dictionary) -> Self {
        let array = |d: &Dictionary, key: &[u8]| -> Vec<Object> {
            d.get(key)
                .ok()
                .and_then(|o| doc.dereference(o).ok())
                .and_then(|(_, o)| o.as_array().ok())
                .cloned()
                .unwrap_or_default()
        };
        let solid = |o: &Object| doc.dereference(o).ok().map(|(_, o)| o.clone());
        let mut font = Font {
            encoding: dict.get_font_encoding(doc).ok(),
            name: dict
                .get(b"BaseFont")
                .and_then(Object::as_name)
                .map(|n| String::from_utf8_lossy(n).into_owned())
                .unwrap_or_default(),
            two_bytes: dict.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Type0"),
            first: dict.get(b"FirstChar").and_then(Object::as_i64).unwrap_or(0),
            widths: array(dict, b"Widths")
                .iter()
                .map(|o| solid(o).as_ref().and_then(number).unwrap_or(0.0))
                .collect(),
            cid: HashMap::new(),
            missing: 1000.0,
        };
        if font.two_bytes {
            let inner = array(dict, b"DescendantFonts").first().and_then(solid);
            if let Some(Object::Dictionary(inner)) = inner {
                font.missing = inner.get(b"DW").ok().and_then(number).unwrap_or(1000.0);
                let w: Vec<Object> = array(&inner, b"W").iter().filter_map(solid).collect();
                let mut i = 0;
                while i + 1 < w.len() {
                    let from = number(&w[i]).unwrap_or(0.0) as u32;
                    if let Object::Array(list) = &w[i + 1] {
                        for (k, o) in list.iter().enumerate() {
                            font.cid.insert(from + k as u32, number(o).unwrap_or(0.0));
                        }
                        i += 2;
                    } else {
                        let to = number(&w[i + 1]).unwrap_or(0.0) as u32;
                        let width = w.get(i + 2).and_then(number).unwrap_or(0.0);
                        for c in from..=to.min(from.saturating_add(65535)) {
                            font.cid.insert(c, width);
                        }
                        i += 3;
                    }
                }
            }
        }
        font
    }

    fn decode(&self, bytes: &[u8]) -> String {
        self.encoding
            .as_ref()
            .and_then(|e| Document::decode_text(e, bytes).ok())
            .unwrap_or_default()
    }

    /// Glyph widths of a string in thousandths, with whether each is a space.
    fn measure(&self, bytes: &[u8]) -> Vec<(f64, bool)> {
        if self.two_bytes {
            return bytes
                .chunks(2)
                .map(|c| {
                    let code = c.iter().fold(0u32, |a, &b| a * 256 + u32::from(b));
                    (*self.cid.get(&code).unwrap_or(&self.missing), false)
                })
                .collect();
        }
        bytes
            .iter()
            .map(|&b| {
                let w = if self.widths.is_empty() {
                    let c = self.decode(&[b]).chars().next().unwrap_or('n');
                    standard_width(family(&self.name), c)
                } else {
                    usize::try_from(i64::from(b) - self.first)
                        .ok()
                        .and_then(|i| self.widths.get(i).copied())
                        .unwrap_or(0.0)
                };
                (w, b == 32)
            })
            .collect()
    }

    /// The text in this font's own codes, when it has every letter. A subset
    /// font only holds the letters already used, so `seen` decides there.
    fn encode(&self, text: &str, seen: &HashSet<char>) -> Option<Vec<u8>> {
        let subset = self.name.len() > 7 && self.name.as_bytes()[6] == b'+';
        if subset && !text.chars().all(|c| seen.contains(&c)) {
            return None;
        }
        let bytes = Document::encode_text(self.encoding.as_ref()?, text);
        let fits =
            self.decode(&bytes) == text && self.measure(&bytes).iter().all(|(w, _)| *w > 0.0);
        fits.then_some(bytes)
    }
}

#[derive(Clone)]
struct State {
    ctm: M,
    font: Vec<u8>,
    size: f64,
    spacing: f64,
    word: f64,
    stretch: f64,
    leading: f64,
    rise: f64,
    hidden: bool,
    color: String,
}

/// One text-showing or picture operation.
struct Piece {
    op: usize,
    state: State,
    /// Text and line matrices when it starts.
    tm: M,
    line: M,
    /// Advance in text space.
    advance: f64,
    text: String,
    image: bool,
}

struct Group {
    pieces: Vec<Piece>,
    text: String,
}

fn hex(c: &[f64]) -> Option<String> {
    let rgb = match *c {
        [g] => [g, g, g],
        [r, g, b] => [r, g, b],
        [c, m, y, k] => [c, m, y].map(|v| (1.0 - v) * (1.0 - k)),
        _ => return None,
    };
    let [r, g, b] = rgb.map(|v| (v.clamp(0.0, 1.0) * 255.0).round() as u8);
    Some(format!("#{r:02x}{g:02x}{b:02x}"))
}

/// Page resources with everything inherited, and a category inside them.
fn resources(doc: &Document, page: ObjectId) -> Dictionary {
    match crate::pdfedit::inherited(doc, page, b"Resources") {
        Some(Object::Dictionary(d)) => d,
        _ => Dictionary::new(),
    }
}
fn category(doc: &Document, res: &Dictionary, key: &[u8]) -> Dictionary {
    res.get(key)
        .ok()
        .and_then(|o| doc.dereference(o).ok())
        .and_then(|(_, o)| o.as_dict().ok())
        .cloned()
        .unwrap_or_default()
}

fn matrix_arg(args: &[Object]) -> Option<M> {
    let v: Vec<f64> = args.iter().filter_map(number).collect();
    v.try_into().ok()
}

/// The page's operations, or nothing when they can't be written back intact.
fn operations(doc: &Document, page: ObjectId) -> Option<Vec<Operation>> {
    let raw = doc.get_page_content(page);
    if raw.len() > 24 << 20 {
        return None;
    }
    let content = Content::decode(&raw).ok()?;
    let again = Content::decode(&content.encode().ok()?).ok()?;
    let same = again.operations.len() == content.operations.len()
        && content
            .operations
            .iter()
            .zip(&again.operations)
            .all(|(a, b)| a.operator == b.operator);
    // Parsing stops quietly at something unreadable; compare how many text
    // blocks end so nothing is ever dropped.
    let shown = raw
        .windows(4)
        .filter(|w| w[0].is_ascii_whitespace() && &w[1..3] == b"ET" && w[3].is_ascii_whitespace())
        .count();
    let ends = content
        .operations
        .iter()
        .filter(|o| o.operator == "ET")
        .count();
    (same && ends + 1 >= shown).then_some(content.operations)
}

fn pieces(
    ops: &[Operation],
    fonts: &HashMap<Vec<u8>, Font>,
    images: &HashSet<Vec<u8>>,
) -> Vec<Piece> {
    let mut out = Vec::new();
    let mut s = State {
        ctm: ID,
        font: Vec::new(),
        size: 0.0,
        spacing: 0.0,
        word: 0.0,
        stretch: 1.0,
        leading: 0.0,
        rise: 0.0,
        hidden: false,
        color: "#000000".into(),
    };
    let mut stack: Vec<State> = Vec::new();
    let (mut tm, mut line) = (ID, ID);
    for (op, o) in ops.iter().enumerate() {
        let a = &o.operands;
        let n = |i: usize| a.get(i).and_then(number).unwrap_or(0.0);
        let mut shift = |tm: &mut M, x: f64, y: f64| {
            line = mul(&[1.0, 0.0, 0.0, 1.0, x, y], &line);
            *tm = line;
        };
        let mut strings: Option<Vec<Object>> = None;
        match o.operator.as_str() {
            "q" if stack.len() < 512 => stack.push(s.clone()),
            "Q" => s = stack.pop().unwrap_or(s),
            "cm" => {
                if let Some(m) = matrix_arg(a) {
                    s.ctm = mul(&m, &s.ctm);
                }
            }
            "BT" => {
                tm = ID;
                line = ID;
            }
            "Tf" => {
                s.font = a
                    .first()
                    .and_then(|o| o.as_name().ok())
                    .unwrap_or(b"")
                    .to_vec();
                s.size = n(1);
            }
            "Tc" => s.spacing = n(0),
            "Tw" => s.word = n(0),
            "Tz" => s.stretch = n(0) / 100.0,
            "TL" => s.leading = n(0),
            "Ts" => s.rise = n(0),
            "Tr" => s.hidden = n(0) as i64 == 3 || n(0) as i64 == 7,
            "Td" => shift(&mut tm, n(0), n(1)),
            "TD" => {
                s.leading = -n(1);
                shift(&mut tm, n(0), n(1));
            }
            "T*" => shift(&mut tm, 0.0, -s.leading),
            "Tm" => {
                if let Some(m) = matrix_arg(a) {
                    tm = m;
                    line = m;
                }
            }
            "g" | "rg" | "k" | "sc" | "scn" => {
                let c: Vec<f64> = a.iter().filter_map(number).collect();
                if let Some(c) = hex(&c).filter(|_| c.len() == a.len()) {
                    s.color = c;
                }
            }
            "Tj" => strings = Some(a.clone()),
            "TJ" => strings = a.first().and_then(|o| o.as_array().ok()).cloned(),
            "'" => {
                shift(&mut tm, 0.0, -s.leading);
                strings = Some(a.clone());
            }
            "\"" => {
                s.word = n(0);
                s.spacing = n(1);
                shift(&mut tm, 0.0, -s.leading);
                strings = a.get(2).map(|o| vec![o.clone()]);
            }
            "Do" if a
                .first()
                .and_then(|o| o.as_name().ok())
                .is_some_and(|n| images.contains(n)) =>
            {
                out.push(Piece {
                    op,
                    state: s.clone(),
                    tm: ID,
                    line: ID,
                    advance: 0.0,
                    text: String::new(),
                    image: true,
                });
            }
            _ => {}
        }
        let Some(strings) = strings else { continue };
        let Some(font) = fonts.get(&s.font) else {
            continue;
        };
        let (mut advance, mut text) = (0.0, String::new());
        for part in &strings {
            if let Object::String(bytes, _) = part {
                text.push_str(&font.decode(bytes));
                for (w, space) in font.measure(bytes) {
                    let word = if space { s.word } else { 0.0 };
                    advance += (w / 1000.0 * s.size + s.spacing + word) * s.stretch;
                }
            } else if let Some(k) = number(part) {
                advance -= k / 1000.0 * s.size * s.stretch;
                // A wide gap inside one string of glyphs is a space.
                if k < -200.0 && !text.is_empty() && !text.ends_with(' ') {
                    text.push(' ');
                }
            }
        }
        if !s.hidden {
            out.push(Piece {
                op,
                state: s.clone(),
                tm,
                line,
                advance,
                text,
                image: false,
            });
        }
        tm = mul(&[1.0, 0.0, 0.0, 1.0, advance, 0.0], &tm);
    }
    out
}

impl Piece {
    fn to_page(&self) -> M {
        mul(&self.tm, &self.state.ctm)
    }
    /// Start, end and text height on the page.
    fn span(&self) -> ((f64, f64), (f64, f64), f64) {
        let m = self.to_page();
        let up = m[2].hypot(m[3]) * self.state.size.abs();
        (at(&m, 0.0, 0.0), at(&m, self.advance, 0.0), up)
    }
}

/// Joins the pieces of one line, however the file chopped it up.
fn group(pieces: Vec<Piece>) -> Vec<Group> {
    let mut out: Vec<Group> = Vec::new();
    for p in pieces {
        if !p.image {
            if let Some(last) = out.last_mut().filter(|g| !g.pieces[0].image) {
                let (from, to, size) = last.pieces[last.pieces.len() - 1].span();
                let (start, _, next_size) = p.span();
                let m = p.to_page();
                let len = m[0].hypot(m[1]).max(1e-9);
                let (ux, uy) = (m[0] / len, m[1] / len);
                let (vx, vy) = (start.0 - to.0, start.1 - to.1);
                let (along, across) = (vx * ux + vy * uy, (vx * uy - vy * ux).abs());
                let backwards = (start.0 - from.0) * ux + (start.1 - from.1) * uy < 0.0;
                if across < size * 0.2
                    && !backwards
                    && along > -size * 0.6
                    && along < size
                    && (size - next_size).abs() < size * 0.15 + 0.01
                {
                    if along > size * 0.15 && !last.text.ends_with(' ') && !p.text.starts_with(' ')
                    {
                        last.text.push(' ');
                    }
                    last.text.push_str(&p.text);
                    last.pieces.push(p);
                    continue;
                }
            }
        }
        out.push(Group {
            text: p.text.clone(),
            pieces: vec![p],
        });
    }
    out.retain(|g| g.pieces[0].image || !g.text.trim().is_empty());
    out
}

struct Page<'a> {
    ops: Vec<Operation>,
    fonts: HashMap<Vec<u8>, Font<'a>>,
    groups: Vec<Group>,
}

fn read(doc: &Document, page: ObjectId) -> Option<Page<'_>> {
    let ops = operations(doc, page)?;
    let fonts: BTreeMap<Vec<u8>, &Dictionary> = doc.get_page_fonts(page).ok()?;
    let fonts: HashMap<Vec<u8>, Font> = fonts
        .into_iter()
        .map(|(name, d)| (name, Font::new(doc, d)))
        .collect();
    let res = resources(doc, page);
    let images: HashSet<Vec<u8>> = category(doc, &res, b"XObject")
        .iter()
        .filter(|(_, o)| {
            let Ok((_, Object::Stream(s))) = doc.dereference(o) else {
                return false;
            };
            s.dict.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Image")
        })
        .map(|(name, _)| name.clone())
        .collect();
    let groups = group(pieces(&ops, &fonts, &images));
    Some(Page { ops, fonts, groups })
}

pub fn elements(doc: &Document, page: ObjectId, frame: Frame) -> Vec<Element> {
    let Some(content) = read(doc, page) else {
        return Vec::new();
    };
    content
        .groups
        .iter()
        .enumerate()
        .map(|(i, g)| {
            let mut corners = Vec::new();
            for p in &g.pieces {
                let m = p.to_page();
                let (lo, hi, end) = if p.image {
                    (0.0, 1.0, 1.0)
                } else {
                    let s = p.state.size;
                    (p.state.rise - 0.24 * s, p.state.rise + 0.86 * s, p.advance)
                };
                for (x, y) in [(0.0, lo), (end, lo), (0.0, hi), (end, hi)] {
                    let (x, y) = at(&m, x, y);
                    corners.push(frame.to_shown(x, y));
                }
            }
            let min = |f: fn(&(f64, f64)) -> f64| corners.iter().map(f).fold(f64::MAX, f64::min);
            let max = |f: fn(&(f64, f64)) -> f64| corners.iter().map(f).fold(f64::MIN, f64::max);
            let (x, y) = (min(|c| c.0), min(|c| c.1));
            let first = &g.pieces[0];
            let m = first.to_page();
            let start = frame.to_shown(m[4], m[5]);
            let ahead = frame.to_shown(m[4] + m[0], m[5] + m[1]);
            Element {
                i,
                kind: if first.image { "image" } else { "text" },
                x,
                y,
                w: max(|c| c.0) - x,
                h: max(|c| c.1) - y,
                text: g.text.clone(),
                fs: first.span().2 / frame.shown_width(),
                color: first.state.color.clone(),
                upright: (ahead.1 - start.1).abs() < 1e-4 && ahead.0 > start.0,
            }
        })
        .collect()
}

fn op(name: &str, args: Vec<Object>) -> Operation {
    Operation::new(name, args)
}
fn reals(m: &[f64]) -> Vec<Object> {
    m.iter().map(|&v| Object::Real(v)).collect()
}

/// A standard font that has every letter of `text`, and the text in its
/// codes. Letters outside WinAnsi, such as ğ or ş, get their own codes.
fn standard_font(like: &str, text: &str) -> (Dictionary, Vec<u8>) {
    let n = like.to_lowercase();
    let bold = n.contains("bold") || n.contains("black") || n.contains("cmbx");
    let slant = n.contains("italic") || n.contains("oblique");
    let base = match (family(like), bold, slant) {
        (Family::Sans, false, false) => "Helvetica",
        (Family::Sans, true, false) => "Helvetica-Bold",
        (Family::Sans, false, true) => "Helvetica-Oblique",
        (Family::Sans, true, true) => "Helvetica-BoldOblique",
        (Family::Serif, false, false) => "Times-Roman",
        (Family::Serif, true, false) => "Times-Bold",
        (Family::Serif, false, true) => "Times-Italic",
        (Family::Serif, true, true) => "Times-BoldItalic",
        (Family::Mono, false, false) => "Courier",
        (Family::Mono, true, false) => "Courier-Bold",
        (Family::Mono, false, true) => "Courier-Oblique",
        (Family::Mono, true, true) => "Courier-BoldOblique",
    };
    let ansi = Encoding::SimpleEncoding(b"WinAnsiEncoding");
    let mut extra: Vec<char> = Vec::new();
    let mut bytes = Vec::new();
    for c in text.chars() {
        let one = c.to_string();
        let code = Document::encode_text(&ansi, &one);
        if code.len() == 1 && Document::decode_text(&ansi, &code).is_ok_and(|t| t == one) {
            bytes.push(code[0]);
            continue;
        }
        let i = extra.iter().position(|&e| e == c).unwrap_or_else(|| {
            extra.push(c);
            extra.len() - 1
        });
        bytes.push(if i < 31 { i as u8 + 1 } else { b'?' });
    }
    let mut encoding = Dictionary::new();
    encoding.set("Type", Object::Name(b"Encoding".to_vec()));
    encoding.set("BaseEncoding", Object::Name(b"WinAnsiEncoding".to_vec()));
    if !extra.is_empty() {
        let mut list = vec![Object::Integer(1)];
        list.extend(extra.iter().take(31).map(|c| {
            let name = match c {
                'ğ' => "gbreve".into(),
                'Ğ' => "Gbreve".into(),
                'ş' => "scedilla".into(),
                'Ş' => "Scedilla".into(),
                'ı' => "dotlessi".into(),
                'İ' => "Idotaccent".into(),
                c => format!("uni{:04X}", u32::from(*c)),
            };
            Object::Name(name.into_bytes())
        }));
        encoding.set("Differences", list);
    }
    let mut font = Dictionary::new();
    font.set("Type", Object::Name(b"Font".to_vec()));
    font.set("Subtype", Object::Name(b"Type1".to_vec()));
    font.set("BaseFont", Object::Name(base.as_bytes().to_vec()));
    font.set("Encoding", encoding);
    (font, bytes)
}

/// Applies the edits to a page's content.
pub fn apply(
    doc: &mut Document,
    page: ObjectId,
    frame: Frame,
    edits: &[ElementEdit],
) -> Result<(), String> {
    if edits.is_empty() {
        return Ok(());
    }
    let mut new_fonts: Vec<(Vec<u8>, Dictionary)> = Vec::new();
    let encoded = {
        let content = read(doc, page).ok_or("This page can't be edited.")?;
        let taken = resources(doc, page);
        let taken = category(doc, &taken, b"Font");
        let mut swaps: HashMap<usize, Vec<Operation>> = HashMap::new();
        for e in edits {
            let g = content
                .groups
                .get(e.i)
                .ok_or("The page changed since it was opened.")?;
            let (dx, dy) = frame.delta(e.dx, e.dy);
            let first = &g.pieces[0];
            if first.image {
                if e.gone {
                    swaps.insert(first.op, Vec::new());
                    continue;
                }
                let ctm = first.state.ctm;
                let back = invert(&ctm).ok_or("This picture can't be moved.")?;
                let moved = mul(&mul(&ctm, &[1.0, 0.0, 0.0, 1.0, dx, dy]), &back);
                swaps.insert(
                    first.op,
                    vec![
                        op("q", vec![]),
                        op("cm", reals(&moved)),
                        content.ops[first.op].clone(),
                        op("Q", vec![]),
                    ],
                );
                continue;
            }
            let text = e
                .text
                .as_ref()
                .map(|t| t.replace(['\n', '\r', '\t'], " "))
                .filter(|t| *t != g.text);
            for (k, p) in g.pieces.iter().enumerate() {
                let mut list = Vec::new();
                let s = &p.state;
                let source = &content.ops[p.op];
                // These two also set state that later text relies on.
                if source.operator == "\"" {
                    list.push(op("Tw", vec![source.operands[0].clone()]));
                    list.push(op("Tc", vec![source.operands[1].clone()]));
                }
                let back = invert(&s.ctm).ok_or("This text can't be moved.")?;
                let (ux, uy) = (dx * back[0] + dy * back[2], dx * back[1] + dy * back[3]);
                let show = |list: &mut Vec<Operation>| {
                    let mut m = p.tm;
                    m[4] += ux;
                    m[5] += uy;
                    list.push(op("Tm", reals(&m)));
                };
                if let Some(text) = text.as_ref().filter(|_| !e.gone) {
                    if k == 0 && !text.trim().is_empty() {
                        show(&mut list);
                        let font = &content.fonts[&s.font];
                        let seen: HashSet<char> = content
                            .groups
                            .iter()
                            .flat_map(|g| &g.pieces)
                            .filter(|p| p.state.font == s.font)
                            .flat_map(|p| p.text.chars())
                            .collect();
                        if let Some(bytes) = font.encode(text, &seen) {
                            list.push(op("Tj", vec![Object::string_literal(bytes)]));
                        } else {
                            let (dict, bytes) = standard_font(&font.name, text);
                            let mut n = new_fonts.len();
                            let name = loop {
                                let name = format!("LoafF{n}").into_bytes();
                                if !taken.has(&name) && new_fonts.iter().all(|(f, _)| *f != name) {
                                    break name;
                                }
                                n += 1;
                            };
                            let size = Object::Real(s.size);
                            list.push(op("Tf", vec![Object::Name(name.clone()), size.clone()]));
                            list.push(op("Tj", vec![Object::string_literal(bytes)]));
                            list.push(op("Tf", vec![Object::Name(s.font.clone()), size]));
                            new_fonts.push((name, dict));
                        }
                    }
                } else if !e.gone {
                    show(&mut list);
                    let operator = if source.operator == "TJ" { "TJ" } else { "Tj" };
                    let shown = source.operands.last().cloned().into_iter().collect();
                    list.push(op(operator, shown));
                }
                // Leave the text position where the original left it, so
                // whatever follows stays put.
                list.push(op("Tm", reals(&p.line)));
                let before = invert(&p.line)
                    .map(|inv| mul(&p.tm, &inv)[4])
                    .unwrap_or(0.0);
                let scale = s.size * s.stretch;
                if scale.abs() > 1e-9 && (before + p.advance).abs() > 1e-6 {
                    let kern = -(before + p.advance) / scale * 1000.0;
                    list.push(op("TJ", vec![Object::Array(vec![Object::Real(kern)])]));
                }
                swaps.insert(p.op, list);
            }
        }
        let mut ops = Vec::with_capacity(content.ops.len() + swaps.len() * 4);
        for (i, o) in content.ops.into_iter().enumerate() {
            match swaps.remove(&i) {
                Some(list) => ops.extend(list),
                None => ops.push(o),
            }
        }
        Content { operations: ops }
            .encode()
            .map_err(|e| e.to_string())?
    };
    if !new_fonts.is_empty() {
        let mut res = resources(doc, page);
        let mut fonts = category(doc, &res, b"Font");
        for (name, dict) in new_fonts {
            let id = doc.add_object(dict);
            fonts.set(name, Object::Reference(id));
        }
        res.set("Font", fonts);
        doc.get_dictionary_mut(page)
            .map_err(|e| e.to_string())?
            .set("Resources", res);
    }
    let mut stream = Stream::new(Dictionary::new(), encoded);
    let _ = stream.compress();
    let id = doc.add_object(stream);
    doc.get_dictionary_mut(page)
        .map_err(|e| e.to_string())?
        .set("Contents", Object::Reference(id));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::dictionary;

    const FRAME: Frame = Frame {
        bounds: [0.0, 0.0, 300.0, 400.0],
        turn: 0,
    };

    fn doc(content: &str) -> (Document, ObjectId) {
        let mut doc = Document::with_version("1.5");
        let font = doc.add_object(dictionary! {
            "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
            "Encoding" => "WinAnsiEncoding",
        });
        let image = doc.add_object(Stream::new(
            dictionary! { "Type" => "XObject", "Subtype" => "Image", "Width" => 1, "Height" => 1 },
            vec![0],
        ));
        let body = doc.add_object(Stream::new(Dictionary::new(), content.as_bytes().to_vec()));
        let page = doc.add_object(dictionary! {
            "Type" => "Page", "Contents" => body,
            "Resources" => dictionary! {
                "Font" => dictionary! { "F1" => font },
                "XObject" => dictionary! { "Im" => image },
            },
        });
        (doc, page)
    }

    const TWO: &str = "BT /F1 20 Tf 30 300 Td (Hello) Tj ( world) Tj 0 -40 Td (Second) Tj ET q 50 0 0 60 100 100 cm /Im Do Q";

    #[test]
    fn finds_lines_and_pictures() {
        let (d, p) = doc(TWO);
        let e = elements(&d, p, FRAME);
        let texts: Vec<_> = e.iter().map(|e| (e.kind, e.text.as_str())).collect();
        assert_eq!(
            texts,
            [("text", "Hello world"), ("text", "Second"), ("image", "")]
        );
        assert!((e[0].x - 0.1).abs() < 1e-6);
        assert!((e[0].fs - 20.0 / 300.0).abs() < 1e-6);
        assert!((e[2].y - (1.0 - 160.0 / 400.0)).abs() < 1e-6);
        assert!((e[2].w - 50.0 / 300.0).abs() < 1e-6);
    }

    #[test]
    fn edits_leave_the_rest_in_place() {
        let (mut d, p) = doc(TWO);
        let before = elements(&d, p, FRAME);
        let edits = [
            ElementEdit {
                i: 0,
                dx: 0.1,
                dy: 0.2,
                text: Some("Gün ağarır".into()),
                gone: false,
            },
            ElementEdit {
                i: 2,
                dx: -0.1,
                dy: 0.0,
                ..Default::default()
            },
        ];
        apply(&mut d, p, FRAME, &edits).unwrap();
        let after = elements(&d, p, FRAME);
        assert_eq!(after.len(), 3);
        assert_eq!(after[0].text, "Gün ağarır");
        assert!((after[0].x - before[0].x - 0.1).abs() < 1e-3);
        assert!((after[0].y - before[0].y - 0.2).abs() < 1e-3);
        assert_eq!(after[1].text, "Second");
        assert!((after[1].x - before[1].x).abs() < 1e-3 && (after[1].y - before[1].y).abs() < 1e-3);
        assert!((after[2].x - before[2].x + 0.1).abs() < 1e-3);
    }

    #[test]
    fn removes_and_keeps_following_text() {
        // The second string starts where the first one ends.
        let (mut d, p) = doc("BT /F1 20 Tf 30 300 Td (Left) Tj [-3000 (Right)] TJ ET");
        let before = elements(&d, p, FRAME);
        let gone = |i| ElementEdit {
            i,
            gone: true,
            ..Default::default()
        };
        let n = before.len();
        apply(&mut d, p, FRAME, &[gone(0)]).unwrap();
        let after = elements(&d, p, FRAME);
        assert_eq!(after.len(), n - 1);
    }

    #[test]
    fn turned_pages_map_both_ways() {
        for turn in [0, 90, 180, 270] {
            let f = Frame { turn, ..FRAME };
            let (ux, uy) = f.delta(0.1, 0.25);
            let a = f.to_shown(50.0, 60.0);
            let b = f.to_shown(50.0 + ux, 60.0 + uy);
            assert!((b.0 - a.0 - 0.1).abs() < 1e-9 && (b.1 - a.1 - 0.25).abs() < 1e-9);
        }
    }
}
