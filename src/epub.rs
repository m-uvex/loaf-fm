//! EPUB books for the reader tab: unpacks the book into Loaf's cache and
//! returns its chapters in reading order. No XML crate: an EPUB's
//! container.xml and package file are simple enough to read by tag.

use serde::Serialize;
use std::fs;
use std::path::{Path, PathBuf};

use crate::util;

#[derive(Serialize, Default, Debug)]
pub struct Book {
    pub ok: bool,
    pub error: String,
    pub title: String,
    pub author: String,
    pub chapters: Vec<Chapter>,
}

#[derive(Serialize, Default, Debug, Clone)]
pub struct Chapter {
    pub title: String,
    /// Absolute path of the chapter's XHTML file in the cache.
    pub path: String,
    /// The chapter's folder as a file:// URL, so images resolve.
    pub base: String,
}

fn cache_dir_for(book: &Path) -> PathBuf {
    let mtime = fs::metadata(book)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let key = format!(
        "{}-{}",
        crate::pane::hex_path(&book.to_string_lossy()),
        mtime
    );
    util::cache_home().join("loaf").join("epub").join(key)
}

fn unpack(book: &Path, dest: &Path) -> Result<(), String> {
    if dest.join("META-INF/container.xml").exists() {
        return Ok(());
    }
    let _ = fs::remove_dir_all(dest);
    fs::create_dir_all(dest).map_err(|e| e.to_string())?;
    let zip = crate::zip::Zip::open(book)
        .map_err(|e| e.to_string())?
        .ok_or("This doesn't look like an EPUB book.")?;
    if let Err(e) = unzip(&zip, dest) {
        let _ = fs::remove_dir_all(dest);
        return Err(e);
    }
    if !dest.join("META-INF/container.xml").exists() {
        let _ = fs::remove_dir_all(dest);
        return Err("This doesn't look like an EPUB book.".into());
    }
    Ok(())
}

/// Extracts the book into `dest`. Entry names that would leave it are skipped.
fn unzip(zip: &crate::zip::Zip, dest: &Path) -> Result<(), String> {
    for name in zip.names() {
        let safe = !name.starts_with('/') && !name.split(['/', '\\']).any(|c| c == "..");
        if !safe || name.ends_with('/') {
            continue;
        }
        let Some(bytes) = zip.read(name) else {
            continue;
        };
        let target = dest.join(name);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        fs::write(&target, bytes).map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// Value of `name="..."` (or single quotes) inside one tag's text.
fn attr(tag: &str, name: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    let mut from = 0;
    while let Some(i) = lower[from..].find(name) {
        let at = from + i;
        let before_ok = at == 0 || lower.as_bytes()[at - 1].is_ascii_whitespace();
        let rest = &tag[at + name.len()..];
        let rest_trim = rest.trim_start();
        if before_ok && rest_trim.starts_with('=') {
            let v = rest_trim[1..].trim_start();
            let q = v.chars().next()?;
            if q == '"' || q == '\'' {
                let end = v[1..].find(q)?;
                return Some(v[1..1 + end].to_string());
            }
        }
        from = at + name.len();
    }
    None
}

/// Every `<name ...>` tag (opening part only) in `xml`, namespace prefix ignored.
fn tags<'a>(xml: &'a str, name: &str) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut i = 0;
    while let Some(lt) = xml[i..].find('<') {
        let start = i + lt + 1;
        let Some(gt) = xml[start..].find('>') else {
            break;
        };
        let tag = &xml[start..start + gt];
        let tname = tag
            .split(|c: char| c.is_whitespace() || c == '/')
            .next()
            .unwrap_or("");
        let local = tname.rsplit(':').next().unwrap_or("");
        if local.eq_ignore_ascii_case(name) {
            out.push(tag);
        }
        i = start + gt + 1;
    }
    out
}

