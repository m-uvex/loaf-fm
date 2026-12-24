//! Markdown to a list of blocks that `MarkdownView.qml` draws with Loaf's own
//! cards and shapes. Text inside a block becomes the small HTML subset Qt's
//! rich text understands, in the theme's colours. Raw HTML is dropped, apart
//! from the images and headings READMEs often wrap in it.

use serde::{Deserialize, Serialize};

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Options {
    pub muted: String,
    pub accent: String,
    pub code_bg: String,
    pub code_fg: String,
    pub mark_bg: String,
    pub mono: String,
}

#[derive(Serialize, Debug, PartialEq, Default)]
pub struct Item {
    pub depth: usize,
    /// "bullet", "number", "todo" or "done".
    pub kind: &'static str,
    pub label: String,
    pub html: String,
}

#[derive(Serialize, Debug, PartialEq)]
#[serde(tag = "t", rename_all = "lowercase")]
pub enum Block {
    Heading {
        level: usize,
        html: String,
    },
    Text {
        html: String,
    },
    Code {
        lang: String,
        text: String,
    },
    Table {
        align: Vec<&'static str>,
        head: Vec<String>,
        rows: Vec<Vec<String>>,
    },
    Quote {
        blocks: Vec<Block>,
    },
    Callout {
        kind: String,
        title: String,
        blocks: Vec<Block>,
    },
    List {
        items: Vec<Item>,
    },
    Image {
        src: String,
        alt: String,
    },
    Props {
        rows: Vec<(String, String)>,
    },
    Rule,
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Position of `needle` in `chars` at or after `from`.
fn find(chars: &[char], from: usize, needle: &str) -> Option<usize> {
    let n: Vec<char> = needle.chars().collect();
    (from..(chars.len() + 1).saturating_sub(n.len())).find(|&i| chars[i..i + n.len()] == n[..])
}

fn starts(chars: &[char], at: usize, needle: &str) -> bool {
    needle
        .chars()
        .enumerate()
        .all(|(k, c)| chars.get(at + k) == Some(&c))
}

fn text(chars: &[char]) -> String {
    chars.iter().collect()
}

/// `[label](url)` starting at the `[`: label, url and the index after it.
/// Brackets may nest, as in a badge that is an image inside a link.
fn link_at(chars: &[char], at: usize) -> Option<(String, String, usize)> {
    let mut depth = 0;
    let mut close = None;
    for (i, &c) in chars.iter().enumerate().skip(at) {
        match c {
            '[' => depth += 1,
            ']' => {
                depth -= 1;
                if depth == 0 {
                    close = Some(i);
                    break;
                }
            }
            _ => {}
        }
    }
    let close = close?;
    if chars.get(close + 1) != Some(&'(') {
        return None;
    }
    let mut depth = 0;
    let end = (close + 1..chars.len()).find(|&i| {
        match chars[i] {
            '(' => depth += 1,
            ')' => depth -= 1,
            _ => {}
        }
        depth == 0
    })?;
    let target = text(&chars[close + 2..end]);
    let url = target.split_whitespace().next().unwrap_or("");
    Some((
        text(&chars[at + 1..close]),
        url.trim_matches(|c| c == '<' || c == '>').to_string(),
        end + 1,
    ))
}

fn anchor(url: &str, label_html: &str, o: &Options) -> String {
    format!(
        "<a href=\"{}\" style=\"color:{};\">{}</a>",
        esc(url),
        o.accent,
        label_html
    )
}

/// Inline markup: code, links, images, bold, italic, strikethrough,
/// highlights, bare URLs and Obsidian's `[[note]]` links.
fn inline(s: &str, o: &Options) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        let ch = chars[i];
        let prev = if i > 0 { chars[i - 1] } else { ' ' };
        if ch == '\\' && chars.get(i + 1).is_some_and(|c| c.is_ascii_punctuation()) {
            out.push_str(&esc(&chars[i + 1].to_string()));
            i += 2;
            continue;
        }
        if ch == '\n' {
            out.push_str("<br>");
            i += 1;
            continue;
        }
        if ch == '`' {
            let ticks = chars[i..].iter().take_while(|&&c| c == '`').count();
            let fence = "`".repeat(ticks);
            if let Some(end) = find(&chars, i + ticks, &fence) {
                let code = text(&chars[i + ticks..end]);
                out.push_str(&format!(
                    "<span style=\"background-color:{}; color:{}; font-family:'{}';\">\u{2009}{}\u{2009}</span>",
                    o.code_bg,
                    o.code_fg,
                    o.mono,
                    esc(code.trim())
                ));
                i = end + ticks;
                continue;
            }
        }
        let embed = ch == '!' && chars.get(i + 1) == Some(&'[');
        let open = if embed { i + 1 } else { i };
        if starts(&chars, open, "[[") {
            if let Some(end) = find(&chars, open + 2, "]]") {
                let body = text(&chars[open + 2..end]);
                let (target, alias) = body.split_once('|').unwrap_or((&body, &body));
                let href = format!("obsidian://{}", target.replace(' ', "%20"));
                out.push_str(&anchor(&href, &esc(alias), o));
                i = end + 2;
                continue;
            }
        }
        if chars.get(open) == Some(&'[') {
            if let Some((label, url, end)) = link_at(&chars, open) {
                if embed {
                    let name = if label.is_empty() { "image" } else { &label };
                    out.push_str(&format!(
                        "<span style=\"color:{};\">{}</span>",
                        o.muted,
                        esc(name)
                    ));
                } else {
                    out.push_str(&anchor(&url, &inline(&label, o), o));
                }
                i = end;
                continue;
            }
        }
        if ch == 'h' && !prev.is_alphanumeric() {
            let len = chars[i..]
                .iter()
                .take_while(|c| !c.is_whitespace() && !matches!(c, '<' | '>' | '"' | ')' | ']'))
                .count();
            let url = text(&chars[i..i + len]);
            let url = url.trim_end_matches(['.', ',', ';', ':', '!', '?']);
            if url.len() > 10 && (url.starts_with("https://") || url.starts_with("http://")) {
                out.push_str(&anchor(url, &esc(url), o));
                i += url.chars().count();
                continue;
            }
        }
        if ch == '<' {
            if let Some(end) = find(&chars, i, ">") {
                let tag = text(&chars[i + 1..end]).to_lowercase();
                let name = tag.trim_start_matches('/');
                let name = name.split([' ', '/']).next().unwrap_or("");
                if tag.starts_with("http") || tag.starts_with("mailto:") {
                    let url = text(&chars[i + 1..end]);
                    out.push_str(&anchor(&url, &esc(&url), o));
                    i = end + 1;
                    continue;
                }
                if name == "br" {
                    out.push_str("<br>");
                } else if matches!(
                    name,
                    "b" | "i" | "s" | "u" | "strong" | "em" | "sub" | "sup"
                ) {
                    let slash = if tag.starts_with('/') { "/" } else { "" };
                    out.push_str(&format!("<{slash}{name}>"));
                }
                if tag.starts_with(|c: char| c == '/' || c == '!' || c.is_ascii_alphabetic()) {
                    i = end + 1;
                    continue;
                }
            }
        }
        let mut matched = false;
        for (mark, open, close) in [
            ("**", "<b>".to_string(), "</b>"),
            ("__", "<b>".to_string(), "</b>"),
            ("~~", "<s>".to_string(), "</s>"),
            (
                "==",
                format!("<span style=\"background-color:{};\">", o.mark_bg),
                "</span>",
            ),
        ] {
            if !starts(&chars, i, mark) || (mark == "__" && prev.is_alphanumeric()) {
                continue;
            }
            if let Some(end) = find(&chars, i + 2, mark).filter(|&e| e > i + 2) {
                // `***x***`: the bold closes on the last two marks.
                let end = if chars.get(end + 2) == Some(&ch) {
                    end + 1
                } else {
                    end
                };
                out.push_str(&open);
                out.push_str(&inline(&text(&chars[i + 2..end]), o));
                out.push_str(close);
                i = end + 2;
                matched = true;
                break;
            }
        }
        if matched {
            continue;
        }
        let italic = ch == '*' || (ch == '_' && !prev.is_alphanumeric());
        if italic && chars.get(i + 1).is_some_and(|c| !c.is_whitespace()) {
            let end = (i + 2..chars.len()).find(|&e| {
                chars[e] == ch
                    && !chars[e - 1].is_whitespace()
                    && (ch == '*' || !chars.get(e + 1).is_some_and(|c| c.is_alphanumeric()))
            });
            if let Some(end) = end {
                out.push_str(&format!("<i>{}</i>", inline(&text(&chars[i + 1..end]), o)));
                i = end + 1;
                continue;
            }
        }
        out.push_str(&esc(&ch.to_string()));
        i += 1;
    }
    out
}

