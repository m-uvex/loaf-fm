//! Saving edits from the PDF tab. Markup becomes one stamp annotation per
//! page with a vector appearance, so the page's own content is untouched and
//! other PDF apps can still select or remove it. Pages can also be rotated
//! and deleted, and what a page already has can be changed (see pdfcontent).

use crate::pdfcontent::{self, Element, ElementEdit, Frame};
use lopdf::{Dictionary, Document, Object, ObjectId, Stream};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};

#[derive(Deserialize, Debug)]
pub struct PageEdit {
    /// 1-based page number in the file being edited.
    pub page: u32,
    /// Size as shown (after the page's own rotation), in points.
    pub w: f64,
    pub h: f64,
    /// The page's markup, replacing what Loaf saved on it before. None
    /// leaves the saved markup alone.
    #[serde(default)]
    pub items: Option<Vec<serde_json::Value>>,
    /// Changes to what the page already contains.
    #[serde(default)]
    pub elements: Vec<ElementEdit>,
    /// Extra clockwise quarter turns.
    #[serde(default)]
    pub rotate: i64,
    #[serde(default)]
    pub delete: bool,
}

/// Width and height in points of every page as shown, from `pdfinfo`.
pub fn parse_page_sizes(info: &str) -> Vec<[f64; 2]> {
    let mut out: Vec<[f64; 2]> = Vec::new();
    for line in info.lines() {
        let Some(rest) = line.strip_prefix("Page ") else {
            continue;
        };
        let words: Vec<&str> = rest.split_whitespace().collect();
        match words.as_slice() {
            [_, "size:", w, "x", h, ..] => {
                if let (Ok(w), Ok(h)) = (w.parse(), h.parse()) {
                    out.push([w, h]);
                }
            }
            [_, "rot:", r] if matches!(r.parse::<i64>(), Ok(90 | 270)) => {
                if let Some(last) = out.last_mut() {
                    last.swap(0, 1);
                }
            }
            _ => {}
        }
    }
    out
}

/// A page attribute, looked up through its parents when inherited.
pub fn inherited(doc: &Document, page: ObjectId, key: &[u8]) -> Option<Object> {
    let mut id = page;
    for _ in 0..64 {
        let dict = doc.get_dictionary(id).ok()?;
        if let Ok(v) = dict.get(key) {
            return doc.dereference(v).ok().map(|(_, o)| o.clone());
        }
        id = dict.get(b"Parent").and_then(Object::as_reference).ok()?;
    }
    None
}

fn rect_of(doc: &Document, page: ObjectId, key: &[u8]) -> Option<[f32; 4]> {
    let Object::Array(a) = inherited(doc, page, key)? else {
        return None;
    };
    let v: Vec<f32> = a
        .iter()
        .filter_map(|o| doc.dereference(o).ok()?.1.as_float().ok())
        .collect();
    let [a, b, c, d] = v.try_into().ok()?;
    Some([a.min(c), b.min(d), a.max(c), b.max(d)])
}

/// The visible part of a page: its crop box within the media box.
fn page_box(doc: &Document, page: ObjectId) -> [f32; 4] {
    let media = rect_of(doc, page, b"MediaBox").unwrap_or([0.0, 0.0, 612.0, 792.0]);
    match rect_of(doc, page, b"CropBox") {
        Some(c) => {
            let r = [
                c[0].max(media[0]),
                c[1].max(media[1]),
                c[2].min(media[2]),
                c[3].min(media[3]),
            ];
            if r[2] > r[0] && r[3] > r[1] {
                r
            } else {
                media
            }
        }
        None => media,
    }
}

fn page_rotation(doc: &Document, page: ObjectId) -> i64 {
    inherited(doc, page, b"Rotate")
        .and_then(|o| o.as_float().ok())
        .map(|r| (r as i64).rem_euclid(360) / 90 * 90)
        .unwrap_or(0)
}

