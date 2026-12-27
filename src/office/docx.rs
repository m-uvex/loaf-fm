//! Word documents.

use std::collections::HashMap;

use super::html::{self, Cell, Look, Pages, Para};
use super::xml::Node;
use super::{Office, Package, Rel};

/// Word measures in twentieths of a point; pixels are 96 to the inch.
fn twips(v: f64) -> f64 {
    v / 15.0
}

fn emu(v: f64) -> f64 {
    v / 9525.0
}

fn toggle(n: &Node, tag: &str) -> Option<bool> {
    n.kid(tag)
        .map(|t| !matches!(t.attr("val"), Some("0" | "false" | "none" | "off")))
}

fn highlight(name: &str) -> Option<String> {
    Some(
        match name {
            "yellow" => "#ffff00",
            "green" => "#00ff00",
            "cyan" => "#00ffff",
            "magenta" => "#ff00ff",
            "blue" => "#8080ff",
            "red" => "#ff6060",
            "lightGray" => "#c0c0c0",
            "darkYellow" => "#c0c000",
            _ => return None,
        }
        .into(),
    )
}

fn look(rpr: &Node) -> Look {
    let val = |tag: &str| rpr.kid(tag).and_then(|n| n.attr("val"));
    Look {
        bold: toggle(rpr, "b"),
        italic: toggle(rpr, "i"),
        underline: toggle(rpr, "u"),
        strike: toggle(rpr, "strike"),
        caps: toggle(rpr, "caps"),
        // Half points.
        size: rpr
            .kid("sz")
            .and_then(|n| n.num("val"))
            .map(|v| v / 2.0 * 96.0 / 72.0),
        color: val("color").and_then(html::hex),
        back: val("highlight").and_then(highlight).or_else(|| {
            rpr.kid("shd")
                .and_then(|n| n.attr("fill"))
                .and_then(html::hex)
        }),
        font: rpr
            .kid("rFonts")
            .and_then(|n| n.attr("w:ascii").or_else(|| n.attr("hAnsi")))
            .map(str::to_string),
        raised: match val("vertAlign") {
            Some("superscript") => Some("super"),
            Some("subscript") => Some("sub"),
            _ => None,
        },
    }
}

fn para(ppr: &Node) -> Para {
    let ind = ppr.kid("ind");
    let sp = ppr.kid("spacing");
    let tight = toggle(ppr, "contextualSpacing") == Some(true);
    let get = |n: Option<&Node>, names: &[&str]| {
        names
            .iter()
            .find_map(|a| n.and_then(|n| n.num(a)))
            .map(twips)
    };
    Para {
        align: match ppr.kid("jc").and_then(|n| n.attr("val")) {
            Some("center") => Some("center"),
            Some("right" | "end") => Some("right"),
            Some("both" | "distribute") => Some("justify"),
            Some(_) => Some("left"),
            None => None,
        },
        left: get(ind, &["left", "start"]),
        right: get(ind, &["right", "end"]),
        first: get(ind, &["hanging"])
            .map(|v| -v)
            .or_else(|| get(ind, &["firstLine"])),
        before: if tight {
            Some(0.0)
        } else {
            get(sp, &["before"])
        },
        after: if tight {
            Some(0.0)
        } else {
            get(sp, &["after"])
        },
        line: sp
            .filter(|n| matches!(n.attr("lineRule"), None | Some("auto")))
            .and_then(|n| n.num("line"))
            .map(|v| v / 240.0 * 100.0),
        back: ppr
            .kid("shd")
            .and_then(|n| n.attr("fill"))
            .and_then(html::hex),
    }
}

#[derive(Default, Clone)]
struct Style {
    look: Look,
    para: Para,
    /// List id and level.
    list: (Option<String>, Option<usize>),
}

fn list_of(ppr: &Node) -> (Option<String>, Option<usize>) {
    let n = ppr.kid("numPr");
    (
        n.and_then(|n| n.kid("numId"))
            .and_then(|n| n.attr("val"))
            .map(str::to_string),
        n.and_then(|n| n.kid("ilvl"))
            .and_then(|n| n.num("val"))
            .map(|v| v as usize),
    )
}

