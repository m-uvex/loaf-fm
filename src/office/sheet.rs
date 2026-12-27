//! Excel workbooks, and the grid both spreadsheet formats are shown in.

use serde::Serialize;
use std::collections::HashMap;

use super::html;
use super::xml::Node;
use super::{Office, Package};

/// Past this a sheet is cut, with a note. The grid is sent whole to the view.
pub const MAX_CELLS: usize = 200_000;
pub const MAX_ROWS: usize = 50_000;
pub const MAX_COLS: usize = 1_000;
/// Width of a column that doesn't set one.
pub const NORMAL_WIDTH: f64 = 80.0;

#[derive(Serialize, Default, Debug)]
pub struct Sheet {
    pub name: String,
    /// Column widths in pixels; shorter than `columns` when the rest are normal.
    pub widths: Vec<f64>,
    pub columns: usize,
    /// Rows from the top, empty ones included.
    pub rows: Vec<Vec<Cell>>,
}

fn is_one(n: &usize) -> bool {
    *n <= 1
}

/// Short names: a sheet can have a hundred thousand of these.
#[derive(Serialize, Default, Debug, Clone)]
pub struct Cell {
    /// Column.
    pub c: usize,
    /// Shown text.
    pub t: String,
    /// "right" or "center"; left when empty.
    #[serde(rename = "a", skip_serializing_if = "str::is_empty")]
    pub align: &'static str,
    #[serde(rename = "b", skip_serializing_if = "std::ops::Not::not")]
    pub bold: bool,
    #[serde(rename = "i", skip_serializing_if = "std::ops::Not::not")]
    pub italic: bool,
    #[serde(rename = "k", skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    #[serde(rename = "g", skip_serializing_if = "Option::is_none")]
    pub back: Option<String>,
    #[serde(rename = "f", skip_serializing_if = "Option::is_none")]
    pub formula: Option<String>,
    /// Columns a merged cell covers.
    #[serde(rename = "w", skip_serializing_if = "is_one")]
    pub span: usize,
}

/// Drops empty rows and columns at the end.
pub fn finish(name: String, widths: Vec<f64>, mut rows: Vec<Vec<Cell>>) -> Sheet {
    while rows.last().is_some_and(|r| r.is_empty()) {
        rows.pop();
    }
    let columns = rows
        .iter()
        .flatten()
        .map(|c| c.c + c.span.max(1))
        .max()
        .unwrap_or(0);
    Sheet {
        name,
        widths,
        columns,
        rows,
    }
}

/// "BC12" to (column, row), both from zero.
fn cell_ref(s: &str) -> Option<(usize, usize)> {
    let s = s.replace('$', "");
    let split = s.find(|c: char| c.is_ascii_digit())?;
    let col = s[..split]
        .bytes()
        .try_fold(0usize, |n, b| {
            b.is_ascii_alphabetic()
                .then(|| n.checked_mul(26)?.checked_add((b & 31) as usize))
                .flatten()
        })?
        .checked_sub(1)?;
    Some((col, s[split..].parse::<usize>().ok()?.checked_sub(1)?))
}

/// Days since 1970-01-01 to (year, month, day).
fn civil(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

const MONTHS: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];
const DAYS: [&str; 7] = [
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
    "Monday",
    "Tuesday",
    "Wednesday",
];

fn builtin_format(id: u32) -> &'static str {
    match id {
        1 => "0",
        2 => "0.00",
        3 | 37 | 38 => "#,##0",
        4 | 39 | 40 => "#,##0.00",
        9 => "0%",
        10 => "0.00%",
        11 | 48 => "0.00E+00",
        14 => "yyyy-mm-dd",
        15 => "d-mmm-yy",
        16 => "d-mmm",
        17 => "mmm-yy",
        18 => "h:mm AM/PM",
        19 => "h:mm:ss AM/PM",
        20 => "h:mm",
        21 => "h:mm:ss",
        22 => "yyyy-mm-dd h:mm",
        45 => "mm:ss",
        46 => "[h]:mm:ss",
        47 => "mm:ss.0",
        _ => "General",
    }
}