/// Puts page `n` of `overlay` (already renumbered and copied into `doc`) on
/// `page` as a stamp annotation.
fn stamp(
    doc: &mut Document,
    page: ObjectId,
    overlay: &Document,
    n: u32,
    edit: &PageEdit,
) -> Result<(), String> {
    let source = *overlay
        .get_pages()
        .get(&n)
        .ok_or("The markup page is missing.")?;
    let bbox = rect_of(overlay, source, b"MediaBox").ok_or("The markup has no size.")?;
    let resources = inherited(overlay, source, b"Resources").unwrap_or(Dictionary::new().into());
    // The appearance is upright as the page is shown, so it turns against
    // the page's own rotation. Viewers then fit it to Rect.
    let matrix: [i64; 6] = match page_rotation(doc, page) {
        90 => [0, 1, -1, 0, 0, 0],
        180 => [-1, 0, 0, -1, 0, 0],
        270 => [0, -1, 1, 0, 0, 0],
        _ => [1, 0, 0, 1, 0, 0],
    };
    let mut form = Dictionary::new();
    form.set("Type", Object::Name(b"XObject".to_vec()));
    form.set("Subtype", Object::Name(b"Form".to_vec()));
    form.set("BBox", bbox.map(Object::from).to_vec());
    form.set("Matrix", matrix.map(Object::Integer).to_vec());
    form.set("Resources", resources);
    let mut stream = Stream::new(form, overlay.get_page_content(source));
    let _ = stream.compress();
    let form_id = doc.add_object(stream);

    let mut appearance = Dictionary::new();
    appearance.set("N", Object::Reference(form_id));
    let mut annot = Dictionary::new();
    annot.set("Type", Object::Name(b"Annot".to_vec()));
    annot.set("Subtype", Object::Name(b"Stamp".to_vec()));
    annot.set("Rect", page_box(doc, page).map(Object::from).to_vec());
    annot.set("F", Object::Integer(4)); // print
    annot.set("AP", appearance);
    let saved = SavedMarkup {
        turn: page_rotation(doc, page),
        w: edit.w,
        h: edit.h,
        items: edit.items.clone().unwrap_or_default(),
    };
    let saved = serde_json::to_vec(&saved).map_err(|e| e.to_string())?;
    annot.set("LoafMarkup", Object::string_literal(saved));
    annot.set("P", Object::Reference(page));
    let annot_id = doc.add_object(annot);

    let mut all = annotations(doc, page);
    all.push(Object::Reference(annot_id));
    set_annotations(doc, page, all)
}

/// Element numbers from here on are annotations, not page content.
const ANNOTATION: usize = 1 << 20;
const MARKUP: &[u8] = b"LoafMarkup";

fn frame(doc: &Document, page: ObjectId) -> Frame {
    Frame {
        bounds: page_box(doc, page),
        turn: page_rotation(doc, page),
    }
}

fn annotations(doc: &Document, page: ObjectId) -> Vec<Object> {
    doc.get_dictionary(page)
        .and_then(|d| d.get(b"Annots"))
        .and_then(|o| doc.dereference(o))
        .ok()
        .and_then(|(_, o)| o.as_array().ok())
        .cloned()
        .unwrap_or_default()
}

fn annotation<'a>(doc: &'a Document, o: &'a Object) -> Option<&'a Dictionary> {
    doc.dereference(o).ok()?.1.as_dict().ok()
}

fn rect(doc: &Document, dict: &Dictionary) -> Option<[f64; 4]> {
    let (_, o) = doc.dereference(dict.get(b"Rect").ok()?).ok()?;
    let v: Vec<f64> = o
        .as_array()
        .ok()?
        .iter()
        .filter_map(|o| Some(f64::from(doc.dereference(o).ok()?.1.as_float().ok()?)))
        .collect();
    v.try_into().ok()
}

/// Drawings, stamps and notes from other apps. Without its own appearance an
/// annotation is redrawn from other fields, so moving its box would do nothing.
fn foreign(doc: &Document, page: ObjectId) -> Vec<Element> {
    let f = frame(doc, page);
    let all = annotations(doc, page);
    let mut out = Vec::new();
    for (k, o) in all.iter().enumerate() {
        let Some(dict) = annotation(doc, o) else {
            continue;
        };
        let kind = dict
            .get(b"Subtype")
            .and_then(Object::as_name)
            .unwrap_or(b"");
        if [&b"Link"[..], b"Widget", b"Popup"].contains(&kind)
            || dict.has(MARKUP)
            || !dict.has(b"AP")
            || !matches!(o, Object::Reference(_))
        {
            continue;
        }
        let Some(r) = rect(doc, dict) else { continue };
        let (a, b) = (f.to_shown(r[0], r[1]), f.to_shown(r[2], r[3]));
        out.push(Element {
            i: ANNOTATION + k,
            kind: "markup",
            x: a.0.min(b.0),
            y: a.1.min(b.1),
            w: (a.0 - b.0).abs(),
            h: (a.1 - b.1).abs(),
            text: String::new(),
            fs: 0.0,
            color: String::new(),
            upright: true,
        });
    }
    out
}