impl Style {
    fn with(&self, ppr: Option<&Node>, rpr: Option<&Node>) -> Style {
        let mut s = self.clone();
        if let Some(p) = ppr {
            s.para = s.para.with(&para(p));
            let l = list_of(p);
            s.list = (l.0.or(s.list.0), l.1.or(s.list.1));
        }
        if let Some(r) = rpr {
            s.look = s.look.with(&look(r));
        }
        s
    }
}

struct Level {
    format: String,
    text: String,
    start: i64,
    para: Para,
}

struct Reader<'a> {
    pack: &'a Package<'a>,
    rels: HashMap<String, Rel>,
    styles: HashMap<String, Node>,
    base: Style,
    default_para: String,
    levels: HashMap<String, Vec<Level>>,
    counters: HashMap<String, [i64; 9]>,
    width: f64,
    /// The next block starts a new page.
    page_break: bool,
}

impl Reader<'_> {
    /// A style with all it is based on. `depth` stops styles based on
    /// themselves.
    fn style(&self, id: &str, depth: usize) -> Style {
        let Some(n) = self.styles.get(id).filter(|_| depth < 20) else {
            return self.base.clone();
        };
        let below = match n.kid("basedOn").and_then(|b| b.attr("val")) {
            Some(b) => self.style(b, depth + 1),
            None => self.base.clone(),
        };
        below.with(n.kid("pPr"), n.kid("rPr"))
    }

    /// Only what a character style itself sets.
    fn char_look(&self, id: &str, depth: usize) -> Look {
        let Some(n) = self.styles.get(id).filter(|_| depth < 20) else {
            return Look::default();
        };
        let below = n
            .kid("basedOn")
            .and_then(|b| b.attr("val"))
            .map(|b| self.char_look(b, depth + 1))
            .unwrap_or_default();
        n.kid("rPr").map(|r| below.with(&look(r))).unwrap_or(below)
    }

    /// The number or bullet in front of a list paragraph.
    fn marker(&mut self, id: &str, level: usize) -> Option<(String, Para)> {
        let levels = self.levels.get(id)?;
        let here = levels.get(level)?;
        let count = self.counters.entry(id.to_string()).or_insert([i64::MIN; 9]);
        count[level] = if count[level] == i64::MIN {
            here.start
        } else {
            count[level] + 1
        };
        for deeper in count.iter_mut().skip(level + 1) {
            *deeper = i64::MIN;
        }
        if here.format == "none" {
            return Some((String::new(), here.para.clone()));
        }
        if here.format == "bullet" {
            return Some((html::bullet(&here.text), here.para.clone()));
        }
        let mut text = here.text.clone();
        for (i, l) in levels.iter().enumerate().take(9) {
            let n = if count[i] == i64::MIN {
                l.start
            } else {
                count[i]
            };
            text = text.replace(&format!("%{}", i + 1), &html::list_number(n, &l.format));
        }
        Some((text, here.para.clone()))
    }

    fn paragraph(&mut self, p: &Node, extra: &mut Vec<String>) -> String {
        let ppr = p.kid("pPr");
        let id = ppr
            .and_then(|n| n.kid("pStyle"))
            .and_then(|n| n.attr("val"))
            .unwrap_or(&self.default_para)
            .to_string();
        let mut st = self.style(&id, 0);
        let own = ppr.map(para).unwrap_or_default();
        let mut inner = String::new();
        let (own_list, own_level) = ppr.map(list_of).unwrap_or_default();
        let list = own_list.or(st.list.0.clone()).filter(|l| l != "0");
        if let Some(list) = list {
            let level = own_level.or(st.list.1).unwrap_or(0).min(8);
            if let Some((mark, place)) = self.marker(&list, level) {
                st.para = st.para.with(&place);
                if !mark.is_empty() {
                    let plain = Look {
                        underline: None,
                        ..st.look.clone()
                    };
                    inner = html::span(&format!("{mark}\u{a0}\u{a0}"), &plain, None);
                }
            }
        }
        st.para = st.para.with(&own);
        if ppr.and_then(|n| toggle(n, "pageBreakBefore")) == Some(true) {
            self.page_break = true;
        }
        self.runs(p, &st.look, None, &mut inner, extra);
        st.para.wrap(&inner, &st.look)
    }

    fn runs(
        &mut self,
        n: &Node,
        base: &Look,
        link: Option<&str>,
        out: &mut String,
        extra: &mut Vec<String>,
    ) {
        for k in &n.kids {
            match k.tag() {
                "r" => {
                    let rpr = k.kid("rPr");
                    let mut l = base.clone();
                    if let Some(id) = rpr
                        .and_then(|r| r.kid("rStyle"))
                        .and_then(|s| s.attr("val"))
                    {
                        l = l.with(&self.char_look(id, 0));
                    }
                    if let Some(r) = rpr {
                        if toggle(r, "vanish") == Some(true) {
                            continue;
                        }
                        l = l.with(&look(r));
                    }
                    self.run(k, &l, link, out, extra);
                }
                "hyperlink" => {
                    let to = k
                        .attr("r:id")
                        .and_then(|id| self.rels.get(id))
                        .filter(|r| r.external)
                        .map(|r| r.target.clone());
                    self.runs(k, base, to.as_deref().or(link), out, extra);
                }
                "ins" | "smartTag" | "fldSimple" | "sdt" | "sdtContent" | "dir" | "bdo" => {
                    self.runs(k, base, link, out, extra)
                }
                "oMath" | "oMathPara" => {
                    out.push_str(&html::span(&k.all_text(), base, link));
                }
                _ => {}
            }
        }
    }

    fn run(
        &mut self,
        r: &Node,
        l: &Look,
        link: Option<&str>,
        out: &mut String,
        extra: &mut Vec<String>,
    ) {
        for k in &r.kids {
            match k.tag() {
                "t" => out.push_str(&html::span(&k.all_text(), l, link)),
                "tab" => out.push_str(&html::span("\t", l, None)),
                "noBreakHyphen" => out.push_str(&html::span("\u{2011}", l, link)),
                "cr" => out.push_str("<br/>"),
                "br" if k.attr("type") == Some("page") => self.page_break = true,
                "br" => out.push_str("<br/>"),
                "sym" => {
                    let c = k
                        .attr("char")
                        .and_then(|c| u32::from_str_radix(c, 16).ok())
                        .and_then(char::from_u32);
                    if let Some(c) = c {
                        out.push_str(&html::span(&html::bullet(&c.to_string()), l, link));
                    }
                }
                "drawing" | "pict" | "object" => self.drawing(k, out, extra),
                // The first choice is the modern drawing, the fallback a copy.
                "AlternateContent" => {
                    if let Some(c) = k.kid("Choice") {
                        self.run(c, l, link, out, extra);
                    }
                }
                _ => {}
            }
        }
    }

    fn drawing(&mut self, d: &Node, out: &mut String, extra: &mut Vec<String>) {
        let id = d
            .find("blip")
            .and_then(|b| b.attr("r:embed"))
            .or_else(|| d.find("imagedata").and_then(|b| b.attr("r:id")));
        if let Some(url) = id
            .and_then(|id| self.rels.get(id))
            .and_then(|r| self.pack.picture(&r.target))
        {
            let ext = d.find("extent");
            let (mut w, mut h) = (
                ext.and_then(|e| e.num("cx")).map(emu).unwrap_or(0.0),
                ext.and_then(|e| e.num("cy")).map(emu).unwrap_or(0.0),
            );
            if w > self.width {
                h *= self.width / w;
                w = self.width;
            }
            out.push_str(&html::image(&url, w, h));
        }
        // Text boxes float in Word; here they follow their paragraph.
        if let Some(t) = d.find("txbxContent") {
            let mut inner = Vec::new();
            self.blocks(t, &mut inner);
            extra.extend(inner);
        }
    }

    fn table(&mut self, t: &Node) -> String {
        let props = t.kid("tblPr");
        let grid: Vec<f64> = t
            .kid("tblGrid")
            .map(|g| {
                g.all("gridCol")
                    .map(|c| twips(c.num("w").unwrap_or(0.0)))
                    .collect()
            })
            .unwrap_or_default();
        let total: f64 = grid.iter().sum();
        let scale = if total > self.width {
            self.width / total
        } else {
            1.0
        };
        let bordered = |n: &Node| {
            n.kids
                .iter()
                .any(|b| !matches!(b.attr("val"), None | Some("nil" | "none")))
        };
        let mut border = match props.and_then(|p| p.kid("tblBorders")) {
            Some(b) => bordered(b),
            None => props
                .and_then(|p| p.kid("tblStyle"))
                .and_then(|s| s.attr("val"))
                .is_some_and(|s| s != "TableNormal"),
        };
        let mut rows: Vec<Vec<Cell>> = Vec::new();
        // Where the open vertical merge of each column started.
        let mut merges: HashMap<usize, (usize, usize)> = HashMap::new();
        for tr in t.all("tr") {
            let mut row = Vec::new();
            let mut col = tr
                .at(&["trPr", "gridBefore"])
                .and_then(|n| n.num("val"))
                .unwrap_or(0.0) as usize;
            for tc in tr.all("tc") {
                let pr = tc.kid("tcPr");
                let span = pr
                    .and_then(|p| p.kid("gridSpan"))
                    .and_then(|n| n.num("val"))
                    .unwrap_or(1.0)
                    .clamp(1.0, 64.0) as usize;
                border |= pr.and_then(|p| p.kid("tcBorders")).is_some_and(bordered);
                let at = col;
                col += span;
                match pr.and_then(|p| p.kid("vMerge")) {
                    Some(m) if m.attr("val") != Some("restart") => {
                        if let Some(&(r, c)) = merges.get(&at) {
                            if let Some(cell) = rows.get_mut(r).and_then(|x| x.get_mut(c)) {
                                cell.rows += 1;
                            }
                        }
                        continue;
                    }
                    Some(_) => {
                        merges.insert(at, (rows.len(), row.len()));
                    }
                    None => {
                        merges.remove(&at);
                    }
                }
                let mut blocks = Vec::new();
                self.blocks(tc, &mut blocks);
                row.push(Cell {
                    html: blocks.concat(),
                    cols: span,
                    rows: 1,
                    width: grid.iter().skip(at).take(span).sum::<f64>() * scale,
                    back: pr
                        .and_then(|p| p.kid("shd"))
                        .and_then(|n| n.attr("fill"))
                        .and_then(html::hex),
                    valign: match pr.and_then(|p| p.kid("vAlign")).and_then(|n| n.attr("val")) {
                        Some("center") => "middle",
                        Some("bottom") => "bottom",
                        _ => "top",
                    },
                });
            }
            rows.push(row);
        }
        let width = if total > 0.0 {
            total * scale
        } else {
            self.width
        };
        html::table(&rows, width, border.then_some("#a6a6a6"))
    }

    /// Paragraphs and tables inside `n`, for places that can't break pages.
    fn blocks(&mut self, n: &Node, out: &mut Vec<String>) {
        for k in &n.kids {
            self.block(k, out);
        }
    }

    fn block(&mut self, k: &Node, out: &mut Vec<String>) {
        match k.tag() {
            "p" => {
                let mut extra = Vec::new();
                let p = self.paragraph(k, &mut extra);
                out.push(p);
                out.extend(extra);
            }
            "tbl" => {
                let t = self.table(k);
                out.push(t);
            }
            "sdt" | "sdtContent" | "ins" | "customXml" => self.blocks(k, out),
            _ => {}
        }
    }

    fn body(&mut self, n: &Node, pages: &mut Pages) {
        for k in &n.kids {
            match k.tag() {
                "sdt" | "sdtContent" | "ins" | "customXml" => self.body(k, pages),
                "p" | "tbl" => {
                    // A break inside a paragraph moves what follows it.
                    if std::mem::take(&mut self.page_break) {
                        pages.next();
                    }
                    let mut out = Vec::new();
                    self.block(k, &mut out);
                    if k.at(&["pPr", "pageBreakBefore"]).is_some()
                        && std::mem::take(&mut self.page_break)
                    {
                        pages.next();
                    }
                    for b in out {
                        pages.add(&b);
                    }
                }
                _ => {}
            }
        }
    }
}

