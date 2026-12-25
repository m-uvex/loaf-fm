//! RTF documents: text with its basic formatting. Tables become tabbed lines.

use super::html::{self, Look, Pages, Para};
use super::Office;

#[derive(Clone, Default)]
struct State {
    look: Look,
    para: Para,
    skip: bool,
    /// Characters to drop after a \u escape.
    fallback: usize,
}

/// Single byte code pages; Windows-1252, or 1254 for Turkish.
fn from_byte(b: u8, page: i32) -> char {
    if page == 1254 {
        if let Some(c) = match b {
            0xd0 => Some('Ğ'),
            0xdd => Some('İ'),
            0xde => Some('Ş'),
            0xf0 => Some('ğ'),
            0xfd => Some('ı'),
            0xfe => Some('ş'),
            _ => None,
        } {
            return c;
        }
    }
    const HIGH: [char; 32] = [
        '€', '\u{81}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{8d}', 'Ž',
        '\u{8f}', '\u{90}', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{9d}',
        'ž', 'Ÿ',
    ];
    match b {
        0x80..=0x9f => HIGH[(b - 0x80) as usize],
        _ => b as char,
    }
}

struct Out {
    pages: Pages,
    line: String,
    text: String,
}

impl Out {
    fn flush(&mut self, look: &Look) {
        let t = std::mem::take(&mut self.text);
        self.line.push_str(&html::span(&t, look, None));
    }
    fn end_paragraph(&mut self, st: &State) {
        self.flush(&st.look);
        let line = std::mem::take(&mut self.line);
        self.pages.add(&st.para.wrap(&line, &st.look));
    }
}