fn edit_annotations(
    doc: &mut Document,
    page: ObjectId,
    edits: &[ElementEdit],
) -> Result<(), String> {
    let f = frame(doc, page);
    let mut all = annotations(doc, page);
    let mut gone = Vec::new();
    for e in edits {
        let k = e.i - ANNOTATION;
        let id = all
            .get(k)
            .and_then(|o| o.as_reference().ok())
            .ok_or("The page changed since it was opened.")?;
        if e.gone {
            gone.push(k);
            continue;
        }
        let (dx, dy) = f.delta(e.dx, e.dy);
        let dict = doc.get_dictionary(id).map_err(|e| e.to_string())?;
        let Some(r) = rect(doc, dict) else { continue };
        let moved = [r[0] + dx, r[1] + dy, r[2] + dx, r[3] + dy].map(Object::Real);
        doc.get_dictionary_mut(id)
            .map_err(|e| e.to_string())?
            .set("Rect", moved.to_vec());
    }
    let mut k = 0;
    all.retain(|_| {
        k += 1;
        !gone.contains(&(k - 1))
    });
    set_annotations(doc, page, all)
}

fn set_annotations(doc: &mut Document, page: ObjectId, all: Vec<Object>) -> Result<(), String> {
    doc.get_dictionary_mut(page)
        .map_err(|e| e.to_string())?
        .set("Annots", all);
    Ok(())
}

/// Markup Loaf saved on the page, to be edited again.
fn saved_markup(doc: &Document, page: ObjectId) -> Vec<serde_json::Value> {
    let turn = page_rotation(doc, page);
    let mut out = Vec::new();
    for o in annotations(doc, page) {
        let Some(dict) = annotation(doc, &o) else {
            continue;
        };
        let Some(text) = dict.get(MARKUP).ok().and_then(|o| o.as_str().ok()) else {
            continue;
        };
        let Ok(saved) = serde_json::from_slice::<SavedMarkup>(text) else {
            continue;
        };
        let quarters = (turn - saved.turn).rem_euclid(360) / 90;
        let mut size = (saved.w, saved.h);
        let mut items = saved.items;
        for _ in 0..quarters {
            for item in &mut items {
                turn_item(item, size.0 / size.1.max(1.0));
            }
            size = (size.1, size.0);
        }
        out.extend(items);
    }
    out
}

/// Turns an item with its page, clockwise. `aspect` is the page's width over
/// its height before the turn: stroke and text sizes are parts of the width.
fn turn_item(item: &mut serde_json::Value, aspect: f64) {
    if let Some(p) = item["p"].as_array_mut() {
        for i in (1..p.len()).step_by(2) {
            let x = p[i - 1].as_f64().unwrap_or(0.0);
            let y = p[i].as_f64().unwrap_or(0.0);
            p[i - 1] = (1.0 - y).into();
            p[i] = x.into();
        }
    }
    for key in ["w", "fs"] {
        if let Some(v) = item[key].as_f64() {
            item[key] = (v * aspect).into();
        }
    }
    if item["t"] == "text" {
        item["r"] = ((item["r"].as_i64().unwrap_or(0) + 3) % 4).into();
    }
}

#[derive(Serialize, Deserialize)]
struct SavedMarkup {
    /// The page's rotation and size as shown when the markup was drawn.
    turn: i64,
    w: f64,
    h: f64,
    items: Vec<serde_json::Value>,
}

fn drop_saved_markup(doc: &mut Document, page: ObjectId) -> Result<(), String> {
    let all = annotations(doc, page);
    let kept: Vec<Object> = all
        .iter()
        .filter(|o| !annotation(doc, o).is_some_and(|d| d.has(MARKUP)))
        .cloned()
        .collect();
    if kept.len() == all.len() {
        return Ok(());
    }
    set_annotations(doc, page, kept)
}