fn numbering(x: Option<Node>) -> HashMap<String, Vec<Level>> {
    let Some(x) = x else {
        return HashMap::new();
    };
    let level = |l: &Node| {
        let val = |t: &str| l.kid(t).and_then(|n| n.attr("val")).map(str::to_string);
        Level {
            format: val("numFmt").unwrap_or_else(|| "decimal".into()),
            text: val("lvlText").unwrap_or_default(),
            start: val("start").and_then(|s| s.parse().ok()).unwrap_or(1),
            para: l.kid("pPr").map(para).unwrap_or_default(),
        }
    };
    x.all("num")
        .filter_map(|n| {
            let id = n.attr("numId")?.to_string();
            let shape = n.kid("abstractNumId")?.attr("val")?;
            let mut levels: Vec<Level> = x
                .all("abstractNum")
                .find(|a| a.attr("abstractNumId") == Some(shape))?
                .all("lvl")
                .map(level)
                .collect();
            for o in n.all("lvlOverride") {
                let slot = o.num("ilvl").and_then(|i| levels.get_mut(i as usize));
                if let Some(slot) = slot {
                    if let Some(l) = o.kid("lvl") {
                        *slot = level(l);
                    }
                    if let Some(s) = o.kid("startOverride").and_then(|s| s.num("val")) {
                        slot.start = s as i64;
                    }
                }
            }
            Some((id, levels))
        })
        .collect()
}