pub fn read(d: &[u8]) -> Result<Office, String> {
    if !d.starts_with(b"{\\rtf") {
        return Err("This doesn't look like an RTF file.".into());
    }
    let mut out = Out {
        pages: Pages::default(),
        line: String::new(),
        text: String::new(),
    };
    let mut st = State {
        look: Look {
            size: Some(16.0),
            ..Default::default()
        },
        fallback: 1,
        ..Default::default()
    };
    let plain = st.look.clone();
    let mut stack: Vec<State> = Vec::new();
    let mut colors: Vec<Option<String>> = Vec::new();
    let mut in_colors = false;
    let mut rgb = [None::<u8>; 3];
    let mut page = 1252;
    let mut drop_chars = 0usize;
    let mut high: Option<u16> = None;
    let (mut width, mut margin) = (794.0, 96.0);
    let mut i = 0;
    while i < d.len() {
        let b = d[i];
        i += 1;
        match b {
            b'{' => {
                if stack.len() < 10_000 {
                    stack.push(st.clone());
                }
            }
            b'}' => {
                in_colors = false;
                if let Some(prev) = stack.pop() {
                    if !st.skip {
                        out.flush(&st.look);
                    }
                    st = prev;
                }
            }
            b'\r' | b'\n' => {}
            b'\\' => {
                let Some(&c) = d.get(i) else { break };
                if !c.is_ascii_alphabetic() {
                    i += 1;
                    let ch = match c {
                        b'\'' => {
                            let v = d
                                .get(i..i + 2)
                                .and_then(|h| std::str::from_utf8(h).ok())
                                .and_then(|h| u8::from_str_radix(h, 16).ok());
                            i += 2;
                            v.map(|v| from_byte(v, page))
                        }
                        b'~' => Some('\u{a0}'),
                        b'_' => Some('\u{2011}'),
                        b'\\' | b'{' | b'}' => Some(c as char),
                        b'*' => {
                            st.skip = true;
                            None
                        }
                        b'\n' | b'\r' if !st.skip => {
                            out.end_paragraph(&st);
                            None
                        }
                        _ => None,
                    };
                    if let Some(ch) = ch {
                        if drop_chars > 0 {
                            drop_chars -= 1;
                        } else if !st.skip {
                            out.text.push(ch);
                        }
                    }
                    continue;
                }
                let from = i;
                while d.get(i).is_some_and(|c| c.is_ascii_alphabetic()) {
                    i += 1;
                }
                let word = std::str::from_utf8(&d[from..i]).unwrap_or("");
                let nfrom = i;
                if d.get(i) == Some(&b'-') {
                    i += 1;
                }
                while d.get(i).is_some_and(|c| c.is_ascii_digit()) {
                    i += 1;
                }
                let n: Option<i32> = std::str::from_utf8(&d[nfrom..i])
                    .ok()
                    .and_then(|s| s.parse().ok());
                if d.get(i) == Some(&b' ') {
                    i += 1;
                }
                if word == "bin" {
                    i = i.saturating_add(n.unwrap_or(0).max(0) as usize);
                    continue;
                }
                match word {
                    "fonttbl" | "stylesheet" | "info" | "pict" | "header" | "footer"
                    | "headerl" | "headerr" | "footerl" | "footerr" | "listtable"
                    | "listoverridetable" | "generator" | "object" | "themedata" | "footnote"
                    | "xmlnstbl" => st.skip = true,
                    "colortbl" => {
                        st.skip = true;
                        in_colors = true;
                    }
                    "red" => rgb[0] = n.map(|v| v as u8),
                    "green" => rgb[1] = n.map(|v| v as u8),
                    "blue" => rgb[2] = n.map(|v| v as u8),
                    "ansicpg" => page = n.unwrap_or(1252),
                    "paperw" => width = n.unwrap_or(11906) as f64 / 15.0,
                    "margl" => margin = n.unwrap_or(1440) as f64 / 15.0,
                    _ if st.skip => {}
                    "par" | "row" | "sect" => out.end_paragraph(&st),
                    "page" => {
                        if !out.line.is_empty() || !out.text.is_empty() {
                            out.end_paragraph(&st);
                        }
                        out.pages.next();
                    }
                    "line" => out.text.push('\n'),
                    "tab" | "cell" => out.text.push('\t'),
                    "emdash" => out.text.push('—'),
                    "endash" => out.text.push('–'),
                    "bullet" => out.text.push('•'),
                    "lquote" => out.text.push('‘'),
                    "rquote" => out.text.push('’'),
                    "ldblquote" => out.text.push('“'),
                    "rdblquote" => out.text.push('”'),
                    "uc" => st.fallback = n.unwrap_or(1).clamp(0, 8) as usize,
                    "u" => {
                        let v = n.unwrap_or(63) as u16;
                        // Emoji come as two halves.
                        let c = match (high.take(), v) {
                            (Some(h), 0xdc00..=0xdfff) => char::from_u32(
                                0x10000 + ((h as u32 - 0xd800) << 10) + (v as u32 - 0xdc00),
                            ),
                            (_, 0xd800..=0xdbff) => {
                                high = Some(v);
                                None
                            }
                            _ => char::from_u32(v as u32),
                        };
                        out.text.extend(c);
                        drop_chars = st.fallback;
                    }
                    "pard" => st.para = Para::default(),
                    "qc" => st.para.align = Some("center"),
                    "qr" => st.para.align = Some("right"),
                    "qj" => st.para.align = Some("justify"),
                    "ql" => st.para.align = Some("left"),
                    "li" => st.para.left = n.map(|v| v as f64 / 15.0),
                    "fi" => st.para.first = n.map(|v| v as f64 / 15.0),
                    "sb" => st.para.before = n.map(|v| v as f64 / 15.0),
                    "sa" => st.para.after = n.map(|v| v as f64 / 15.0),
                    _ => {
                        let on = Some(n != Some(0));
                        let mut l = st.look.clone();
                        match word {
                            "plain" => l = plain.clone(),
                            "b" => l.bold = on,
                            "i" => l.italic = on,
                            "ul" => l.underline = on,
                            "ulnone" => l.underline = None,
                            "strike" => l.strike = on,
                            "caps" => l.caps = on,
                            "super" => l.raised = Some("super"),
                            "sub" => l.raised = Some("sub"),
                            "nosupersub" => l.raised = None,
                            "fs" => l.size = n.map(|v| v as f64 / 2.0 * 96.0 / 72.0),
                            "cf" => {
                                l.color = colors.get(n.unwrap_or(0) as usize).cloned().flatten()
                            }
                            "highlight" | "cb" | "chcbpat" => {
                                l.back = colors.get(n.unwrap_or(0) as usize).cloned().flatten()
                            }
                            _ => {}
                        }
                        if l != st.look {
                            out.flush(&st.look);
                            st.look = l;
                        }
                    }
                }
            }
            b';' if in_colors => {
                colors.push(match rgb {
                    [Some(r), Some(g), Some(b)] => Some(format!("#{r:02x}{g:02x}{b:02x}")),
                    _ => None,
                });
                rgb = [None; 3];
            }
            _ => {
                if drop_chars > 0 {
                    drop_chars -= 1;
                } else if !st.skip {
                    out.text.push(from_byte(b, page));
                }
            }
        }
    }
    out.flush(&st.look);
    if !out.line.is_empty() {
        out.end_paragraph(&st);
    }
    let width = width.clamp(200.0, 4000.0);
    Ok(Office {
        kind: "document".into(),
        page_width: width,
        margin: margin.clamp(16.0, width / 4.0),
        pages: out.pages.finish(),
        ..Default::default()
    })
}