#[derive(Serialize, Default)]
struct PageInfo {
    elements: Vec<Element>,
    items: Vec<serde_json::Value>,
}

type Slots = Mutex<HashMap<String, Option<String>>>;
static JOBS: LazyLock<Slots> = LazyLock::new(Default::default);

/// Runs `work` once per key off the UI thread. "" until it is done.
fn job(key: String, work: impl FnOnce() -> String + Send + 'static) -> String {
    let mut jobs = JOBS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(done) = jobs.get(&key) {
        return done.clone().unwrap_or_default();
    }
    if jobs.len() > 400 {
        jobs.retain(|_, v| v.is_none());
    }
    jobs.insert(key.clone(), None);
    std::thread::spawn(move || {
        let out = work();
        let mut jobs = JOBS.lock().unwrap_or_else(|e| e.into_inner());
        jobs.insert(key, Some(out));
    });
    String::new()
}

/// What can be edited on a page, as JSON. "" while it is being read.
pub fn page_info(path: &Path, page: u32) -> String {
    let path = path.to_path_buf();
    let stamp = crate::editor::stat_mtime(&path);
    job(
        format!("info {page} {stamp} {}", path.display()),
        move || {
            let info = fs::read(&path)
                .ok()
                .and_then(|data| Document::load_mem(&data).ok())
                .filter(|doc| !doc.trailer.has(b"Encrypt"))
                .and_then(|doc| {
                    let id = *doc.get_pages().get(&page)?;
                    let mut elements = pdfcontent::elements(&doc, id, frame(&doc, id));
                    elements.extend(foreign(&doc, id));
                    Some(PageInfo {
                        elements,
                        items: saved_markup(&doc, id),
                    })
                })
                .unwrap_or_default();
            serde_json::to_string(&info).unwrap_or_else(|_| "{}".into())
        },
    )
}

fn preview_dir() -> PathBuf {
    std::env::temp_dir().join(format!("loaf-pdf-{}", std::process::id()))
}

pub fn remove_previews() {
    let _ = fs::remove_dir_all(preview_dir());
}

/// A one-page copy of a page with its elements edited and Loaf's own markup
/// taken off, for drawing under the live markup. "" until it is written,
/// "!" when it can't be.
pub fn preview(path: &Path, page: u32, elements_json: &str) -> String {
    use std::hash::{Hash, Hasher};
    use std::os::unix::fs::DirBuilderExt;
    let mut h = std::collections::hash_map::DefaultHasher::new();
    let stamp = crate::editor::stat_mtime(path);
    (path, page, elements_json, stamp).hash(&mut h);
    let out = preview_dir().join(format!("{:016x}.pdf", h.finish()));
    let (path, json) = (path.to_path_buf(), elements_json.to_string());
    job(format!("preview {}", out.display()), move || {
        let write = || -> Result<(), String> {
            let _ = fs::DirBuilder::new().mode(0o700).create(preview_dir());
            let data = fs::read(&path).map_err(|e| e.to_string())?;
            let mut doc = Document::load_mem(&data).map_err(|e| e.to_string())?;
            let pages = doc.get_pages();
            let id = *pages.get(&page).ok_or("That page is gone.")?;
            let edits: Vec<ElementEdit> = serde_json::from_str(&json).map_err(|e| e.to_string())?;
            edit_elements(&mut doc, id, &edits)?;
            drop_saved_markup(&mut doc, id)?;
            let others: Vec<u32> = pages.keys().copied().filter(|n| *n != page).collect();
            doc.delete_pages(&others);
            doc.prune_objects();
            doc.save(&out).map_err(|e| e.to_string())?;
            Ok(())
        };
        match write() {
            Ok(()) => out.to_string_lossy().into_owned(),
            Err(_) => "!".into(),
        }
    })
}

fn edit_elements(doc: &mut Document, page: ObjectId, edits: &[ElementEdit]) -> Result<(), String> {
    let (content, marks): (Vec<_>, Vec<_>) = edits.iter().cloned().partition(|e| e.i < ANNOTATION);
    let f = frame(doc, page);
    pdfcontent::apply(doc, page, f, &content)?;
    if marks.is_empty() {
        return Ok(());
    }
    edit_annotations(doc, page, &marks)
}