/// Text of the first `<name>...</name>` element.
fn element_text(xml: &str, name: &str) -> String {
    let lower = xml.to_ascii_lowercase();
    for open in [format!("<{}", name), format!(":{}", name)] {
        let mut from = 0;
        while let Some(i) = lower[from..].find(&open) {
            let at = from + i;
            let after = lower
                .as_bytes()
                .get(at + open.len())
                .copied()
                .unwrap_or(b' ');
            if after == b'>' || after.is_ascii_whitespace() {
                if let Some(gt) = xml[at..].find('>') {
                    let body = &xml[at + gt + 1..];
                    if let Some(end) = body.find("</") {
                        return decode(body[..end].trim());
                    }
                }
            }
            from = at + open.len();
        }
    }
    String::new()
}

fn decode(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn file_url(dir: &Path) -> String {
    format!("file://{}/", crate::trash::encode_path(dir))
}

pub fn open(book: &Path) -> Book {
    let mut out = Book::default();
    let dir = cache_dir_for(book);
    if let Err(e) = unpack(book, &dir) {
        out.error = e;
        return out;
    }
    let container = fs::read_to_string(dir.join("META-INF/container.xml")).unwrap_or_default();
    let Some(opf_rel) = tags(&container, "rootfile")
        .into_iter()
        .find_map(|t| attr(t, "full-path"))
    else {
        out.error = "The book has no package file.".into();
        return out;
    };
    let opf_path = dir.join(percent_decode(&opf_rel));
    let opf = fs::read_to_string(&opf_path).unwrap_or_default();
    let opf_dir = opf_path.parent().unwrap_or(&dir).to_path_buf();
    out.title = element_text(&opf, "title");
    out.author = element_text(&opf, "creator");

    let manifest: Vec<(String, String)> = tags(&opf, "item")
        .into_iter()
        .filter_map(|t| Some((attr(t, "id")?, attr(t, "href")?)))
        .collect();
    for itemref in tags(&opf, "itemref") {
        let Some(id) = attr(itemref, "idref") else {
            continue;
        };
        if attr(itemref, "linear").as_deref() == Some("no") {
            continue;
        }
        let Some((_, href)) = manifest.iter().find(|(i, _)| *i == id) else {
            continue;
        };
        let href = href.split('#').next().unwrap_or(href);
        let path = opf_dir.join(percent_decode(href));
        if !path.is_file() {
            continue;
        }
        let text = fs::read_to_string(&path).unwrap_or_default();
        let mut title = element_text(&text, "h1");
        if title.is_empty() {
            title = element_text(&text, "h2");
        }
        if title.is_empty() {
            title = element_text(&text, "title");
        }
        let title = strip_tags(&title);
        out.chapters.push(Chapter {
            title,
            base: file_url(path.parent().unwrap_or(&opf_dir)),
            path: path.to_string_lossy().to_string(),
        });
    }
    if out.chapters.is_empty() {
        out.error = "The book has no readable chapters.".into();
        return out;
    }
    out.ok = true;
    out
}

fn strip_tags(s: &str) -> String {
    let mut out = String::new();
    let mut inside = false;
    for c in s.chars() {
        match c {
            '<' => inside = true,
            '>' => inside = false,
            _ if !inside => out.push(c),
            _ => {}
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// A chapter's body as rich text for Qt: the `<body>` contents without
/// scripts and styles (Qt's rich text ignores most CSS anyway).
pub fn chapter_html(path: &Path) -> String {
    let text = fs::read_to_string(path).unwrap_or_default();
    let lower = text.to_ascii_lowercase();
    let body = match lower.find("<body") {
        Some(b) => {
            let start = text[b..].find('>').map(|g| b + g + 1).unwrap_or(b);
            let end = lower.rfind("</body>").unwrap_or(text.len());
            &text[start..end.max(start)]
        }
        None => &text[..],
    };
    let mut out = body.to_string();
    for t in ["script", "style"] {
        loop {
            let l = out.to_ascii_lowercase();
            let Some(a) = l.find(&format!("<{}", t)) else {
                break;
            };
            let close = format!("</{}>", t);
            let b = l[a..]
                .find(&close)
                .map(|e| a + e + close.len())
                .unwrap_or(out.len());
            out.replace_range(a..b, "");
        }
    }
    out
}

/// A picture's width as Qt reads it, 0 when it can't tell.
pub fn image_width(file: &Path) -> u32 {
    crate::native::ffi::image_dimensions(&file.to_string_lossy())
        .split(|c: char| !c.is_ascii_digit())
        .next()
        .and_then(|w| w.parse().ok())
        .unwrap_or(0)
}

/// Rich text draws pictures at their own size, so wide ones get a width.
/// `width_of` is `image_width`; tests pass their own, because Qt's image
/// plugins crash on exit without an application object.
pub fn fit_images(html: &str, chapter: &Path, width: u32, width_of: fn(&Path) -> u32) -> String {
    let dir = chapter.parent().unwrap_or(Path::new("/"));
    let mut out = String::with_capacity(html.len());
    let mut rest = html;
    while let Some(at) = rest.to_ascii_lowercase().find("<img") {
        let end = rest[at..].find('>').map_or(rest.len(), |e| at + e + 1);
        let tag = &rest[at..end];
        out.push_str(&rest[..at]);
        let src = attr(tag, "src").unwrap_or_default();
        let file = dir.join(percent_decode(&src));
        if width_of(&file) > width {
            out.push_str(&format!("<img src=\"{src}\" width=\"{width}\"/>"));
        } else {
            out.push_str(tag);
        }
        rest = &rest[end..];
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn reads_attributes_and_elements() {
        let t = r#"item id="c1" href="text/ch%201.xhtml" media-type='application/xhtml+xml'"#;
        assert_eq!(attr(t, "id").as_deref(), Some("c1"));
        assert_eq!(attr(t, "href").as_deref(), Some("text/ch%201.xhtml"));
        assert_eq!(
            attr(t, "media-type").as_deref(),
            Some("application/xhtml+xml")
        );
        assert_eq!(percent_decode("ch%201.xhtml"), "ch 1.xhtml");
        let opf = "<metadata><dc:title>A &amp; B</dc:title><dc:creator id=\"x\">Ann</dc:creator></metadata>";
        assert_eq!(element_text(opf, "title"), "A & B");
        assert_eq!(element_text(opf, "creator"), "Ann");
        assert_eq!(
            tags(
                "<spine><itemref idref=\"a\"/><itemref idref=\"b\"/></spine>",
                "itemref"
            )
            .len(),
            2
        );
    }

    /// A stored (uncompressed) zip with the given files.
    fn crc32(data: &[u8]) -> u32 {
        !data.iter().fold(!0u32, |crc, byte| {
            (0..8).fold(crc ^ *byte as u32, |c, _| {
                (c >> 1) ^ (0xEDB8_8320 & (c & 1).wrapping_neg())
            })
        })
    }

    pub(crate) fn stored_zip(files: &[(&str, &str)]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut central = Vec::new();
        for (name, body) in files {
            let off = out.len() as u32;
            let crc = crc32(body.as_bytes()); // 7-Zip checks it
            out.extend_from_slice(&[0x50, 0x4b, 0x03, 0x04, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            out.extend_from_slice(&crc.to_le_bytes());
            out.extend_from_slice(&(body.len() as u32).to_le_bytes());
            out.extend_from_slice(&(body.len() as u32).to_le_bytes());
            out.extend_from_slice(&(name.len() as u16).to_le_bytes());
            out.extend_from_slice(&0u16.to_le_bytes());
            out.extend_from_slice(name.as_bytes());
            out.extend_from_slice(body.as_bytes());
            central
                .extend_from_slice(&[0x50, 0x4b, 0x01, 0x02, 20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            central.extend_from_slice(&crc.to_le_bytes());
            central.extend_from_slice(&(body.len() as u32).to_le_bytes());
            central.extend_from_slice(&(body.len() as u32).to_le_bytes());
            central.extend_from_slice(&(name.len() as u16).to_le_bytes());
            central.extend_from_slice(&[0; 12]);
            central.extend_from_slice(&off.to_le_bytes());
            central.extend_from_slice(name.as_bytes());
        }
        let cd_off = out.len() as u32;
        out.extend_from_slice(&central);
        out.extend_from_slice(&[0x50, 0x4b, 0x05, 0x06, 0, 0, 0, 0]);
        out.extend_from_slice(&(files.len() as u16).to_le_bytes());
        out.extend_from_slice(&(files.len() as u16).to_le_bytes());
        out.extend_from_slice(&(central.len() as u32).to_le_bytes());
        out.extend_from_slice(&cd_off.to_le_bytes());
        out.extend_from_slice(&[0, 0]);
        out
    }

    #[test]
    fn opens_a_book() {
        let base = std::env::temp_dir().join(format!("loaf-epub-book-{}", std::process::id()));
        fs::create_dir_all(&base).unwrap();
        let book = base.join("b.epub");
        fs::write(&book, stored_zip(&[
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", r#"<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#),
            ("OEBPS/content.opf", r#"<package><metadata><dc:title>Test Book</dc:title><dc:creator>Ann</dc:creator></metadata>
              <manifest><item id="a" href="one.xhtml"/><item id="b" href="two.xhtml"/></manifest>
              <spine><itemref idref="b"/><itemref idref="a"/></spine></package>"#),
            ("OEBPS/one.xhtml", "<html><body><h1>One</h1></body></html>"),
            ("OEBPS/two.xhtml", "<html><body><h2>Two</h2></body></html>"),
            ("../evil.txt", "no"),
        ])).unwrap();
        let b = open(&book);
        assert!(b.ok, "{b:?}");
        assert_eq!(b.title, "Test Book");
        assert_eq!(b.author, "Ann");
        let titles: Vec<_> = b.chapters.iter().map(|c| c.title.as_str()).collect();
        assert_eq!(titles, ["Two", "One"]);
        let _ = fs::remove_dir_all(cache_dir_for(&book));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn chapter_body_without_scripts() {
        let base = std::env::temp_dir().join(format!("loaf-epub-test-{}", std::process::id()));
        fs::create_dir_all(&base).unwrap();
        let p = base.join("c.xhtml");
        fs::write(&p, "<html><head><title>T</title></head><body><h1>One</h1><script>x()</script><p>Hi</p></body></html>").unwrap();
        assert_eq!(chapter_html(&p), "<h1>One</h1><p>Hi</p>");
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn wide_pictures_fit_the_page() {
        let base = std::env::temp_dir().join(format!("loaf-epub-img-{}", std::process::id()));
        fs::create_dir_all(&base).unwrap();
        for (name, w) in [("wide", 900), ("small", 40)] {
            let mut data = format!("P6 {w} 2 255\n").into_bytes();
            data.resize(data.len() + w * 2 * 3, 0);
            fs::write(base.join(format!("{name}.ppm")), data).unwrap();
        }
        let html = r#"<p>a</p><img src="wide.ppm" alt="x"/><img src="small.ppm"/><p>b</p>"#;
        fn ppm_width(file: &Path) -> u32 {
            let data = fs::read(file).unwrap_or_default();
            let head = String::from_utf8_lossy(&data[..data.len().min(32)]).into_owned();
            head.split_ascii_whitespace()
                .nth(1)
                .and_then(|w| w.parse().ok())
                .unwrap_or(0)
        }
        assert_eq!(
            fit_images(html, &base.join("c.xhtml"), 300, ppm_width),
            r#"<p>a</p><img src="wide.ppm" width="300"/><img src="small.ppm"/><p>b</p>"#
        );
        let _ = fs::remove_dir_all(&base);
    }
}