fn attr(tag: &str, name: &str) -> Option<String> {
    let at = tag.find(&format!("{name}="))? + name.len() + 1;
    let quote = tag[at..]
        .chars()
        .next()
        .filter(|c| matches!(c, '"' | '\''))?;
    let rest = &tag[at + 1..];
    Some(rest[..rest.find(quote)?].to_string())
}

/// `<img>` tags in a line of raw HTML.
fn html_images(line: &str) -> Vec<Block> {
    line.split("<img")
        .skip(1)
        .filter_map(|part| {
            let tag = &part[..part.find('>').unwrap_or(part.len())];
            Some(Block::Image {
                src: attr(tag, "src")?,
                alt: attr(tag, "alt").unwrap_or_default(),
            })
        })
        .collect()
}

/// A line made only of Markdown images (possibly linked), as image blocks.
fn only_images(line: &str) -> Option<Vec<Block>> {
    let chars: Vec<char> = line.trim().chars().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i].is_whitespace() {
            i += 1;
            continue;
        }
        if starts(&chars, i, "![") {
            let (alt, src, end) = link_at(&chars, i + 1)?;
            out.push(Block::Image { src, alt });
            i = end;
        } else if starts(&chars, i, "[![") {
            let (inner, _, end) = link_at(&chars, i)?;
            out.extend(only_images(&inner)?);
            i = end;
        } else {
            return None;
        }
    }
    (!out.is_empty()).then_some(out)
}

