//! OpenDocument text, spreadsheets and presentations.

use std::collections::HashMap;

use super::html::{self, Look, Pages, Para};
use super::pptx::{Item, Slide};
use super::sheet::{self, Cell};
use super::xml::Node;
use super::{Office, Package};

/// "2.5cm" to pixels.
fn length(s: Option<&str>) -> Option<f64> {
    let s = s?.trim();
    let split = s.find(|c: char| c.is_ascii_alphabetic() || c == '%')?;
    let v: f64 = s[..split].parse().ok()?;
    Some(match &s[split..] {
        "cm" => v / 2.54 * 96.0,
        "mm" => v / 25.4 * 96.0,
        "in" => v * 96.0,
        "pt" => v * 96.0 / 72.0,
        "pc" => v * 16.0,
        "px" => v,
        _ => return None,
    })
}

fn look(t: &Node) -> Look {
    let set = |a: &str| t.attr(a).map(|v| v != "none");
    Look {
        bold: t
            .attr("fo:font-weight")
            .map(|v| v == "bold" || v.parse::<u32>().is_ok_and(|n| n >= 600)),
        italic: t.attr("fo:font-style").map(|v| v != "normal"),
        underline: set("text-underline-style"),
        strike: set("text-line-through-style"),
        caps: t.attr("text-transform").map(|v| v == "uppercase"),
        size: length(t.attr("fo:font-size")),
        color: t.attr("fo:color").and_then(html::hex),
        back: t.attr("fo:background-color").and_then(html::hex),
        font: t
            .attr("style:font-name")
            .or_else(|| t.attr("fo:font-family"))
            .map(|f| f.trim_matches('\'').to_string()),
        raised: match t.attr("text-position") {
            Some(p) if p.starts_with("super") => Some("super"),
            Some(p) if p.starts_with("sub") => Some("sub"),
            _ => None,
        },
    }
}

fn para(p: &Node) -> Para {
    Para {
        align: match p.attr("text-align") {
            Some("center") => Some("center"),
            Some("end" | "right") => Some("right"),
            Some("justify") => Some("justify"),
            Some(_) => Some("left"),
            None => None,
        },
        left: length(p.attr("margin-left")),
        right: length(p.attr("margin-right")),
        first: length(p.attr("text-indent")),
        before: length(p.attr("margin-top")),
        after: length(p.attr("margin-bottom")),
        line: p
            .attr("line-height")
            .and_then(|l| l.strip_suffix('%'))
            .and_then(|l| l.parse().ok()),
        back: p.attr("fo:background-color").and_then(html::hex),
    }
}

struct Reader<'a> {
    pack: &'a Package<'a>,
    /// By family and name; the same name can exist in several families.
    styles: HashMap<(String, String), Node>,
    lists: HashMap<String, Node>,
    width: f64,
}

/// An open list: its style, depth and the number reached.
#[derive(Clone, Default)]
struct List {
    style: String,
    depth: usize,
}