fn is_signed(doc: &Document) -> bool {
    doc.objects.values().any(|o| {
        o.as_dict()
            .is_ok_and(|d| d.has(b"ByteRange") && d.has(b"Contents"))
    })
}

/// Applies the edits to the PDF in `data`. `draw(json)` renders the markup
/// pages to a PDF.
pub fn apply(
    data: &[u8],
    edits: &[PageEdit],
    replacing: bool,
    draw: &dyn Fn(&str) -> Result<Vec<u8>, String>,
) -> Result<Vec<u8>, String> {
    let mut doc = Document::load_mem(data).map_err(|e| e.to_string())?;
    if doc.is_encrypted() || doc.trailer.has(b"Encrypt") {
        return Err("This PDF is protected and can't be edited.".into());
    }
    if replacing && is_signed(&doc) {
        return Err("This PDF is signed. Save a copy to keep the signature valid.".into());
    }
    let pages = doc.get_pages();

    for e in edits.iter().filter(|e| !e.delete) {
        let page = *pages.get(&e.page).ok_or("That page is gone.")?;
        edit_elements(&mut doc, page, &e.elements)?;
        if e.items.is_some() {
            drop_saved_markup(&mut doc, page)?;
        }
    }
    let drawn: Vec<&PageEdit> = edits
        .iter()
        .filter(|e| !e.delete && e.items.as_ref().is_some_and(|i| !i.is_empty()))
        .collect();
    if !drawn.is_empty() {
        let spec: Vec<_> = drawn
            .iter()
            .map(|e| serde_json::json!({ "w": e.w, "h": e.h, "items": e.items }))
            .collect();
        let bytes = draw(&serde_json::Value::Array(spec).to_string())?;
        let mut overlay = Document::load_mem(&bytes).map_err(|e| e.to_string())?;
        overlay.renumber_objects_with(doc.max_id + 1);
        doc.max_id = overlay.max_id;
        doc.objects
            .extend(overlay.objects.iter().map(|(id, o)| (*id, o.clone())));
        for (i, e) in drawn.iter().enumerate() {
            let page = *pages.get(&e.page).ok_or("That page is gone.")?;
            stamp(&mut doc, page, &overlay, i as u32 + 1, e)?;
        }
    }
    for e in edits.iter().filter(|e| e.rotate.rem_euclid(4) != 0) {
        if let Some(&page) = pages.get(&e.page) {
            let turned = (page_rotation(&doc, page) + e.rotate * 90).rem_euclid(360);
            doc.get_dictionary_mut(page)
                .map_err(|e| e.to_string())?
                .set("Rotate", turned);
        }
    }
    let gone: Vec<u32> = edits.iter().filter(|e| e.delete).map(|e| e.page).collect();
    if !gone.is_empty() {
        if gone.len() >= pages.len() {
            return Err("A PDF needs at least one page.".into());
        }
        doc.delete_pages(&gone);
    }
    let mut out = Vec::new();
    doc.save_to(&mut out).map_err(|e| e.to_string())?;
    Ok(out)
}

