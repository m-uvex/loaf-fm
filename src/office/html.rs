//! Rich text the viewers show, limited to what Qt's rich text understands.

/// How a run of text looks. None means "as in the style below it".
#[derive(Default, Clone, Debug, PartialEq)]
pub struct Look {
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    pub underline: Option<bool>,
    pub strike: Option<bool>,
    pub caps: Option<bool>,
    /// Pixels.
    pub size: Option<f64>,
    pub color: Option<String>,
    pub back: Option<String>,
    pub font: Option<String>,
    /// "super" or "sub"
    pub raised: Option<&'static str>,
}

impl Look {
    /// This look with everything `over` sets on top.
    pub fn with(&self, over: &Look) -> Look {
        Look {
            bold: over.bold.or(self.bold),
            italic: over.italic.or(self.italic),
            underline: over.underline.or(self.underline),
            strike: over.strike.or(self.strike),
            caps: over.caps.or(self.caps),
            size: over.size.or(self.size),
            color: over.color.clone().or_else(|| self.color.clone()),
            back: over.back.clone().or_else(|| self.back.clone()),
            font: over.font.clone().or_else(|| self.font.clone()),
            raised: over.raised.or(self.raised),
        }
    }
}

/// How a paragraph is laid out; lengths in pixels.
#[derive(Default, Clone, Debug)]
pub struct Para {
    pub align: Option<&'static str>,
    pub left: Option<f64>,
    pub right: Option<f64>,
    /// First line, relative to `left`; negative hangs.
    pub first: Option<f64>,
    pub before: Option<f64>,
    pub after: Option<f64>,
    /// Percent of the normal line height.
    pub line: Option<f64>,
    pub back: Option<String>,
}

impl Para {
    pub fn with(&self, over: &Para) -> Para {
        Para {
            align: over.align.or(self.align),
            left: over.left.or(self.left),
            right: over.right.or(self.right),
            first: over.first.or(self.first),
            before: over.before.or(self.before),
            after: over.after.or(self.after),
            line: over.line.or(self.line),
            back: over.back.clone().or_else(|| self.back.clone()),
        }
    }

    pub fn wrap(&self, inner: &str, look: &Look) -> String {
        let mut css = format!(
            "white-space:pre-wrap;margin:{:.0}px {:.0}px {:.0}px {:.0}px;text-indent:{:.0}px",
            self.before.unwrap_or(0.0).max(0.0),
            self.right.unwrap_or(0.0).max(0.0),
            self.after.unwrap_or(0.0).max(0.0),
            self.left.unwrap_or(0.0).max(0.0),
            self.first.unwrap_or(0.0)
        );
        if let Some(l) = self.line {
            css.push_str(&format!(";line-height:{:.0}%", l.clamp(60.0, 400.0)));
        }
        if let Some(b) = &self.back {
            css.push_str(&format!(";background-color:{b}"));
        }
        let body = if inner.is_empty() {
            span("\u{a0}", look, None)
        } else {
            inner.to_string()
        };
        format!(
            "<p align=\"{}\" style=\"{css}\">{body}</p>",
            self.align.unwrap_or("left")
        )
    }
}

pub fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\n' => out.push_str("<br/>"),
            c => out.push(c),
        }
    }
    out
}

pub fn span(text: &str, look: &Look, link: Option<&str>) -> String {
    if text.is_empty() {
        return String::new();
    }
    let mut css = String::new();
    let on = |v: Option<bool>| v == Some(true);
    if on(look.bold) {
        css.push_str("font-weight:700;");
    }
    if on(look.italic) {
        css.push_str("font-style:italic;");
    }
    match (on(look.underline) || link.is_some(), on(look.strike)) {
        (true, true) => css.push_str("text-decoration:underline line-through;"),
        (true, false) => css.push_str("text-decoration:underline;"),
        (false, true) => css.push_str("text-decoration:line-through;"),
        _ => {}
    }
    if let Some(s) = look.size {
        css.push_str(&format!("font-size:{:.0}px;", s.clamp(1.0, 2000.0)));
    }
    if let Some(c) = &look.color {
        css.push_str(&format!("color:{c};"));
    }
    if let Some(c) = &look.back {
        css.push_str(&format!("background-color:{c};"));
    }
    if let Some(f) = &look.font {
        let f: String = f.chars().filter(|c| !"'\"<>&;".contains(*c)).collect();
        css.push_str(&format!("font-family:'{f}';"));
    }
    if let Some(r) = look.raised {
        css.push_str(&format!("vertical-align:{r};"));
    }
    let text = if on(look.caps) {
        text.to_uppercase()
    } else {
        text.to_string()
    };
    let inner = format!("<span style=\"{css}\">{}</span>", escape(&text));
    match link {
        Some(l) => format!("<a href=\"{}\">{inner}</a>", escape(l)),
        None => inner,
    }
}