impl Reader<'_> {
    fn style(&self, family: &str, name: &str, depth: usize) -> (Look, Para) {
        let found = self
            .styles
            .get(&(family.to_string(), name.to_string()))
            .filter(|_| depth < 20);
        let Some(s) = found else {
            return if name.is_empty() {
                Default::default()
            } else {
                // The family's default style.
                self.style(family, "", depth + 1)
            };
        };
        let below = if name.is_empty() {
            Default::default()
        } else {
            self.style(family, s.attr("parent-style-name").unwrap_or(""), depth + 1)
        };
        (
            s.kid("text-properties")
                .map(|t| below.0.with(&look(t)))
                .unwrap_or(below.0),
            s.kid("paragraph-properties")
                .map(|p| below.1.with(&para(p)))
                .unwrap_or(below.1),
        )
    }

    /// Properties of a style that aren't about text, own or inherited.
    fn prop(&self, family: &str, name: &str, group: &str, attr: &str) -> Option<String> {
        let mut name = name.to_string();
        for _ in 0..20 {
            let s = self.styles.get(&(family.to_string(), name.clone()))?;
            if let Some(v) = s.kid(group).and_then(|g| g.attr(attr)) {
                return Some(v.to_string());
            }
            name = s.attr("parent-style-name").unwrap_or("").to_string();
        }
        None
    }

    fn inline(&self, n: &Node, base: &Look, link: Option<&str>, out: &mut String) {
        for k in &n.kids {
            match k.tag() {
                "" => out.push_str(&html::span(&k.text.replace('\n', " "), base, link)),
                "span" => {
                    let own = self.char_look(k.attr("style-name").unwrap_or(""));
                    self.inline(k, &base.with(&own), link, out);
                }
                "a" => self.inline(k, base, k.attr("href").or(link), out),
                "s" => {
                    let n = k.num("c").unwrap_or(1.0).clamp(1.0, 500.0) as usize;
                    out.push_str(&html::span(&" ".repeat(n), base, link));
                }
                "tab" => out.push_str(&html::span("\t", base, None)),
                "line-break" => out.push_str("<br/>"),
                "frame" => {
                    if let Some(i) = self.frame_image(k) {
                        out.push_str(&i);
                    }
                }
                "note" | "annotation" | "tracked-changes" => {}
                _ => self.inline(k, base, link, out),
            }
        }
    }

    /// A character style without the defaults, which would undo what the
    /// paragraph sets.
    fn char_look(&self, name: &str) -> Look {
        let mut out = Look::default();
        let mut name = name.to_string();
        for _ in 0..20 {
            let Some(s) = (!name.is_empty())
                .then(|| self.styles.get(&("text".to_string(), name.clone())))
                .flatten()
            else {
                break;
            };
            if let Some(t) = s.kid("text-properties") {
                out = look(t).with(&out);
            }
            name = s.attr("parent-style-name").unwrap_or("").to_string();
        }
        out
    }

    fn frame_image(&self, f: &Node) -> Option<String> {
        let url = self.pack.picture(f.kid("image")?.attr("href")?)?;
        let (mut w, mut h) = (
            length(f.attr("svg:width")).unwrap_or(0.0),
            length(f.attr("svg:height")).unwrap_or(0.0),
        );
        if w > self.width {
            h *= self.width / w;
            w = self.width;
        }
        Some(html::image(&url, w, h))
    }

    fn paragraph(&self, p: &Node, base: &Look, mark: Option<(String, f64)>) -> String {
        let (own, mut pa) = self.style("paragraph", p.attr("style-name").unwrap_or(""), 0);
        let look = base.with(&own);
        let mut inner = String::new();
        if let Some((mark, left)) = mark {
            pa.left = Some(left);
            pa.first = Some(-20.0);
            inner = html::span(&format!("{mark}\u{a0}\u{a0}"), &look, None);
        }
        self.inline(p, &look, None, &mut inner);
        pa.wrap(&inner, &look)
    }

    fn list(&self, l: &Node, at: &List, base: &Look, out: &mut Vec<String>) {
        let style = l.attr("style-name").unwrap_or(&at.style).to_string();
        let depth = at.depth + 1;
        let shape = self.lists.get(&style).and_then(|s| {
            s.kids
                .iter()
                .find(|k| k.num("text:level") == Some(depth as f64))
        });
        let mut n = shape.and_then(|s| s.num("start-value")).unwrap_or(1.0) as i64;
        for item in l.kids.iter().filter(|k| k.tag().starts_with("list-")) {
            let mut mark = match shape {
                Some(s) if s.tag().ends_with("number") => {
                    let f = match s.attr("num-format") {
                        Some("a") => "lowerLetter",
                        Some("A") => "upperLetter",
                        Some("i") => "lowerRoman",
                        Some("I") => "upperRoman",
                        _ => "decimal",
                    };
                    format!(
                        "{}{}{}",
                        s.attr("num-prefix").unwrap_or(""),
                        html::list_number(n, f),
                        s.attr("num-suffix").unwrap_or(".")
                    )
                }
                Some(s) => html::bullet(s.attr("bullet-char").unwrap_or("•")),
                None => "•".into(),
            };
            if item.tag() == "list-header" {
                mark.clear();
            } else {
                n += 1;
            }
            let left = 28.0 * depth as f64;
            for k in &item.kids {
                match k.tag() {
                    "p" | "h" => {
                        out.push(self.paragraph(k, base, Some((mark.clone(), left))));
                        // Only the first paragraph carries the mark.
                        mark.clear();
                    }
                    "list" => self.list(
                        k,
                        &List {
                            style: style.clone(),
                            depth,
                        },
                        base,
                        out,
                    ),
                    _ => {}
                }
            }
        }
    }

    fn table(&self, t: &Node, base: &Look) -> String {
        let mut rows = Vec::new();
        let mut cols = 0usize;
        for r in table_rows(t) {
            let mut row = Vec::new();
            for c in r.kids.iter().filter(|c| c.tag() == "table-cell") {
                let mut html = Vec::new();
                self.blocks(c, base, &mut html);
                let many = |a: &str| c.num(a).unwrap_or(1.0).clamp(1.0, 500.0) as usize;
                let style = c.attr("style-name").unwrap_or("");
                row.push(html::Cell {
                    html: html.concat(),
                    cols: many("number-columns-spanned"),
                    rows: many("number-rows-spanned"),
                    width: 0.0,
                    back: self
                        .prop(
                            "table-cell",
                            style,
                            "table-cell-properties",
                            "background-color",
                        )
                        .and_then(|b| html::hex(&b)),
                    valign: "top",
                });
            }
            cols = cols.max(row.iter().map(|c| c.cols).sum());
            rows.push(row);
        }
        for c in rows.iter_mut().flatten() {
            c.width = self.width / cols.max(1) as f64 * c.cols as f64;
        }
        html::table(&rows, self.width, Some("#a6a6a6"))
    }

    fn blocks(&self, n: &Node, base: &Look, out: &mut Vec<String>) {
        for k in &n.kids {
            self.block(k, base, out);
        }
    }

    fn block(&self, k: &Node, base: &Look, out: &mut Vec<String>) {
        match k.tag() {
            "p" | "h" => {
                out.push(self.paragraph(k, base, None));
                for f in k.all("frame") {
                    if let Some(t) = f.kid("text-box") {
                        self.blocks(t, base, out);
                    }
                }
            }
            "list" => self.list(k, &List::default(), base, out),
            "table" => out.push(self.table(k, base)),
            "section" | "index-body" | "table-of-content" | "index-title" => {
                self.blocks(k, base, out)
            }
            _ => {}
        }
    }

    fn breaks_before(&self, k: &Node) -> bool {
        k.attr("style-name")
            .and_then(|s| self.prop("paragraph", s, "paragraph-properties", "break-before"))
            .is_some_and(|v| v == "page")
    }

    fn text(&self, body: &Node) -> Vec<String> {
        let mut pages = Pages::default();
        for k in &body.kids {
            if self.breaks_before(k) {
                pages.next();
            }
            let mut out = Vec::new();
            self.block(k, &Look::default(), &mut out);
            for b in out {
                pages.add(&b);
            }
        }
        pages.finish()
    }

    fn sheet(&self, t: &Node, budget: &mut usize) -> (sheet::Sheet, bool) {
        let mut widths = Vec::new();
        for c in t.kids.iter().flat_map(|k| match k.tag() {
            "table-column" => vec![k],
            "table-columns" | "table-header-columns" | "table-column-group" => {
                k.all("table-column").collect()
            }
            _ => vec![],
        }) {
            let n = c.num("number-columns-repeated").unwrap_or(1.0).max(1.0) as usize;
            let w = if c.attr("visibility") == Some("collapse") {
                0.0
            } else {
                c.attr("style-name")
                    .and_then(|s| {
                        self.prop("table-column", s, "table-column-properties", "column-width")
                    })
                    .and_then(|w| length(Some(&w)))
                    .unwrap_or(sheet::NORMAL_WIDTH)
            };
            let room = sheet::MAX_COLS - widths.len();
            widths.extend(std::iter::repeat_n(w, n.min(room)));
        }
        let mut rows: Vec<Vec<Cell>> = Vec::new();
        let mut cut = false;
        for r in table_rows(t) {
            let mut row: Vec<Cell> = Vec::new();
            let mut col = 0usize;
            for c in &r.kids {
                if !c.tag().ends_with("table-cell") {
                    continue;
                }
                let n = c
                    .num("number-columns-repeated")
                    .unwrap_or(1.0)
                    .clamp(1.0, 1e6) as usize;
                let text = c
                    .all("p")
                    .map(|p| p.all_text())
                    .collect::<Vec<_>>()
                    .join("\n");
                let style = c.attr("style-name").unwrap_or("");
                let back = self
                    .prop(
                        "table-cell",
                        style,
                        "table-cell-properties",
                        "background-color",
                    )
                    .and_then(|b| html::hex(&b));
                let span = c
                    .num("number-columns-spanned")
                    .unwrap_or(1.0)
                    .clamp(1.0, 1000.0) as usize;
                if !text.is_empty() || (back.is_some() && n < 100) || span > 1 {
                    let (l, p) = self.style("table-cell", style, 0);
                    let number = matches!(
                        c.attr("office:value-type"),
                        Some("float" | "percentage" | "currency" | "date" | "time")
                    );
                    for i in 0..n.min(sheet::MAX_COLS.saturating_sub(col)) {
                        row.push(Cell {
                            c: col + i,
                            t: text.clone(),
                            align: match p.align {
                                Some("justify") | None if number => "right",
                                Some(a) if a != "justify" => a,
                                _ => "",
                            },
                            bold: l.bold == Some(true),
                            italic: l.italic == Some(true),
                            color: l.color.clone().filter(|c| c != "#000000"),
                            back: back.clone(),
                            formula: c.attr("table:formula").map(|f| {
                                f.split_once(":=")
                                    .map(|(_, f)| format!("={f}"))
                                    .unwrap_or_else(|| f.to_string())
                            }),
                            span,
                        });
                    }
                }
                col += n;
            }
            let n = r.num("number-rows-repeated").unwrap_or(1.0).clamp(1.0, 2e6) as usize;
            // Repeated empty rows mostly fill the sheet to its end.
            let room = sheet::MAX_ROWS - rows.len();
            if row.is_empty() {
                rows.extend(std::iter::repeat_n(Vec::new(), n.min(room)));
                continue;
            }
            let fits = n.min(room).min(*budget / row.len());
            cut |= fits < n;
            *budget -= fits * row.len();
            rows.extend(std::iter::repeat_n(row, fits));
        }
        (
            sheet::finish(t.attr("table:name").unwrap_or("").to_string(), widths, rows),
            cut,
        )
    }

    fn fill(&self, family: &str, style: &str, group: &str, item: &mut Item) {
        let get = |a: &str| self.prop(family, style, group, a);
        match get("draw:fill").as_deref() {
            Some("solid") => {
                item.fill = get("draw:fill-color")
                    .and_then(|c| html::hex(&c))
                    .unwrap_or_default()
            }
            Some("none") | None => {}
            // Gradients and patterns are named elsewhere; their base colour
            // comes closest.
            Some(_) => {
                item.fill = get("draw:fill-color")
                    .and_then(|c| html::hex(&c))
                    .unwrap_or_default()
            }
        }
    }

    fn shapes(&self, n: &Node, own: bool, out: &mut Vec<Item>) {
        for k in &n.kids {
            if !own && k.attr("presentation:class").is_some() {
                continue;
            }
            let tag = k.tag();
            if tag == "g" {
                self.shapes(k, own, out);
                continue;
            }
            if !matches!(tag, "frame" | "custom-shape" | "rect" | "ellipse" | "line") {
                continue;
            }
            let get = |a: &str| length(k.attr(a));
            let mut item = Item {
                x: get("svg:x").unwrap_or(0.0),
                y: get("svg:y").unwrap_or(0.0),
                w: get("svg:width").unwrap_or(0.0),
                h: get("svg:height").unwrap_or(0.0),
                shape: if tag == "ellipse" { "ellipse" } else { "rect" },
                anchor: "top",
                wrap: true,
                ..Default::default()
            };
            if tag == "line" {
                let p = |a: &str| get(a).unwrap_or(0.0);
                let (x1, y1, x2, y2) = (p("svg:x1"), p("svg:y1"), p("svg:x2"), p("svg:y2"));
                (item.x, item.y) = (x1.min(x2), y1.min(y2));
                (item.w, item.h) = ((x1 - x2).abs(), (y1 - y2).abs());
                item.shape = "path";
                item.path = format!(
                    "M{:.2} {:.2} L{:.2} {:.2}",
                    x1 - item.x,
                    y1 - item.y,
                    x2 - item.x,
                    y2 - item.y
                );
            }
            if let Some(t) = k.attr("draw:transform") {
                turn(t, &mut item);
            }
            if let Some(g) = k.kid("enhanced-geometry") {
                match g.attr("draw:type") {
                    Some("ellipse") => item.shape = "ellipse",
                    Some("round-rectangle") => item.radius = item.w.min(item.h) * 0.16,
                    _ => {}
                }
            }
            let (family, style) = match k.attr("presentation:style-name") {
                Some(s) => ("presentation", s),
                None => ("graphic", k.attr("draw:style-name").unwrap_or("")),
            };
            let group = "graphic-properties";
            self.fill(family, style, group, &mut item);
            if let Some("solid" | "dash") =
                self.prop(family, style, group, "draw:stroke").as_deref()
            {
                item.line = self
                    .prop(family, style, group, "stroke-color")
                    .and_then(|c| html::hex(&c))
                    .unwrap_or_else(|| "#000000".into());
                item.line_w = self
                    .prop(family, style, group, "stroke-width")
                    .and_then(|w| length(Some(&w)))
                    .unwrap_or(1.0)
                    .max(1.0);
            }
            item.anchor = match self
                .prop(family, style, group, "textarea-vertical-align")
                .as_deref()
            {
                Some("middle") => "middle",
                Some("bottom") => "bottom",
                _ => "top",
            };
            let base = self.style(family, style, 0);
            let mut blocks = Vec::new();
            let look = Look {
                size: Some(24.0),
                ..Default::default()
            }
            .with(&base.0);
            if let Some(image) = k
                .kid("image")
                .and_then(|i| i.attr("href"))
                .and_then(|h| self.pack.picture(h))
            {
                item.picture = image;
            } else if let Some(t) = k.kid("table") {
                let inner = Reader {
                    pack: self.pack,
                    styles: self.styles.clone(),
                    lists: self.lists.clone(),
                    width: item.w,
                };
                blocks.push(inner.table(t, &look));
            } else {
                self.blocks(k.kid("text-box").unwrap_or(k), &look, &mut blocks);
                item.inset = [9.6, 4.8, 9.6, 4.8];
            }
            item.html = blocks.concat();
            if !(item.html.is_empty()
                && item.fill.is_empty()
                && item.line.is_empty()
                && item.picture.is_empty())
            {
                out.push(item);
            }
        }
    }
}