fn table_row(l: &str) -> Vec<String> {
    let t = l.trim();
    let t = t.strip_prefix('|').unwrap_or(t);
    let t = t.strip_suffix('|').unwrap_or(t);
    let mut cells = vec![String::new()];
    let mut code = false;
    let mut chars = t.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if chars.peek() == Some(&'|') => {
                chars.next();
                cells.last_mut().unwrap().push('|');
            }
            '|' if !code => cells.push(String::new()),
            _ => {
                if c == '`' {
                    code = !code;
                }
                cells.last_mut().unwrap().push(c);
            }
        }
    }
    cells.iter().map(|c| c.trim().to_string()).collect()
}

fn is_table_sep(l: &str) -> bool {
    let t = l.trim();
    t.contains('-') && t.contains('|') && t.chars().all(|c| matches!(c, '|' | '-' | ':' | ' '))
}

fn is_rule(t: &str) -> bool {
    ['-', '*', '_'].iter().any(|&m| {
        t.chars().all(|c| c == m || c == ' ') && t.chars().filter(|&c| c == m).count() >= 3
    })
}

/// Indent width, kind, label and text of a list line.
fn list_line(l: &str) -> Option<(usize, &'static str, String, String)> {
    let indent = l
        .chars()
        .take_while(|c| c.is_whitespace())
        .map(|c| if c == '\t' { 4 } else { 1 })
        .sum();
    let t = l.trim_start();
    for m in ["- ", "* ", "+ "] {
        if let Some(r) = t.strip_prefix(m) {
            let r = r.trim_start();
            for (mark, kind) in [("[ ] ", "todo"), ("[x] ", "done"), ("[X] ", "done")] {
                if let Some(rest) = r.strip_prefix(mark) {
                    return Some((indent, kind, String::new(), rest.to_string()));
                }
            }
            return Some((indent, "bullet", String::new(), r.to_string()));
        }
    }
    let digits = t.chars().take_while(char::is_ascii_digit).count();
    if (1..=9).contains(&digits) && (t[digits..].starts_with(". ") || t[digits..].starts_with(") "))
    {
        return Some((
            indent,
            "number",
            t[..digits].to_string(),
            t[digits + 2..].trim_start().to_string(),
        ));
    }
    None
}

fn unquote(l: &str) -> Option<&str> {
    let r = l.trim_start().strip_prefix('>')?;
    Some(r.strip_prefix(' ').unwrap_or(r))
}