pub fn image(url: &str, w: f64, h: f64) -> String {
    if w >= 1.0 && h >= 1.0 {
        format!(
            "<img src=\"{}\" width=\"{w:.0}\" height=\"{h:.0}\"/>",
            escape(url)
        )
    } else {
        format!("<img src=\"{}\"/>", escape(url))
    }
}

/// A colour written as six hex digits, "#rrggbb" out.
pub fn hex(s: &str) -> Option<String> {
    let s = s.trim_start_matches('#');
    (s.len() == 6 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .then(|| format!("#{}", s.to_ascii_lowercase()))
}

/// Number of a list item: "decimal", "lowerLetter", "upperRoman" and so on.
pub fn list_number(n: i64, format: &str) -> String {
    let n = n.max(0);
    let lower = format.starts_with("lower")
        || format.starts_with("alphaLc")
        || format.starts_with("romanLc");
    let s = if format.contains("etter") || format.starts_with("alpha") {
        // a..z, then aa..zz as Word does.
        let letter = (b'A' + ((n.max(1) - 1) % 26) as u8) as char;
        letter
            .to_string()
            .repeat((((n.max(1) - 1) / 26 + 1) as usize).min(8))
    } else if format.to_ascii_lowercase().contains("roman") {
        roman(n)
    } else if format == "decimalZero" {
        return format!("{n:02}");
    } else {
        return n.to_string();
    };
    if lower {
        s.to_lowercase()
    } else {
        s
    }
}

fn roman(mut n: i64) -> String {
    if !(1..4000).contains(&n) {
        return n.to_string();
    }
    let mut out = String::new();
    for (v, s) in [
        (1000, "M"),
        (900, "CM"),
        (500, "D"),
        (400, "CD"),
        (100, "C"),
        (90, "XC"),
        (50, "L"),
        (40, "XL"),
        (10, "X"),
        (9, "IX"),
        (5, "V"),
        (4, "IV"),
        (1, "I"),
    ] {
        while n >= v {
            out.push_str(s);
            n -= v;
        }
    }
    out
}

/// Bullets drawn with symbol fonts sit in private code points nothing else has.
pub fn bullet(s: &str) -> String {
    let c = s.chars().next().unwrap_or('•');
    match c {
        '\u{f0a7}' | '§' => "▪".into(),
        '\u{f0d8}' | '\u{f0e0}' => "➢".into(),
        '\u{f0fc}' => "✓".into(),
        '\u{e000}'..='\u{f8ff}' | '·' => "•".into(),
        'o' if s.len() == 1 => "◦".into(),
        _ => s.to_string(),
    }
}

/// Collects blocks into pages. Very long pages are cut, since one huge piece
/// of rich text takes seconds to lay out.
#[derive(Default)]
pub struct Pages {
    done: Vec<String>,
    page: String,
    blocks: usize,
}

const MAX_BLOCKS: usize = 400;

impl Pages {
    pub fn add(&mut self, block: &str) {
        if self.blocks >= MAX_BLOCKS {
            self.next();
        }
        self.page.push_str(block);
        self.blocks += 1;
    }

    pub fn next(&mut self) {
        if self.blocks > 0 {
            self.done.push(std::mem::take(&mut self.page));
            self.blocks = 0;
        }
    }

    pub fn finish(mut self) -> Vec<String> {
        self.next();
        if self.done.is_empty() {
            self.done.push(String::new());
        }
        self.done
    }
}

/// One table cell for `table`.
#[derive(Default)]
pub struct Cell {
    pub html: String,
    pub cols: usize,
    pub rows: usize,
    pub width: f64,
    pub back: Option<String>,
    pub valign: &'static str,
}

pub fn table(rows: &[Vec<Cell>], width: f64, border: Option<&str>) -> String {
    let mut out = format!(
        "<table width=\"{width:.0}\" cellspacing=\"0\" cellpadding=\"6\" style=\"border-collapse:collapse;{}\">",
        border
            .map(|b| format!("border:1px solid {b};"))
            .unwrap_or_default()
    );
    for row in rows {
        out.push_str("<tr>");
        for c in row {
            out.push_str(&format!(
                "<td colspan=\"{}\" rowspan=\"{}\" width=\"{:.0}\" valign=\"{}\"{} style=\"{}\">{}</td>",
                c.cols.max(1),
                c.rows.max(1),
                c.width,
                if c.valign.is_empty() { "top" } else { c.valign },
                c.back
                    .as_ref()
                    .map(|b| format!(" bgcolor=\"{b}\""))
                    .unwrap_or_default(),
                border
                    .map(|b| format!("border:1px solid {b};"))
                    .unwrap_or_default(),
                c.html
            ));
        }
        out.push_str("</tr>");
    }
    out.push_str("</table>");
    out
}