/// "rotate (0.5) translate (2cm 3cm)": where a turned shape sits.
fn turn(t: &str, item: &mut Item) {
    let args = |name: &str| {
        let from = t.find(name)?;
        let open = from + t[from..].find('(')? + 1;
        Some(&t[open..open + t[open..].find(')')?])
    };
    let angle: f64 = args("rotate")
        .and_then(|a| a.trim().parse().ok())
        .unwrap_or(0.0);
    let mut at = args("translate")
        .unwrap_or("")
        .split([' ', ','])
        .filter_map(|v| length(Some(v)));
    let (dx, dy) = (at.next().unwrap_or(0.0), at.next().unwrap_or(0.0));
    // ODF turns around the top left corner, the view around the middle.
    let (cx, cy) = (item.x + item.w / 2.0, item.y + item.h / 2.0);
    let (sin, cos) = (-angle).sin_cos();
    item.x = cx * cos - cy * sin + dx - item.w / 2.0;
    item.y = cx * sin + cy * cos + dy - item.h / 2.0;
    item.rot = -angle.to_degrees();
}

/// Rows of a table, also those in header and group elements.
fn table_rows(t: &Node) -> Vec<&Node> {
    let mut out = Vec::new();
    for k in &t.kids {
        match k.tag() {
            "table-row" => out.push(k),
            "table-header-rows" | "table-rows" | "table-row-group" => out.extend(table_rows(k)),
            _ => {}
        }
    }
    out
}

