//! A small XML reader for Office and OpenDocument parts: builds a tree of
//! the elements, without namespaces, validation or external entities.

const MAX_DEPTH: usize = 160;

#[derive(Default, Debug, Clone)]
pub struct Node {
    /// As written, prefix included. Empty for a piece of text.
    pub name: String,
    pub attrs: Vec<(String, String)>,
    pub kids: Vec<Node>,
    pub text: String,
}

fn local(name: &str) -> &str {
    name.rsplit(':').next().unwrap_or(name)
}

impl Node {
    /// Element name without its prefix; "" for text.
    pub fn tag(&self) -> &str {
        local(&self.name)
    }

    /// Attribute by full name ("r:id"), or by local name with any prefix.
    pub fn attr(&self, name: &str) -> Option<&str> {
        self.attrs
            .iter()
            .find(|(k, _)| k == name)
            .or_else(|| {
                (!name.contains(':'))
                    .then(|| self.attrs.iter().find(|(k, _)| local(k) == name))
                    .flatten()
            })
            .map(|(_, v)| v.as_str())
    }

    pub fn num(&self, name: &str) -> Option<f64> {
        self.attr(name)?.trim().parse().ok()
    }

    pub fn kid(&self, tag: &str) -> Option<&Node> {
        self.kids.iter().find(|k| k.tag() == tag)
    }

    pub fn all<'a>(&'a self, tag: &'a str) -> impl Iterator<Item = &'a Node> + 'a {
        self.kids.iter().filter(move |k| k.tag() == tag)
    }

    pub fn at(&self, path: &[&str]) -> Option<&Node> {
        path.iter().try_fold(self, |n, tag| n.kid(tag))
    }

    /// First element with this name anywhere below, in document order.
    pub fn find(&self, tag: &str) -> Option<&Node> {
        self.kids
            .iter()
            .find_map(|k| if k.tag() == tag { Some(k) } else { k.find(tag) })
    }

    pub fn all_text(&self) -> String {
        let mut out = self.text.clone();
        for k in &self.kids {
            out.push_str(&k.all_text());
        }
        out
    }
}

fn decode(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let end = rest.find(';').filter(|e| *e <= 10);
        let c = end.and_then(|e| match &rest[1..e] {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            n => {
                let v = match n.strip_prefix("#x").or(n.strip_prefix("#X")) {
                    Some(hex) => u32::from_str_radix(hex, 16).ok(),
                    None => n.strip_prefix('#').and_then(|d| d.parse().ok()),
                };
                v.and_then(char::from_u32)
            }
        });
        match (c, end) {
            (Some(c), Some(e)) => {
                out.push(c);
                rest = &rest[e + 1..];
            }
            _ => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

fn attributes(mut s: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    while let Some(eq) = s.find('=') {
        let name = s[..eq].trim().to_string();
        let v = s[eq + 1..].trim_start();
        let Some(quote) = v.chars().next().filter(|c| *c == '"' || *c == '\'') else {
            break;
        };
        let Some(end) = v[1..].find(quote) else { break };
        out.push((name, decode(&v[1..1 + end])));
        s = &v[end + 2..];
    }
    out
}

/// End of the tag that starts at `s[0] == '<'`; quoted values may hold '>'.
fn tag_end(s: &str) -> Option<usize> {
    let mut quote = None;
    for (i, b) in s.bytes().enumerate() {
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'"' || b == b'\'' => quote = Some(b),
            None if b == b'>' => return Some(i),
            None => {}
        }
    }
    None
}

/// The root element, or None when there isn't one.
pub fn parse(bytes: &[u8]) -> Option<Node> {
    let owned = String::from_utf8_lossy(bytes);
    let mut s: &str = &owned;
    let mut stack = vec![Node::default()];
    // Too deep to be a real document: such elements are dropped, so walking
    // the tree can't overflow the stack.
    fn close(stack: &mut Vec<Node>) {
        if stack.len() > 1 {
            let done = stack.pop().unwrap_or_default();
            if stack.len() < MAX_DEPTH {
                if let Some(parent) = stack.last_mut() {
                    parent.kids.push(done);
                }
            }
        }
    }
    fn add_text(stack: &mut [Node], text: String) {
        // Line breaks between elements are only indentation.
        if text.is_empty() || (text.contains('\n') && text.trim().is_empty()) {
            return;
        }
        if let Some(top) = stack.last_mut() {
            top.kids.push(Node {
                text,
                ..Default::default()
            });
        }
    }
    while let Some(lt) = s.find('<') {
        add_text(&mut stack, decode(&s[..lt]));
        s = &s[lt..];
        if let Some(rest) = s.strip_prefix("<!--") {
            s = rest.find("-->").map(|e| &rest[e + 3..]).unwrap_or("");
        } else if let Some(rest) = s.strip_prefix("<![CDATA[") {
            let end = rest.find("]]>").unwrap_or(rest.len());
            add_text(&mut stack, rest[..end].to_string());
            s = rest.get(end + 3..).unwrap_or("");
        } else {
            let Some(end) = tag_end(s) else { break };
            let tag = &s[1..end];
            s = &s[end + 1..];
            if tag.starts_with('?') || tag.starts_with('!') {
                continue;
            }
            if tag.starts_with('/') {
                close(&mut stack);
                continue;
            }
            let empty = tag.ends_with('/');
            let tag = tag.trim_end_matches('/');
            let split = tag.find(char::is_whitespace).unwrap_or(tag.len());
            stack.push(Node {
                name: tag[..split].to_string(),
                attrs: attributes(&tag[split..]),
                ..Default::default()
            });
            if empty {
                close(&mut stack);
            }
        }
    }
    while stack.len() > 1 {
        close(&mut stack);
    }
    stack.pop()?.kids.into_iter().find(|k| !k.name.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_elements_attributes_and_entities() {
        let n = parse(b"<?xml version='1.0'?><!-- x --><w:a w:v=\"1 &gt; 0\" r:id='q'>\n <w:t> a&amp;b&#x131; </w:t><b/></w:a>").unwrap();
        assert_eq!(n.tag(), "a");
        assert_eq!(n.attr("v"), Some("1 > 0"));
        assert_eq!(n.attr("r:id"), Some("q"));
        assert_eq!(n.kid("t").unwrap().all_text(), " a&bı ");
        assert!(n.kid("b").is_some());
    }

    #[test]
    fn deep_or_broken_input_is_survivable() {
        assert!(parse(&b"<a>".repeat(200_000)).is_some());
        assert!(parse(b"</a></a><").is_none());
        assert!(parse(b"").is_none());
        parse("<a b=\"ü".as_bytes());
    }
}