pub fn save(src: &Path, dest: &Path, edits_json: &str) -> Result<(), String> {
    let edits: Vec<PageEdit> = serde_json::from_str(edits_json).map_err(|e| e.to_string())?;
    let data = fs::read(src).map_err(|e| e.to_string())?;
    let out = apply(&data, &edits, src == dest, &|spec| {
        let tmp = std::env::temp_dir().join(format!("loaf-markup-{}.pdf", std::process::id()));
        let err = crate::native::ffi::annotation_pdf(&tmp.to_string_lossy(), spec);
        let bytes = fs::read(&tmp).map_err(|e| e.to_string());
        let _ = fs::remove_file(&tmp);
        if err.is_empty() {
            bytes
        } else {
            Err(err)
        }
    })?;
    crate::editor::write_file(dest, &out).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::dictionary;

    fn pdf(pages: usize, rotate: i64) -> Vec<u8> {
        let mut doc = Document::with_version("1.5");
        let tree = doc.new_object_id();
        let kids: Vec<Object> = (0..pages)
            .map(|i| {
                let content = doc.add_object(Stream::new(
                    Dictionary::new(),
                    format!("0 0 {} 10 re f", i + 1).into_bytes(),
                ));
                doc.add_object(dictionary! {
                    "Type" => "Page", "Parent" => tree, "Contents" => content,
                })
                .into()
            })
            .collect();
        // MediaBox and Rotate are inherited from the page tree.
        doc.objects.insert(
            tree,
            dictionary! {
                "Type" => "Pages", "Kids" => kids, "Count" => pages as i64,
                "MediaBox" => vec![0.into(), 0.into(), 300.into(), 400.into()],
                "Rotate" => rotate,
            }
            .into(),
        );
        let root = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => tree });
        doc.trailer.set("Root", root);
        let mut out = Vec::new();
        doc.save_to(&mut out).unwrap();
        out
    }

    fn edit(json: serde_json::Value) -> Vec<PageEdit> {
        serde_json::from_value(json).unwrap()
    }

    #[test]
    fn reads_page_sizes() {
        let s = "Pages:           2\nPage    1 size:  595.28 x 841.89 pts (A4)\nPage    1 rot:   0\nPage    2 size:  300 x 400 pts\nPage    2 rot:   90\n";
        assert_eq!(parse_page_sizes(s), vec![[595.28, 841.89], [400.0, 300.0]]);
    }

    #[test]
    fn stamps_rotates_and_deletes() {
        let edits = edit(serde_json::json!([
            { "page": 1, "w": 400, "h": 300, "items": [{ "t": "pen" }], "rotate": 1 },
            { "page": 2, "w": 400, "h": 300, "delete": true },
        ]));
        let out = apply(&pdf(3, 90), &edits, true, &|_| Ok(pdf(1, 0))).unwrap();
        let doc = Document::load_mem(&out).unwrap();
        let pages = doc.get_pages();
        assert_eq!(pages.len(), 2);
        assert_eq!(page_rotation(&doc, pages[&1]), 180);
        assert_eq!(page_rotation(&doc, pages[&2]), 90);
        let annots = doc.get_dictionary(pages[&1]).unwrap().get(b"Annots");
        let annot = annots.unwrap().as_array().unwrap()[0]
            .as_reference()
            .unwrap();
        let ap = doc.get_dictionary(annot).unwrap().get(b"AP").unwrap();
        let form = ap.as_dict().unwrap().get(b"N").unwrap();
        let form = doc.get_object(form.as_reference().unwrap()).unwrap();
        let form = form.as_stream().unwrap();
        // Drawn while the page was turned by 90, so it counters 90.
        let m = form.dict.get(b"Matrix").unwrap().as_array().unwrap();
        assert_eq!(m[1].as_i64().unwrap(), 1);
        assert!(doc
            .get_dictionary(pages[&2])
            .unwrap()
            .get(b"Annots")
            .is_err());
    }

    #[test]
    fn saved_markup_can_be_edited_again() {
        let item = serde_json::json!({ "t": "text", "p": [0.25, 0.1], "fs": 0.04, "s": "a) (b" });
        let first = edit(serde_json::json!([
            { "page": 1, "w": 300, "h": 400, "items": [item], "rotate": 1 },
        ]));
        let draw = |_: &str| Ok(pdf(1, 0));
        let out = apply(&pdf(1, 0), &first, true, &draw).unwrap();
        let doc = Document::load_mem(&out).unwrap();
        let items = saved_markup(&doc, doc.get_pages()[&1]);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["s"], "a) (b");
        assert_eq!(items[0]["p"], serde_json::json!([0.9, 0.25]));
        assert_eq!(items[0]["r"], 3);
        assert!((items[0]["fs"].as_f64().unwrap() - 0.03).abs() < 1e-9);

        let second = edit(serde_json::json!([{ "page": 1, "w": 400, "h": 300, "items": [] }]));
        let out = apply(&out, &second, true, &draw).unwrap();
        let doc = Document::load_mem(&out).unwrap();
        assert!(annotations(&doc, doc.get_pages()[&1]).is_empty());
    }

    #[test]
    fn keeps_one_page() {
        let edits = edit(serde_json::json!([{ "page": 1, "w": 1, "h": 1, "delete": true }]));
        assert!(apply(&pdf(1, 0), &edits, true, &|_| Err("unused".into())).is_err());
    }
}