pub fn read(pack: &Package) -> Result<Office, String> {
    let content = pack.xml("content.xml").ok_or(
        // Encrypted parts don't read as XML.
        "This file is damaged or protected with a password.",
    )?;
    let common = pack.xml("styles.xml").unwrap_or_default();
    let mut styles = HashMap::new();
    let mut lists = HashMap::new();
    // The file's own automatic styles last, they win over the common ones.
    for group in [
        common.kid("styles"),
        common.kid("automatic-styles"),
        content.kid("automatic-styles"),
    ]
    .into_iter()
    .flatten()
    {
        for s in &group.kids {
            let name = s.attr("style:name").unwrap_or("").to_string();
            match s.tag() {
                "style" | "default-style" => {
                    let family = s.attr("style:family").unwrap_or("").to_string();
                    styles.insert((family, name), s.clone());
                }
                "list-style" => {
                    lists.insert(name, s.clone());
                }
                _ => {}
            }
        }
    }
    let layouts: Vec<&Node> = common
        .kid("automatic-styles")
        .map(|a| a.all("page-layout").collect())
        .unwrap_or_default();
    let masters: Vec<&Node> = common
        .kid("master-styles")
        .map(|m| m.all("master-page").collect())
        .unwrap_or_default();
    let layout_of = |master: Option<&&Node>| {
        master
            .and_then(|m| m.attr("page-layout-name"))
            .and_then(|n| layouts.iter().find(|l| l.attr("style:name") == Some(n)))
            .and_then(|l| l.kid("page-layout-properties"))
    };
    let body = content.kid("body").ok_or("This file is damaged.")?;
    let page = |l: Option<&Node>, a: &str, normal: f64| {
        length(l.and_then(|l| l.attr(a)))
            .unwrap_or(normal)
            .clamp(100.0, 10_000.0)
    };
    let mut reader = Reader {
        pack,
        styles,
        lists,
        width: 600.0,
    };
    let mut out = Office::default();
    if let Some(text) = body.kid("text") {
        let l = layout_of(masters.first());
        out.kind = "document".into();
        out.page_width = page(l, "page-width", 794.0);
        out.margin = length(l.and_then(|l| l.attr("margin-left").or_else(|| l.attr("fo:margin"))))
            .unwrap_or(75.0)
            .clamp(16.0, out.page_width / 4.0);
        reader.width = out.page_width - 2.0 * out.margin;
        out.pages = reader.text(text);
    } else if let Some(s) = body.kid("spreadsheet") {
        out.kind = "sheet".into();
        let mut budget = sheet::MAX_CELLS;
        for t in s.all("table") {
            let (sheet, cut) = reader.sheet(t, &mut budget);
            out.truncated |= cut;
            out.sheets.push(sheet);
        }
        if out.sheets.is_empty() {
            return Err("This spreadsheet has no sheets to show.".into());
        }
    } else if let Some(p) = body.kid("presentation").or_else(|| body.kid("drawing")) {
        out.kind = "slides".into();
        for (i, d) in p.all("page").enumerate() {
            let master = masters
                .iter()
                .find(|m| m.attr("style:name") == d.attr("master-page-name"))
                .or(masters.first());
            if i == 0 {
                let l = layout_of(master);
                out.slide_width = page(l, "page-width", 1058.0);
                out.slide_height = page(l, "page-height", 595.0);
            }
            let mut slide = Slide::default();
            for p in [Some(&d), master].into_iter().flatten() {
                let mut back = Item::default();
                let style = p.attr("draw:style-name").unwrap_or("");
                reader.fill("drawing-page", style, "drawing-page-properties", &mut back);
                if !back.fill.is_empty() {
                    slide.back = back.fill;
                    break;
                }
            }
            if slide.back.is_empty() {
                slide.back = "#ffffff".into();
            }
            if let Some(m) = master {
                reader.shapes(m, false, &mut slide.items);
            }
            reader.shapes(d, true, &mut slide.items);
            out.slides.push(slide);
        }
        if out.slides.is_empty() {
            return Err("This presentation has no slides to show.".into());
        }
    } else {
        return Err("This kind of OpenDocument file can't be shown.".into());
    }
    Ok(out)
}