#[derive(Debug, PartialEq, Clone)]
enum Piece {
    Text(String),
    /// A run of one format letter: digits, date parts, "%".
    Code(String),
}

/// Splits one section of a number format into literal text and codes.
fn pieces(section: &str) -> Vec<Piece> {
    let mut out = Vec::new();
    let text = |out: &mut Vec<Piece>, s: &str| {
        if let Some(Piece::Text(t)) = out.last_mut() {
            t.push_str(s);
        } else if !s.is_empty() {
            out.push(Piece::Text(s.to_string()));
        }
    };
    let c: Vec<char> = section.chars().collect();
    let mut i = 0;
    while i < c.len() {
        match c[i] {
            '"' => {
                let end = (i + 1..c.len()).find(|&k| c[k] == '"').unwrap_or(c.len());
                text(&mut out, &c[i + 1..end].iter().collect::<String>());
                i = end + 1;
            }
            '\\' => {
                if let Some(n) = c.get(i + 1) {
                    text(&mut out, &n.to_string());
                }
                i += 2;
            }
            // Room as wide as the next character; repeat the next character.
            '_' => {
                text(&mut out, " ");
                i += 2;
            }
            '*' => i += 2,
            '[' => {
                let end = (i..c.len()).find(|&k| c[k] == ']').unwrap_or(c.len());
                let inner: String = c[i + 1..end.max(i + 1)].iter().collect();
                if let Some(cur) = inner.strip_prefix('$') {
                    text(&mut out, cur.split('-').next().unwrap_or(""));
                } else if inner.eq_ignore_ascii_case("h") || inner.eq_ignore_ascii_case("hh") {
                    out.push(Piece::Code("[h]".into()));
                }
                i = end + 1;
            }
            '0' | '#' | '?' => {
                let end = (i..c.len())
                    .find(|&k| !matches!(c[k], '0' | '#' | '?' | '.' | ','))
                    .unwrap_or(c.len());
                out.push(Piece::Code(c[i..end].iter().collect()));
                i = end;
            }
            '%' | '@' => {
                out.push(Piece::Code(c[i].to_string()));
                i += 1;
            }
            'E' if matches!(c.get(i + 1), Some('+' | '-')) => {
                let end = (i + 2..c.len()).find(|&k| c[k] != '0').unwrap_or(c.len());
                out.push(Piece::Code("E".into()));
                i = end;
            }
            'A' | 'a'
                if c[i..]
                    .iter()
                    .take(5)
                    .collect::<String>()
                    .eq_ignore_ascii_case("am/pm") =>
            {
                out.push(Piece::Code("ampm".into()));
                i += 5;
            }
            l if "ymdhsYMDHS".contains(l) => {
                let l = l.to_ascii_lowercase();
                let end = (i..c.len())
                    .find(|&k| c[k].to_ascii_lowercase() != l)
                    .unwrap_or(c.len());
                out.push(Piece::Code(l.to_string().repeat(end - i)));
                i = end;
            }
            other => {
                text(&mut out, &other.to_string());
                i += 1;
            }
        }
    }
    out
}