pub fn read(pack: &Package) -> Result<Office, String> {
    let doc = pack
        .xml("word/document.xml")
        .ok_or("This file is damaged.")?;
    let body = doc.kid("body").ok_or("This file is damaged.")?;
    let styles = pack.xml("word/styles.xml").unwrap_or_default();
    let defaults = styles.kid("docDefaults");
    let base = Style {
        // Word's own fallback is 10 points.
        look: Look {
            size: Some(10.0 * 96.0 / 72.0),
            ..Default::default()
        },
        ..Default::default()
    }
    .with(
        defaults.and_then(|d| d.at(&["pPrDefault", "pPr"])),
        defaults.and_then(|d| d.at(&["rPrDefault", "rPr"])),
    );
    let sect = body.kid("sectPr");
    let page = sect
        .and_then(|s| s.kid("pgSz"))
        .and_then(|n| n.num("w"))
        .map(twips)
        .unwrap_or(794.0)
        .clamp(200.0, 4000.0);
    let margin = sect
        .and_then(|s| s.kid("pgMar"))
        .and_then(|n| n.num("left"))
        .map(twips)
        .unwrap_or(96.0)
        .clamp(16.0, page / 4.0);
    let default_para = styles
        .all("style")
        .find(|s| s.attr("type") == Some("paragraph") && s.attr("default") == Some("1"))
        .and_then(|s| s.attr("styleId"))
        .unwrap_or("Normal")
        .to_string();
    let mut reader = Reader {
        pack,
        rels: pack.rels("word/document.xml"),
        styles: styles
            .all("style")
            .filter_map(|s| Some((s.attr("styleId")?.to_string(), s.clone())))
            .collect(),
        base,
        default_para,
        levels: numbering(pack.xml("word/numbering.xml")),
        counters: HashMap::new(),
        width: page - 2.0 * margin,
        page_break: false,
    };
    let mut pages = Pages::default();
    reader.body(body, &mut pages);
    Ok(Office {
        kind: "document".into(),
        page_width: page,
        margin,
        pages: pages.finish(),
        ..Default::default()
    })
}