fn front_matter<'a>(lines: &'a [&'a str]) -> Option<(Block, usize)> {
    if lines.first()?.trim_end() != "---" {
        return None;
    }
    let end = lines
        .iter()
        .skip(1)
        .position(|l| matches!(l.trim_end(), "---" | "..."))?
        + 1;
    let mut rows: Vec<(String, String)> = Vec::new();
    for l in &lines[1..end] {
        if let Some(item) = l.trim_start().strip_prefix("- ") {
            let last = rows.last_mut()?;
            if !last.1.is_empty() {
                last.1.push_str(", ");
            }
            last.1.push_str(item.trim());
        } else if let Some((k, v)) = l.split_once(':') {
            let v = v.trim().trim_matches(|c| c == '"' || c == '\'');
            let v = v.trim_start_matches('[').trim_end_matches(']');
            rows.push((k.trim().to_string(), v.to_string()));
        } else if !l.trim().is_empty() {
            return None;
        }
    }
    (!rows.is_empty()).then_some((Block::Props { rows }, end + 1))
}

pub fn blocks(md: &str, o: &Options) -> Vec<Block> {
    let lines: Vec<&str> = md.lines().collect();
    match front_matter(&lines) {
        Some((props, n)) => {
            let mut out = vec![props];
            out.extend(parse(&lines[n..], o, 0));
            out
        }
        None => parse(&lines, o, 0),
    }
}