fn general(v: f64) -> String {
    if v == v.trunc() && v.abs() < 1e15 {
        return format!("{v:.0}");
    }
    if v != 0.0 && !(1e-5..1e15).contains(&v.abs()) {
        return format!("{v:.5e}").replace('e', "E");
    }
    let digits = (10 - v.abs().log10().floor().max(0.0) as i32).clamp(0, 10) as usize;
    let s = format!("{v:.digits$}");
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

fn number(v: f64, code: &str) -> String {
    let (whole, frac) = code.split_once('.').unwrap_or((code, ""));
    // Commas after the last digit divide by a thousand each.
    let scale = whole.len() - whole.trim_end_matches(',').len();
    let v = v / 1000f64.powi(scale as i32);
    let max = frac.chars().filter(|c| "0#?".contains(*c)).count().min(15);
    let min = frac.chars().filter(|c| *c == '0').count();
    let s = format!("{:.max$}", v.abs());
    let (int, dec) = s.split_once('.').unwrap_or((&s, ""));
    let mut dec = dec.to_string();
    while dec.len() > min && dec.ends_with('0') {
        dec.pop();
    }
    let digits = whole.chars().filter(|c| *c == '0').count();
    let mut int = format!("{int:0>digits$}");
    if digits == 0 && int == "0" && !dec.is_empty() {
        int.clear();
    }
    if whole.trim_end_matches(',').contains(',') {
        let b = int.as_bytes();
        let mut grouped = String::new();
        for (i, c) in b.iter().enumerate() {
            if i > 0 && (b.len() - i) % 3 == 0 {
                grouped.push(',');
            }
            grouped.push(*c as char);
        }
        int = grouped;
    }
    if dec.is_empty() {
        int
    } else {
        format!("{int}.{dec}")
    }
}

fn date(serial: f64, parts: &[Piece], from_1904: bool) -> String {
    let serial = if from_1904 { serial + 1462.0 } else { serial };
    let tenths = (serial * 864_000.0).round() as i64;
    let mut day = tenths.div_euclid(864_000);
    let secs = tenths.rem_euclid(864_000) / 10;
    // Excel believes 1900 was a leap year.
    if day < 60 {
        day += 1;
    }
    let unix = day - 25_569;
    let (y, m, d) = civil(unix);
    let (h, min, s) = (secs / 3600, secs / 60 % 60, secs % 60);
    let twelve = parts.contains(&Piece::Code("ampm".into()));
    let hour = if twelve { (h + 11) % 12 + 1 } else { h };
    let codes: Vec<&str> = parts
        .iter()
        .filter_map(|p| match p {
            Piece::Code(c) => Some(c.as_str()),
            _ => None,
        })
        .collect();
    let mut at = 0usize;
    let mut out = String::new();
    for p in parts {
        let c = match p {
            Piece::Text(t) => {
                out.push_str(t);
                continue;
            }
            Piece::Code(c) => c.as_str(),
        };
        let before = at.checked_sub(1).map(|i| codes[i]).unwrap_or("");
        let after = codes.get(at + 1).copied().unwrap_or("");
        at += 1;
        // "m" is minutes next to hours or seconds.
        let minutes = c.starts_with('m')
            && c.len() <= 2
            && (before.starts_with('h') || before == "[h]" || after.starts_with('s'));
        let month = MONTHS[(m.clamp(1, 12) - 1) as usize];
        let weekday = DAYS[unix.rem_euclid(7) as usize];
        out.push_str(&match c {
            "yy" | "y" => format!("{:02}", y.rem_euclid(100)),
            _ if c.starts_with('y') => format!("{y:04}"),
            "m" if minutes => min.to_string(),
            "mm" if minutes => format!("{min:02}"),
            "m" => m.to_string(),
            "mm" => format!("{m:02}"),
            "mmm" => month[..3].to_string(),
            _ if c.starts_with('m') => month.to_string(),
            "d" => d.to_string(),
            "dd" => format!("{d:02}"),
            "ddd" => weekday[..3].to_string(),
            _ if c.starts_with('d') => weekday.to_string(),
            "h" => hour.to_string(),
            "[h]" => (serial * 24.0 + 1e-9).floor().to_string(),
            _ if c.starts_with('h') => format!("{hour:02}"),
            "s" => s.to_string(),
            _ if c.starts_with('s') => format!("{s:02}"),
            "ampm" => if h < 12 { "AM" } else { "PM" }.to_string(),
            _ => String::new(),
        });
    }
    out
}

/// A number as its cell format shows it.
fn shown(v: f64, format: &str, from_1904: bool) -> String {
    let sections: Vec<&str> = split_sections(format);
    let (section, v) = match sections.len() {
        0 | 1 => (format, v),
        2 if v < 0.0 => (sections[1], v.abs()),
        n if n >= 3 && v == 0.0 => (sections[2], v),
        n if n >= 3 && v < 0.0 => (sections[1], v.abs()),
        _ => (sections[0], v),
    };
    if section.trim().is_empty() || section.to_ascii_lowercase().contains("general") {
        return general(v);
    }
    let parts = pieces(section);
    let code = |p: &Piece, set: &str| matches!(p, Piece::Code(c) if set.contains(c.chars().next().unwrap_or(' ')));
    if parts.iter().any(|p| code(p, "ymdhs[")) {
        return date(v, &parts, from_1904);
    }
    if parts.contains(&Piece::Code("E".into())) {
        return format!("{v:.2e}").replace('e', "E");
    }
    let v = if parts.contains(&Piece::Code("%".into())) {
        v * 100.0
    } else {
        v
    };
    let mut out = String::new();
    let mut done = false;
    for p in &parts {
        match p {
            Piece::Text(t) => out.push_str(t),
            Piece::Code(c) if c == "%" => out.push('%'),
            Piece::Code(c) if c == "@" => out.push_str(&general(v)),
            Piece::Code(c) if !done => {
                out.push_str(&number(v, c));
                done = true;
            }
            _ => {}
        }
    }
    // No minus in front of something that rounded to zero.
    let zero = !out.bytes().any(|b| (b'1'..=b'9').contains(&b));
    let out = out.trim();
    if v < 0.0 && !zero {
        format!("-{out}")
    } else {
        out.to_string()
    }
}

/// The sections of a format, split at ';' outside of quotes.
fn split_sections(f: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let (mut from, mut quoted, mut escaped) = (0, false, false);
    for (i, c) in f.char_indices() {
        match c {
            _ if escaped => escaped = false,
            '\\' => escaped = true,
            '"' => quoted = !quoted,
            ';' if !quoted => {
                out.push(&f[from..i]);
                from = i + 1;
            }
            _ => {}
        }
    }
    out.push(&f[from..]);
    out
}

#[derive(Default, Clone)]
struct Format {
    code: String,
    bold: bool,
    italic: bool,
    color: Option<String>,
    back: Option<String>,
    align: &'static str,
}

/// Colours written as ARGB, or by theme number.
fn color(n: Option<&Node>, theme: &[String]) -> Option<String> {
    let n = n?;
    if let Some(rgb) = n.attr("rgb") {
        return html::hex(rgb.get(rgb.len().checked_sub(6)?..)?);
    }
    let base = theme.get(n.num("theme")? as usize)?;
    let tint = n.num("tint").unwrap_or(0.0);
    let mut out = String::from("#");
    for i in 0..3 {
        let v = i64::from_str_radix(base.get(1 + i * 2..3 + i * 2)?, 16).ok()? as f64;
        let v = if tint < 0.0 {
            v * (1.0 + tint)
        } else {
            v + (255.0 - v) * tint
        };
        out.push_str(&format!("{:02x}", v.round().clamp(0.0, 255.0) as u8));
    }
    Some(out)
}

fn formats(pack: &Package) -> Vec<Format> {
    let Some(x) = pack.xml("xl/styles.xml") else {
        return Vec::new();
    };
    // Excel numbers the theme colours light first.
    let theme: Vec<String> = pack
        .xml("xl/theme/theme1.xml")
        .and_then(|t| {
            let s = t.find("clrScheme")?;
            let get = |n: &str| {
                let c = s.kid(n)?.kids.first()?;
                html::hex(c.attr("lastClr").or_else(|| c.attr("val"))?)
            };
            [
                "lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5",
                "accent6", "hlink", "folHlink",
            ]
            .into_iter()
            .map(get)
            .collect()
        })
        .unwrap_or_default();
    let codes: HashMap<u32, &str> = x
        .kid("numFmts")
        .map(|n| {
            n.all("numFmt")
                .filter_map(|f| Some((f.num("numFmtId")? as u32, f.attr("formatCode")?)))
                .collect()
        })
        .unwrap_or_default();
    let fonts: Vec<&Node> = x
        .kid("fonts")
        .map(|n| n.all("font").collect())
        .unwrap_or_default();
    let fills: Vec<&Node> = x
        .kid("fills")
        .map(|n| n.all("fill").collect())
        .unwrap_or_default();
    let on = |f: Option<&&Node>, t: &str| {
        f.and_then(|f| f.kid(t))
            .is_some_and(|b| b.attr("val") != Some("0"))
    };
    let Some(cells) = x.kid("cellXfs") else {
        return Vec::new();
    };
    cells
        .all("xf")
        .map(|xf| {
            let id = xf.num("numFmtId").unwrap_or(0.0) as u32;
            let font = xf.num("fontId").and_then(|i| fonts.get(i as usize));
            let fill = xf
                .num("fillId")
                .and_then(|i| fills.get(i as usize))
                .and_then(|f| f.kid("patternFill"))
                .filter(|p| p.attr("patternType") == Some("solid"));
            Format {
                code: codes
                    .get(&id)
                    .copied()
                    .unwrap_or_else(|| builtin_format(id))
                    .to_string(),
                bold: on(font, "b"),
                italic: on(font, "i"),
                // The default text colour follows the app's theme.
                color: font
                    .and_then(|f| f.kid("color"))
                    .filter(|c| c.attr("theme") != Some("1"))
                    .and_then(|c| color(Some(c), &theme))
                    .filter(|c| c != "#000000"),
                back: color(fill.and_then(|f| f.kid("fgColor")), &theme),
                align: match xf.kid("alignment").and_then(|a| a.attr("horizontal")) {
                    Some("center" | "centerContinuous") => "center",
                    Some("right") => "right",
                    Some("left") => "left",
                    _ => "",
                },
            }
        })
        .collect()
}

/// Text of a shared or inline string, without its phonetic hints.
fn rich(n: &Node) -> String {
    n.kids
        .iter()
        .map(|k| match k.tag() {
            "t" => k.all_text(),
            "r" => k.kid("t").map(|t| t.all_text()).unwrap_or_default(),
            _ => String::new(),
        })
        .collect()
}

pub fn read_xlsx(pack: &Package) -> Result<Office, String> {
    let book = pack.xml("xl/workbook.xml").ok_or("This file is damaged.")?;
    let rels = pack.rels("xl/workbook.xml");
    let from_1904 = matches!(
        book.kid("workbookPr").and_then(|p| p.attr("date1904")),
        Some("1" | "true")
    );
    let strings: Vec<String> = pack
        .xml("xl/sharedStrings.xml")
        .map(|x| x.all("si").map(rich).collect())
        .unwrap_or_default();
    let formats = formats(pack);
    let mut out = Office {
        kind: "sheet".into(),
        ..Default::default()
    };
    let mut budget = MAX_CELLS;
    for s in book
        .kid("sheets")
        .map(|s| s.all("sheet"))
        .into_iter()
        .flatten()
    {
        if s.attr("state").is_some_and(|v| v != "visible") {
            continue;
        }
        let name = s.attr("name").unwrap_or("").to_string();
        let Some(x) = s
            .attr("r:id")
            .and_then(|id| rels.get(id))
            .filter(|r| r.kind == "worksheet")
            .and_then(|r| pack.xml(&r.target))
        else {
            continue;
        };
        let (sheet, cut) = read_sheet(name, &x, &strings, &formats, from_1904, &mut budget);
        out.truncated |= cut;
        out.sheets.push(sheet);
    }
    if out.sheets.is_empty() {
        return Err("This workbook has no sheets to show.".into());
    }
    Ok(out)
}

fn read_sheet(
    name: String,
    x: &Node,
    strings: &[String],
    formats: &[Format],
    from_1904: bool,
    budget: &mut usize,
) -> (Sheet, bool) {
    // Excel widths count characters of the default font, 7 pixels each.
    let mut widths: Vec<f64> = Vec::new();
    for c in x.kid("cols").map(|c| c.all("col")).into_iter().flatten() {
        let (Some(a), Some(b)) = (c.num("min"), c.num("max")) else {
            continue;
        };
        let w = if matches!(c.attr("hidden"), Some("1" | "true")) {
            0.0
        } else {
            (c.num("width").unwrap_or(9.0) * 7.0 + 5.0).clamp(12.0, 800.0)
        };
        let (a, b) = ((a as usize).max(1) - 1, (b as usize).min(MAX_COLS));
        if widths.len() < b {
            widths.resize(b, NORMAL_WIDTH);
        }
        for slot in widths.iter_mut().take(b).skip(a) {
            *slot = w;
        }
    }
    let merges: HashMap<(usize, usize), usize> = x
        .kid("mergeCells")
        .map(|m| {
            m.all("mergeCell")
                .filter_map(|c| {
                    let (a, b) = c.attr("ref")?.split_once(':')?;
                    let (a, b) = (cell_ref(a)?, cell_ref(b)?);
                    Some((a, (b.0 + 1).saturating_sub(a.0).min(MAX_COLS)))
                })
                .collect()
        })
        .unwrap_or_default();
    let mut rows: Vec<Vec<Cell>> = Vec::new();
    let mut cut = false;
    for r in x
        .kid("sheetData")
        .map(|d| d.all("row"))
        .into_iter()
        .flatten()
    {
        let at = r
            .num("r")
            .map(|n| (n as usize).max(1) - 1)
            .unwrap_or(rows.len());
        if at >= MAX_ROWS || *budget == 0 {
            cut = true;
            break;
        }
        while rows.len() <= at {
            rows.push(Vec::new());
        }
        let mut next = 0;
        for c in r.all("c") {
            let col = c
                .attr("r")
                .and_then(cell_ref)
                .map(|(c, _)| c)
                .unwrap_or(next);
            next = col + 1;
            if col >= MAX_COLS || *budget == 0 {
                cut = true;
                break;
            }
            let f = c
                .num("s")
                .and_then(|i| formats.get(i as usize))
                .cloned()
                .unwrap_or_default();
            let raw = c.kid("v").map(|v| v.all_text()).unwrap_or_default();
            let mut align = "";
            let text = match c.attr("t") {
                Some("s") => raw
                    .trim()
                    .parse::<usize>()
                    .ok()
                    .and_then(|i| strings.get(i))
                    .cloned()
                    .unwrap_or_default(),
                Some("inlineStr") => c.kid("is").map(rich).unwrap_or_default(),
                Some("str") => raw,
                Some("b") => {
                    align = "center";
                    if raw.trim() == "1" { "TRUE" } else { "FALSE" }.into()
                }
                Some("e") => {
                    align = "center";
                    raw
                }
                _ => match raw.trim().parse::<f64>() {
                    Ok(v) => {
                        align = "right";
                        shown(v, &f.code, from_1904)
                    }
                    Err(_) => raw,
                },
            };
            let span = merges.get(&(col, at)).copied().unwrap_or(1);
            if text.is_empty() && f.back.is_none() && span <= 1 {
                continue;
            }
            *budget -= 1;
            rows[at].push(Cell {
                c: col,
                t: text,
                align: if f.align.is_empty() { align } else { f.align },
                bold: f.bold,
                italic: f.italic,
                color: f.color,
                back: f.back,
                formula: c
                    .kid("f")
                    .map(|f| f.all_text())
                    .filter(|f| !f.is_empty())
                    .map(|f| format!("={f}")),
                span,
            });
        }
    }
    (finish(name, widths, rows), cut)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_follow_their_format() {
        for (v, f, want) in [
            (1234.5, "General", "1234.5"),
            (0.1 + 0.2, "General", "0.3"),
            (1234567.0, "#,##0", "1,234,567"),
            (-1234.567, "#,##0.00", "-1,234.57"),
            (0.256, "0.0%", "25.6%"),
            (12.0, "[$₺-41F]#,##0.00", "₺12.00"),
            (-5.0, "0;(0)", "(5)"),
            (0.0, "0;-0;\"none\"", "none"),
            (7.0, "000", "007"),
            (3.0, "0\" kg\"", "3 kg"),
            (45000.0, "dd.mm.yyyy", "15.03.2023"),
            (45000.5, "yyyy-mm-dd hh:mm", "2023-03-15 12:00"),
            (0.75, "h:mm AM/PM", "6:00 PM"),
            (1.5, "[h]:mm", "36:00"),
            (45000.0, "dddd d mmmm", "Wednesday 15 March"),
            (-0.001, "0.00", "0.00"),
        ] {
            assert_eq!(shown(v, f, false), want, "{v} as {f}");
        }
    }

    #[test]
    fn cell_references() {
        assert_eq!(cell_ref("A1"), Some((0, 0)));
        assert_eq!(cell_ref("$BC$12"), Some((54, 11)));
        assert_eq!(cell_ref("12"), None);
        assert_eq!(cell_ref("A0"), None);
    }
}