fn parse(lines: &[&str], o: &Options, nesting: usize) -> Vec<Block> {
    let mut out: Vec<Block> = Vec::new();
    let mut para = String::new();
    fn flush(para: &mut String, out: &mut Vec<Block>, o: &Options) {
        if !para.trim().is_empty() {
            out.push(Block::Text {
                html: inline(para.trim(), o),
            });
        }
        para.clear();
    }
    let mut i = 0;
    let mut comment = false;
    while i < lines.len() {
        let line = lines[i];
        let t = line.trim();
        if comment || t.starts_with("<!--") {
            flush(&mut para, &mut out, o);
            comment = !t.contains("-->");
            i += 1;
            continue;
        }
        if t.starts_with("```") || t.starts_with("~~~") {
            flush(&mut para, &mut out, o);
            let mark = t.chars().next().unwrap_or('`');
            let fence: String = t.chars().take_while(|&c| c == mark).collect();
            let lang = t[fence.len()..].split_whitespace().next().unwrap_or("");
            let indent = line.len() - line.trim_start().len();
            let mut code = Vec::new();
            i += 1;
            while i < lines.len() && !lines[i].trim().starts_with(&fence) {
                let l = lines[i];
                let cut = l.len() - l.trim_start().len();
                code.push(&l[cut.min(indent)..]);
                i += 1;
            }
            i += 1;
            out.push(Block::Code {
                lang: lang.trim_matches(|c| c == '{' || c == '}').to_string(),
                text: code.join("\n"),
            });
            continue;
        }
        if t.is_empty() {
            flush(&mut para, &mut out, o);
            i += 1;
            continue;
        }
        if t.starts_with('<') && t.ends_with('>') && !t.starts_with("<http") {
            flush(&mut para, &mut out, o);
            out.extend(html_images(t));
            let lower = t.to_lowercase();
            let level = (1..=6).find(|n| lower.starts_with(&format!("<h{n}")));
            let body = inline(t, o);
            if let Some(level) = level.filter(|_| !body.trim().is_empty()) {
                out.push(Block::Heading { level, html: body });
            } else if !body.replace("<br>", "").trim().is_empty() && !lower.contains("<img") {
                out.push(Block::Text { html: body });
            }
            i += 1;
            continue;
        }
        if let Some(images) = only_images(t) {
            flush(&mut para, &mut out, o);
            out.extend(images);
            i += 1;
            continue;
        }
        let hashes = t.chars().take_while(|&c| c == '#').count();
        if (1..=6).contains(&hashes) && t[hashes..].starts_with(' ') {
            flush(&mut para, &mut out, o);
            out.push(Block::Heading {
                level: hashes,
                html: inline(t[hashes..].trim().trim_end_matches('#').trim(), o),
            });
            i += 1;
            continue;
        }
        // A line of = or - under a paragraph makes it a heading.
        if !para.is_empty() && t.len() >= 2 {
            let level = if t.chars().all(|c| c == '=') {
                1
            } else if t.chars().all(|c| c == '-') {
                2
            } else {
                0
            };
            if level > 0 {
                out.push(Block::Heading {
                    level,
                    html: inline(para.trim(), o),
                });
                para.clear();
                i += 1;
                continue;
            }
        }
        if is_rule(t) {
            flush(&mut para, &mut out, o);
            out.push(Block::Rule);
            i += 1;
            continue;
        }
        if t.contains('|') && lines.get(i + 1).is_some_and(|l| is_table_sep(l)) {
            flush(&mut para, &mut out, o);
            let head: Vec<String> = table_row(t).iter().map(|c| inline(c, o)).collect();
            let mut align: Vec<&'static str> = table_row(lines[i + 1])
                .iter()
                .map(|c| match (c.starts_with(':'), c.ends_with(':')) {
                    (true, true) => "center",
                    (false, true) => "right",
                    _ => "left",
                })
                .collect();
            align.resize(head.len(), "left");
            let mut rows = Vec::new();
            i += 2;
            while i < lines.len() && lines[i].contains('|') {
                let mut row: Vec<String> =
                    table_row(lines[i]).iter().map(|c| inline(c, o)).collect();
                row.resize(head.len(), String::new());
                rows.push(row);
                i += 1;
            }
            out.push(Block::Table { align, head, rows });
            continue;
        }
        if unquote(line).is_some() {
            flush(&mut para, &mut out, o);
            let mut body = Vec::new();
            while let Some(q) = lines.get(i).and_then(|l| unquote(l)) {
                body.push(q);
                i += 1;
            }
            let first = body[0].trim();
            let kind = first
                .strip_prefix("[!")
                .and_then(|r| r.split_once(']'))
                .map(|(k, rest)| (k.to_lowercase(), rest));
            // Deeper quotes than anyone writes are shown as text, so a
            // hostile file can't recurse without end.
            let nested = |b: &[&str]| {
                if nesting < 6 {
                    parse(b, o, nesting + 1)
                } else {
                    vec![Block::Text {
                        html: esc(&b.join(" ")),
                    }]
                }
            };
            out.push(match kind {
                Some((kind, rest)) => Block::Callout {
                    title: inline(rest.trim_start_matches(['+', '-']).trim(), o),
                    blocks: nested(&body[1..]),
                    kind,
                },
                None => Block::Quote {
                    blocks: nested(&body),
                },
            });
            continue;
        }
        if list_line(line).is_some() {
            flush(&mut para, &mut out, o);
            let mut raw: Vec<(usize, &'static str, String, String)> = Vec::new();
            let mut indents: Vec<usize> = Vec::new();
            while i < lines.len() {
                let l = lines[i];
                if let Some((indent, kind, label, body)) =
                    list_line(l).filter(|_| !is_rule(l.trim()))
                {
                    while indents.last().is_some_and(|&d| d > indent) {
                        indents.pop();
                    }
                    if indents.last() != Some(&indent) {
                        indents.push(indent);
                    }
                    raw.push((indents.len() - 1, kind, label, body));
                    i += 1;
                    continue;
                }
                let next = lines.get(i + 1).copied().unwrap_or("");
                if l.trim().is_empty() && list_line(next).is_some() && !is_rule(next.trim()) {
                    i += 1;
                    continue;
                }
                // An indented line carries on the item above it.
                if l.starts_with([' ', '\t'])
                    && !l.trim().is_empty()
                    && !l.trim().starts_with("```")
                {
                    if let Some(last) = raw.last_mut() {
                        last.3.push(' ');
                        last.3.push_str(l.trim());
                    }
                    i += 1;
                    continue;
                }
                break;
            }
            out.push(Block::List {
                items: raw
                    .into_iter()
                    .map(|(depth, kind, label, body)| Item {
                        depth,
                        kind,
                        label,
                        html: inline(&body, o),
                    })
                    .collect(),
            });
            continue;
        }
        if !para.is_empty() && !para.ends_with('\n') {
            para.push(' ');
        }
        para.push_str(t.trim_end_matches('\\'));
        if line.ends_with("  ") || t.ends_with('\\') {
            para.push('\n');
        }
        i += 1;
    }
    flush(&mut para, &mut out, o);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn options() -> Options {
        Options {
            muted: "#aaa".into(),
            accent: "#00f".into(),
            code_bg: "#222".into(),
            code_fg: "#eee".into(),
            mark_bg: "#440".into(),
            mono: "Mono".into(),
        }
    }

    fn one(md: &str) -> Block {
        let mut b = blocks(md, &options());
        assert_eq!(b.len(), 1, "{b:?}");
        b.remove(0)
    }

    fn html(md: &str) -> String {
        match one(md) {
            Block::Text { html } => html,
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn splits_into_blocks() {
        let b = blocks(
            "# Title\n\nSome text\nmore\n\n- a\n- b\n\n> quote\n\n```rust\nx < y\n```\n\n| A | B |\n|---|--:|\n| 1 | 2 |\n\n<div align=\"center\">\n\n---\n",
            &options(),
        );
        let kinds: Vec<String> = b
            .iter()
            .map(|b| {
                serde_json::to_value(b).unwrap()["t"]
                    .as_str()
                    .unwrap()
                    .into()
            })
            .collect();
        assert_eq!(
            kinds,
            ["heading", "text", "list", "quote", "code", "table", "rule"]
        );
        assert_eq!(
            b[4],
            Block::Code {
                lang: "rust".into(),
                text: "x < y".into()
            }
        );
        assert_eq!(
            b[5],
            Block::Table {
                align: vec!["left", "right"],
                head: vec!["A".into(), "B".into()],
                rows: vec![vec!["1".into(), "2".into()]]
            }
        );
    }

    #[test]
    fn renders_inline_marks() {
        assert_eq!(
            html("**b** *i* ~~s~~ x_y_z"),
            "<b>b</b> <i>i</i> <s>s</s> x_y_z"
        );
        assert_eq!(html("***both***"), "<b><i>both</i></b>");
        assert_eq!(html("a <script>x</script> & b"), "a x &amp; b");
        assert!(html("Ünï **bölD** `çode`").contains("<b>bölD</b>"));
        assert!(html("`a*b*`").contains("\u{2009}a*b*\u{2009}"));
        assert!(html("[x **y**](https://a.b/c_(d))").contains("href=\"https://a.b/c_(d)\""));
        assert!(html("see https://a.example/x_y.").contains("href=\"https://a.example/x_y\""));
        assert!(html("[[My note|here]]").contains("obsidian://My%20note"));
        assert_eq!(html("2 * 3 * 4"), "2 * 3 * 4");
    }

    #[test]
    fn nests_lists_and_tasks() {
        let Block::List { items } = one("- a\n  - b\n    more\n- [x] c\n\n1. d") else {
            panic!()
        };
        let got: Vec<_> = items
            .iter()
            .map(|i| (i.depth, i.kind, i.html.as_str()))
            .collect();
        assert_eq!(
            got,
            [
                (0, "bullet", "a"),
                (1, "bullet", "b more"),
                (0, "done", "c"),
                (0, "number", "d")
            ]
        );
    }

    #[test]
    fn reads_callouts_front_matter_and_images() {
        let b = blocks(
            "---\ntitle: Hi\ntags:\n- a\n- b\n---\n> [!TIP] Try\n> body\n\n![alt](pic.png)\n<p><img src=\"x.png\" alt=\"y\"></p>",
            &options(),
        );
        assert_eq!(
            b[0],
            Block::Props {
                rows: vec![
                    ("title".into(), "Hi".into()),
                    ("tags".into(), "a, b".into())
                ]
            }
        );
        assert!(matches!(&b[1], Block::Callout { kind, title, blocks }
            if kind == "tip" && title == "Try" && blocks.len() == 1));
        assert!(matches!(&b[2], Block::Image { src, .. } if src == "pic.png"));
        assert!(matches!(&b[3], Block::Image { src, .. } if src == "x.png"));
    }

    #[test]
    fn survives_odd_input() {
        for md in [
            "---",
            "```",
            "> > > > > > > > > > x",
            "[a](",
            "**",
            "|",
            "- ",
            "<",
            "![[",
            "_",
        ] {
            blocks(md, &options());
        }
    }
}
