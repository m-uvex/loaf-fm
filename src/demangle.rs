//! Demangling for the binary inspector: Rust's legacy and v0 mangling and
//! C++'s Itanium mangling, as `nm -C` would show them.
//!
//! Best effort: every construct that is not understood makes the whole
//! demangling fail with `None`, and the caller shows the raw symbol. A wrong
//! name would be worse than a raw one.

/// Rust (v0 and legacy) and C++ (Itanium). `None` when `name` is not
/// mangled, or uses something this demangler does not understand.
pub fn demangle(name: &str) -> Option<String> {
    if let Some(inner) = name.strip_prefix("__R").or_else(|| name.strip_prefix("_R")) {
        return v0(inner);
    }
    if let Some(rest) = name.strip_prefix("_Z") {
        // Rust's legacy mangling is a plain Itanium nested name. A trailing
        // `17h<16 hex digits>` segment is its symbol hash, and `$…$` is its
        // identifier escaping; both are unambiguous Rust markers.
        if (has_legacy_hash(rest) || rest.contains('$')) && rest.starts_with('N') {
            if let Some(demangled) = legacy_rust(rest) {
                return Some(demangled);
            }
        }
        return itanium(rest);
    }
    None
}

/// `…17h0123456789abcdefE`: a Rust legacy symbol hash before the final `E`.
/// A linker suffix (`.cold.1`, `.llvm.…`) may follow the `E`.
fn has_legacy_hash(rest: &str) -> bool {
    let Some(e) = rest.rfind('E') else {
        return false;
    };
    let tail = &rest[e + 1..];
    if !tail.is_empty() && !tail.starts_with('.') {
        return false;
    }
    let b = &rest.as_bytes()[..e];
    if b.len() < 19 {
        return false;
    }
    let seg = &b[b.len() - 19..];
    seg[0] == b'1'
        && seg[1] == b'7'
        && seg[2] == b'h'
        && seg[3..].iter().all(|b| b.is_ascii_hexdigit())
}

/// Rust legacy mangling: `_ZN` + length-prefixed segments + `E`, with
/// `$…$` escapes and a trailing symbol hash.
fn legacy_rust(rest: &str) -> Option<String> {
    let rest = rest.strip_prefix("NK").or_else(|| rest.strip_prefix('N'))?;
    let mut parts: Vec<&str> = Vec::new();
    let mut rest = rest;
    while !rest.starts_with('E') {
        let split = rest.find(|c: char| !c.is_ascii_digit())?;
        if split == 0 {
            return None;
        }
        let len: usize = rest[..split].parse().ok()?;
        let end = split.checked_add(len)?;
        if end > rest.len() {
            return None;
        }
        parts.push(&rest[split..end]);
        rest = &rest[end..];
    }
    let rest = &rest[1..];
    if !(rest.is_empty() || rest.starts_with('.')) {
        return None;
    }
    // A trailing `h…` segment of 16 hex digits is the symbol hash.
    let is_hash = |s: &str| {
        s.len() == 17 && s.starts_with('h') && s[1..].bytes().all(|b| b.is_ascii_hexdigit())
    };
    let kept = match parts.last() {
        Some(last) if is_hash(last) => &parts[..parts.len() - 1],
        _ => &parts[..],
    };
    let joined = kept
        .iter()
        .map(|p| unescape_rust(p))
        .collect::<Vec<String>>()
        .join("::");
    Some(if rest.is_empty() {
        joined
    } else {
        format!("{joined}{rest}")
    })
}

/// Decodes Rust's legacy `$…$` identifier escapes (`$LT$` → `<`, `$u20$` →
/// space, ...). Unknown escapes are kept as written.
fn unescape_rust(s: &str) -> String {
    if !s.contains('$') {
        return s.to_string();
    }
    let simple = |inner: &str| -> Option<String> {
        match inner {
            "LT" => Some("<".into()),
            "GT" => Some(">".into()),
            "LP" => Some("(".into()),
            "RP" => Some(")".into()),
            "SP" => Some(" ".into()),
            "BP" => Some("*".into()),
            "RF" => Some("&".into()),
            "C" => Some(",".into()),
            _ => inner
                .strip_prefix('u')
                .and_then(|hex| u32::from_str_radix(hex, 16).ok())
                .and_then(char::from_u32)
                .map(|c| c.to_string()),
        }
    };
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(dollar) = rest.find('$') {
        let after = &rest[dollar + 1..];
        if let Some(close) = after.find('$') {
            if let Some(replacement) = simple(&after[..close]) {
                out.push_str(&rest[..dollar]);
                out.push_str(&replacement);
                rest = &after[close + 1..];
                continue;
            }
        }
        out.push_str(&rest[..dollar + 1]);
        rest = &rest[dollar + 1..];
    }
    out.push_str(rest);
    out
}

// ---------------------------------------------------------------------------
// Rust v0 (RFC 2603)
// ---------------------------------------------------------------------------

/// v0 demangler. The trick that keeps this small: back references (`B…_`)
/// are byte offsets into the mangled string, so they re-parse from that
/// position instead of consulting a table.
fn v0(inner: &str) -> Option<String> {
    // Paths always start with an uppercase letter.
    if !inner.starts_with(|c: char| c.is_ascii_uppercase()) {
        return None;
    }
    let mut p = V0 {
        b: inner.as_bytes(),
        pos: 0,
        out: String::new(),
        skipping: 0,
        lifetimes: 0,
        depth: 0,
    };
    p.path(true)?;
    // The instantiating crate, when present, is parsed but not shown.
    if p.b.get(p.pos).is_some_and(u8::is_ascii_uppercase) {
        p.skipping += 1;
        let r = p.path(false);
        p.skipping -= 1;
        r?;
    }
    let rest = std::str::from_utf8(&p.b[p.pos..]).ok()?;
    if !(rest.is_empty() || rest.starts_with('.') || rest.starts_with('$')) {
        return None;
    }
    if !rest.is_empty() {
        p.print(rest);
    }
    Some(p.out)
}

struct V0<'a> {
    b: &'a [u8],
    pos: usize,
    out: String,
    /// > 0 while an `impl` path or crate is parsed but not shown.
    skipping: u32,
    /// Lifetimes bound by `for<...>` around the current entity.
    lifetimes: u32,
    depth: u32,
}

impl V0<'_> {
    const MAX_DEPTH: u32 = 500;

    fn print(&mut self, s: &str) {
        if self.skipping == 0 {
            self.out.push_str(s);
        }
    }

    fn eat(&mut self, b: u8) -> bool {
        if self.b.get(self.pos) == Some(&b) {
            self.pos += 1;
            true
        } else {
            false
        }
    }

    fn next(&mut self) -> Option<u8> {
        let b = *self.b.get(self.pos)?;
        self.pos += 1;
        Some(b)
    }

    fn peek(&self) -> Option<u8> {
        self.b.get(self.pos).copied()
    }

    /// Base 62: `_` alone is 0, digits are the value plus one.
    fn integer_62(&mut self) -> Option<u64> {
        if self.eat(b'_') {
            return Some(0);
        }
        let mut x: u64 = 0;
        while !self.eat(b'_') {
            let d = match self.peek()? {
                d @ b'0'..=b'9' => d - b'0',
                d @ b'a'..=b'z' => 10 + (d - b'a'),
                d @ b'A'..=b'Z' => 36 + (d - b'A'),
                _ => return None,
            } as u64;
            self.pos += 1;
            x = x.checked_mul(62)?.checked_add(d)?;
        }
        x.checked_add(1)
    }

    /// An optional `<tag><base 62>` pair, absent meaning 0.
    fn opt_integer_62(&mut self, tag: u8) -> Option<u64> {
        if !self.eat(tag) {
            return Some(0);
        }
        self.integer_62()?.checked_add(1)
    }

    fn disambiguator(&mut self) -> Option<u64> {
        self.opt_integer_62(b's')
    }

    /// A length-prefixed identifier: decimal length, optional `_`
    /// separator, then that many bytes. A `u` prefix means Punycode, which
    /// is rare enough to give up on.
    fn ident(&mut self) -> Option<String> {
        if self.eat(b'u') {
            return None; // Punycode-encoded Unicode identifier
        }
        let mut len: usize = 0;
        let mut digits = 0;
        while let Some(d) = self.peek() {
            if !d.is_ascii_digit() {
                break;
            }
            len = len.checked_mul(10)?.checked_add((d - b'0') as usize)?;
            self.pos += 1;
            digits += 1;
        }
        if digits == 0 {
            return None;
        }
        self.eat(b'_');
        let start = self.pos;
        let end = start.checked_add(len)?;
        if end > self.b.len() {
            return None;
        }
        self.pos = end;
        Some(String::from_utf8_lossy(&self.b[start..end]).into_owned())
    }

    /// Hex nibbles terminated by `_`.
    fn hex_nibbles(&mut self) -> Option<&[u8]> {
        let start = self.pos;
        loop {
            match self.next()? {
                b'0'..=b'9' | b'a'..=b'f' => {}
                b'_' => break,
                _ => return None,
            }
        }
        Some(&self.b[start..self.pos - 1])
    }

    /// An unsigned value from hex nibbles, printed as decimal when it fits
    /// in a u64 (else `0x…`), with its type attached.
    fn const_uint(&mut self, ty: &str) -> Option<()> {
        let hex = self.hex_nibbles()?;
        let trimmed = trim_leading(hex, b'0');
        let value: Option<u64> = if trimmed.len() > 16 {
            None
        } else {
            let mut v: u64 = 0;
            for nibble in trimmed {
                v = (v << 4) | (*nibble as char).to_digit(16)? as u64;
            }
            Some(v)
        };
        match value {
            Some(v) => self.print(&format!("{v}{ty}")),
            None => {
                let raw = String::from_utf8_lossy(trimmed).into_owned();
                self.print(&format!("0x{raw}{ty}"));
            }
        }
        Some(())
    }

    fn basic_type(tag: u8) -> Option<&'static str> {
        Some(match tag {
            b'b' => "bool",
            b'c' => "char",
            b'e' => "str",
            b'u' => "()",
            b'a' => "i8",
            b's' => "i16",
            b'l' => "i32",
            b'x' => "i64",
            b'n' => "i128",
            b'i' => "isize",
            b'h' => "u8",
            b't' => "u16",
            b'm' => "u32",
            b'y' => "u64",
            b'o' => "u128",
            b'j' => "usize",
            b'f' => "f32",
            b'd' => "f64",
            b'z' => "!",
            b'p' => "_",
            b'v' => "...",
            _ => return None,
        })
    }

    fn lifetime(&mut self, index: u64) -> Option<()> {
        if self.skipping != 0 {
            return Some(());
        }
        self.print("'");
        if index == 0 {
            self.print("_");
            return Some(());
        }
        match (self.lifetimes as u64).checked_sub(index) {
            Some(depth) if depth < 26 => {
                let c = (b'a' + depth as u8) as char;
                self.print(&c.to_string());
            }
            Some(depth) => self.print(&format!("_{depth}")),
            None => return None,
        }
        Some(())
    }

    /// Late-bound lifetimes of a `for<'a, …>` binder around the closure.
    fn in_binder(&mut self, f: impl FnOnce(&mut Self) -> Option<()>) -> Option<()> {
        let bound = self.opt_integer_62(b'G')?;
        if bound > 0 && self.skipping == 0 {
            self.print("for<");
            for _ in 0..bound {
                if self.lifetimes > 0 {
                    self.print(", ");
                }
                self.lifetimes += 1;
                self.lifetime(1)?;
            }
            self.print("> ");
        }
        let r = f(self);
        self.lifetimes -= (bound as u32).min(self.lifetimes);
        r
    }

    fn path(&mut self, in_value: bool) -> Option<()> {
        self.depth += 1;
        if self.depth > Self::MAX_DEPTH {
            self.depth -= 1;
            return None;
        }
        let r = self.path_inner(in_value);
        self.depth -= 1;
        r
    }

    fn path_inner(&mut self, in_value: bool) -> Option<()> {
        let tag = self.next()?;
        match tag {
            b'C' => {
                let _dis = self.disambiguator()?;
                let name = self.ident()?;
                self.print(&name);
            }
            b'N' => {
                let ns = match self.next()? {
                    ns @ b'A'..=b'Z' => Some(ns),
                    b'a'..=b'z' => None,
                    _ => return None,
                };
                self.path(in_value)?;
                let dis = self.disambiguator()?;
                let name = self.ident()?;
                match ns {
                    Some(ns) => {
                        self.print("::{");
                        match ns {
                            b'C' => self.print("closure"),
                            b'S' => self.print("shim"),
                            other => self.print(&(other as char).to_string()),
                        }
                        if !name.is_empty() {
                            self.print(&format!(":{name}"));
                        }
                        self.print(&format!("#{dis}"));
                        self.print("}");
                    }
                    None => {
                        if !name.is_empty() {
                            self.print(&format!("::{name}"));
                        }
                    }
                }
            }
            b'M' | b'X' | b'Y' => {
                // Impl and trait-impl roots. The impl's own path is parsed
                // but not shown; only the self type and, for X/Y, the trait.
                if tag != b'Y' {
                    let _dis = self.disambiguator()?;
                    self.skipping += 1;
                    let r = self.path(false);
                    self.skipping -= 1;
                    r?;
                }
                self.print("<");
                self.type_()?;
                if tag == b'X' || tag == b'Y' {
                    self.print(" as ");
                    self.path(false)?;
                }
                self.print(">");
            }
            b'I' => {
                self.path(in_value)?;
                if in_value {
                    self.print("::");
                }
                self.print("<");
                self.sep_list(Self::generic_arg, ", ")?;
                self.print(">");
            }
            b'B' => {
                let offset = self.backref()?;
                let saved = self.pos;
                self.pos = offset as usize;
                self.path(in_value)?;
                self.pos = saved;
            }
            _ => return None,
        }
        Some(())
    }

    /// `B<base 62>_`: a byte offset that must point before the backref.
    fn backref(&mut self) -> Option<u64> {
        let start = (self.pos - 1) as u64;
        let i = self.integer_62()?;
        if i >= start {
            return None;
        }
        Some(i)
    }

    fn generic_arg(&mut self) -> Option<()> {
        if self.eat(b'L') {
            let lt = self.integer_62()?;
            self.lifetime(lt)
        } else if self.eat(b'K') {
            self.const_(false)
        } else {
            self.type_()
        }
    }

    /// List elements until `E`.
    fn sep_list(&mut self, mut f: impl FnMut(&mut Self) -> Option<()>, sep: &str) -> Option<usize> {
        let mut count = 0;
        while self.peek().is_some() && !self.eat(b'E') {
            if count > 0 {
                self.print(sep);
            }
            f(self)?;
            count += 1;
        }
        Some(count)
    }

    fn type_(&mut self) -> Option<()> {
        self.depth += 1;
        if self.depth > Self::MAX_DEPTH {
            self.depth -= 1;
            return None;
        }
        let r = self.type_inner();
        self.depth -= 1;
        r
    }

    fn type_inner(&mut self) -> Option<()> {
        let tag = self.next()?;
        if let Some(ty) = Self::basic_type(tag) {
            self.print(ty);
            return Some(());
        }
        match tag {
            b'R' | b'Q' => {
                self.print("&");
                if self.eat(b'L') {
                    let lt = self.integer_62()?;
                    if lt != 0 {
                        self.lifetime(lt)?;
                        self.print(" ");
                    }
                }
                if tag == b'Q' {
                    self.print("mut ");
                }
                self.type_()?;
            }
            b'P' | b'O' => {
                self.print("*");
                if tag == b'O' {
                    self.print("mut ");
                } else {
                    self.print("const ");
                }
                self.type_()?;
            }
            b'A' | b'S' => {
                self.print("[");
                self.type_()?;
                if tag == b'A' {
                    self.print("; ");
                    self.const_(true)?;
                }
                self.print("]");
            }
            b'T' => {
                self.print("(");
                let count = self.sep_list(Self::type_, ", ")?;
                if count == 1 {
                    self.print(",");
                }
                self.print(")");
            }
            b'F' => self.in_binder(|this| {
                let is_unsafe = this.eat(b'U');
                let abi = if this.eat(b'K') {
                    if this.eat(b'C') {
                        Some("C".to_string())
                    } else {
                        let abi = this.ident()?;
                        if abi.is_empty() {
                            return None;
                        }
                        Some(abi)
                    }
                } else {
                    None
                };
                if is_unsafe {
                    this.print("unsafe ");
                }
                if let Some(abi) = abi {
                    this.print(&format!("extern \"{}\" ", abi.replace('_', "-")));
                }
                this.print("fn(");
                this.sep_list(Self::type_, ", ")?;
                this.print(")");
                if !this.eat(b'u') {
                    this.print(" -> ");
                    this.type_()?;
                }
                Some(())
            })?,
            b'D' => {
                self.print("dyn ");
                self.in_binder(|this| {
                    this.sep_list(Self::dyn_trait, " + ")?;
                    Some(())
                })?;
                if !self.eat(b'L') {
                    return None;
                }
                let lt = self.integer_62()?;
                if lt != 0 {
                    self.print(" + ");
                    self.lifetime(lt)?;
                }
            }
            b'B' => {
                let offset = self.backref()?;
                let saved = self.pos;
                self.pos = offset as usize;
                self.type_()?;
                self.pos = saved;
            }
            // A path in type position.
            _ => {
                self.pos -= 1;
                self.path(false)?;
            }
        }
        Some(())
    }

    /// A trait in a `dyn` bound, keeping `Trait<…>` open for associated
    /// type bindings (`p` entries).
    fn dyn_trait(&mut self) -> Option<()> {
        let mut open = if self.eat(b'B') {
            let offset = self.backref()?;
            let saved = self.pos;
            self.pos = offset as usize;
            let r = self.dyn_trait();
            self.pos = saved;
            r?;
            false
        } else if self.eat(b'I') {
            self.path(false)?;
            self.print("<");
            self.sep_list(Self::generic_arg, ", ")?;
            true
        } else {
            self.path(false)?;
            false
        };
        while self.eat(b'p') {
            if !open {
                self.print("<");
                open = true;
            } else {
                self.print(", ");
            }
            let name = self.ident()?;
            self.print(&name);
            self.print(" = ");
            if self.eat(b'K') {
                self.const_(false)?;
            } else {
                self.type_()?;
            }
        }
        if open {
            self.print(">");
        }
        Some(())
    }

    fn const_(&mut self, in_value: bool) -> Option<()> {
        self.depth += 1;
        if self.depth > Self::MAX_DEPTH {
            self.depth -= 1;
            return None;
        }
        let r = self.const_inner(in_value);
        self.depth -= 1;
        r
    }

    fn const_inner(&mut self, in_value: bool) -> Option<()> {
        let tag = self.next()?;
        // Nested (non-literal) values need braces around them, except when
        // they already sit inside another value.
        let mut opened = false;
        let mut open_brace = |this: &mut Self| {
            if !in_value {
                opened = true;
                this.print("{");
            }
        };
        match tag {
            b'p' => self.print("_"),
            b'h' | b't' | b'm' | b'y' | b'o' | b'j' => {
                let ty = Self::basic_type(tag)?;
                self.const_uint(ty)?;
            }
            b'a' | b's' | b'l' | b'x' | b'n' | b'i' => {
                let ty = Self::basic_type(tag)?;
                if self.eat(b'n') {
                    self.print("-");
                }
                self.const_uint(ty)?;
            }
            b'b' => match self.hex_nibbles()? {
                b"0" => self.print("false"),
                b"1" => self.print("true"),
                _ => return None,
            },
            b'c' => {
                let hex = self.hex_nibbles()?;
                let mut v: u32 = 0;
                for nibble in trim_leading(hex, b'0') {
                    v = (v << 4) | (*nibble as char).to_digit(16)?;
                }
                let c = char::from_u32(v)?;
                self.print(&format!("{c:?}"));
            }
            b'e' => {
                open_brace(self);
                self.print("*");
                self.str_literal()?;
            }
            b'R' | b'Q' => {
                if tag == b'R' && self.eat(b'e') {
                    self.str_literal()?;
                } else {
                    open_brace(self);
                    self.print("&");
                    if tag == b'Q' {
                        self.print("mut ");
                    }
                    self.const_(true)?;
                }
            }
            b'A' => {
                open_brace(self);
                self.print("[");
                self.sep_list(|this| this.const_(true), ", ")?;
                self.print("]");
            }
            b'T' => {
                open_brace(self);
                self.print("(");
                let count = self.sep_list(|this| this.const_(true), ", ")?;
                if count == 1 {
                    self.print(",");
                }
                self.print(")");
            }
            b'V' => {
                open_brace(self);
                self.path(true)?;
                match self.next()? {
                    b'U' => {}
                    b'T' => {
                        self.print("(");
                        self.sep_list(|this| this.const_(true), ", ")?;
                        self.print(")");
                    }
                    b'S' => {
                        self.print(" { ");
                        self.sep_list(
                            |this| {
                                this.disambiguator()?;
                                let name = this.ident()?;
                                this.print(&format!("{name}: "));
                                this.const_(true)
                            },
                            ", ",
                        )?;
                        self.print(" }");
                    }
                    _ => return None,
                }
            }
            b'B' => {
                let offset = self.backref()?;
                let saved = self.pos;
                self.pos = offset as usize;
                self.const_(in_value)?;
                self.pos = saved;
            }
            _ => return None,
        }
        if opened {
            self.print("}");
        }
        Some(())
    }

    fn str_literal(&mut self) -> Option<()> {
        let hex = self.hex_nibbles()?;
        if hex.len() % 2 != 0 {
            return None;
        }
        let bytes: Vec<u8> = hex
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| {
                let half = |n: u8| (n as char).to_digit(16).unwrap_or(0) as u8;
                (half(pair[0]) << 4) | half(pair[1])
            })
            .collect();
        let s = String::from_utf8(bytes).ok()?;
        self.print(&format!("{s:?}"));
        Some(())
    }
}

fn trim_leading(mut b: &[u8], byte: u8) -> &[u8] {
    while b.first() == Some(&byte) {
        b = &b[1..];
    }
    b
}

/// The identifier of the last `::`-separated component of a rendered name,
/// without its template arguments: "std::vector<int>" → "vector". Used for
/// constructor and destructor names after a substitution.
fn base_name_of(s: &str) -> String {
    let b = s.as_bytes();
    let mut depth = 0usize;
    let mut comp_start = 0usize;
    let mut comp_end = b.len();
    let mut i = 0usize;
    while i < b.len() {
        match b[i] {
            b'<' => {
                if depth == 0 && comp_end == b.len() {
                    comp_end = i;
                }
                depth += 1;
            }
            b'>' => depth = depth.saturating_sub(1),
            b':' if depth == 0 && i + 1 < b.len() && b[i + 1] == b':' => {
                comp_start = i + 2;
                comp_end = b.len();
                i += 1;
            }
            _ => {}
        }
        i += 1;
    }
    s[comp_start..comp_end].to_string()
}

// ---------------------------------------------------------------------------
// C++ (Itanium ABI)
// ---------------------------------------------------------------------------

/// What a `name` parse produced.
struct Name {
    /// The last component was a template-id, which moves a function's
    /// return type in front of its parameters.
    ends_with_template: bool,
    /// " const", " &&", ... of a member function, printed after the
    /// parameter list.
    quals: String,
    /// A constructor or destructor: no return type is encoded, even when
    /// the name is a template-id.
    no_return: bool,
}

/// Itanium demangler with the constructs that show up in real binaries:
/// nested names, templates, the built-in and compound types, `std::`
/// abbreviations, literals and substitutions. Anything else fails.
fn itanium(rest: &str) -> Option<String> {
    let mut p = It {
        b: rest.as_bytes(),
        pos: 0,
        out: String::new(),
        subs: Vec::new(),
        template_params: Vec::new(),
        last_component: String::new(),
        ctor_name: false,
        depth: 0,
    };
    // Special names, as c++filt prints them. TV/TT/TI/TS take a type;
    // the rest wrap a whole encoding.
    let takes_type = p.b.starts_with(b"TV")
        || p.b.starts_with(b"TT")
        || p.b.starts_with(b"TI")
        || p.b.starts_with(b"TS");
    let prefix: String = if p.b.starts_with(b"GTt") {
        p.pos = 3;
        "transaction clone for ".into()
    } else if p.b.starts_with(b"GV") {
        p.pos = 2;
        "guard variable for ".into()
    } else if p.b.starts_with(b"TV") {
        p.pos = 2;
        "vtable for ".into()
    } else if p.b.starts_with(b"TT") {
        p.pos = 2;
        "VTT for ".into()
    } else if p.b.starts_with(b"TI") {
        p.pos = 2;
        "typeinfo for ".into()
    } else if p.b.starts_with(b"TS") {
        p.pos = 2;
        "typeinfo name for ".into()
    } else if p.b.starts_with(b"Th") || p.b.starts_with(b"Tv") {
        // A thunk: Th<offset>_ or Tv<voffset>_<offset>_, offsets with an
        // optional negative marker.
        let virtual_ = p.b[1] == b'v';
        p.pos = 2;
        thunk_offset(&mut p)?;
        if virtual_ {
            thunk_offset(&mut p)?;
        }
        if virtual_ {
            "virtual thunk to ".into()
        } else {
            "non-virtual thunk to ".into()
        }
    } else if p.b.first() == Some(&b'Z') {
        // A local entity: Z <function encoding> E <name>.
        p.pos = 1;
        let name = p.name()?;
        let (ret, args) = p.rest_args(name.ends_with_template, name.no_return)?;
        let mut out = if ret.is_empty() {
            std::mem::take(&mut p.out)
        } else {
            format!("{ret} {}", p.out)
        };
        out.push_str(&args);
        out.push_str(&name.quals);
        if !p.eat(b'E') {
            return None;
        }
        p.out.clear();
        p.name()?;
        // A clone discriminator ("<name>_<number>") is not shown.
        while p.pos < p.b.len() && p.b[p.pos].is_ascii_digit() {
            p.pos += 1;
        }
        out.push_str("::");
        out.push_str(&p.out);
        return Some(out);
    } else {
        String::new()
    };
    if takes_type {
        // TV/TT/TI/TS name a type, not an encoding.
        p.type_()?;
        return Some(prefix + &p.out);
    }
    // <encoding> = <function name> [<bare-function-type>]
    let name = p.name()?;
    let (ret, args) = p.rest_args(name.ends_with_template, name.no_return)?;
    // A vendor suffix (".isra.0", ".cold", …) may follow.
    let suffix = if p.pos < p.b.len() {
        let s = std::str::from_utf8(&p.b[p.pos..]).ok()?;
        if !s.starts_with('.') && !s.starts_with('@') {
            return None;
        }
        s
    } else {
        ""
    };
    let mut out = if ret.is_empty() {
        p.out
    } else {
        format!("{ret} {}", p.out)
    };
    out.push_str(&args);
    out.push_str(&name.quals);
    out.push_str(suffix);
    Some(prefix + &out)
}

/// `<offset> ::= [n] <decimal>` — a thunk offset, consumed and dropped.
fn thunk_offset(p: &mut It) -> Option<()> {
    if !p.eat(b'n') {
        // positive
    }
    let mut digits = 0;
    while p.pos < p.b.len() && p.b[p.pos].is_ascii_digit() {
        p.pos += 1;
        digits += 1;
    }
    if digits == 0 || !p.eat(b'_') {
        return None;
    }
    Some(())
}

struct It<'a> {
    b: &'a [u8],
    pos: usize,
    out: String,
    /// Substitution candidates, in the order the ABI records them: `S_` is
    /// entry 0, `S0_` entry 1, ...
    subs: Vec<String>,
    /// Rendered template arguments of the innermost template-id, for `T_`
    /// parameter references (`T_` is the first, `T0_` the second, ...).
    template_params: Vec<String>,
    /// The name of the last path component printed, without template
    /// arguments — what a constructor or destructor prints.
    last_component: String,
    /// True when the last unqualified name parsed was a constructor or
    /// destructor: neither ever encodes a leading return type, even when
    /// the name is a template-id (`…C1IN9…EEEET_…` starts its parameter
    /// list right away).
    ctor_name: bool,
    depth: u32,
}

impl It<'_> {
    const MAX_DEPTH: u32 = 256;

    fn print(&mut self, s: &str) {
        self.out.push_str(s);
    }

    fn eat(&mut self, b: u8) -> bool {
        if self.b.get(self.pos) == Some(&b) {
            self.pos += 1;
            true
        } else {
            false
        }
    }

    fn eat2(&mut self, a: u8, b: u8) -> bool {
        if self.b.get(self.pos) == Some(&a) && self.b.get(self.pos + 1) == Some(&b) {
            self.pos += 2;
            true
        } else {
            false
        }
    }

    fn peek(&self) -> Option<u8> {
        self.b.get(self.pos).copied()
    }

    fn next(&mut self) -> Option<u8> {
        let b = *self.b.get(self.pos)?;
        self.pos += 1;
        Some(b)
    }

    /// Records a substitution candidate. The table holds duplicates:
    /// `_ZSt4fillIPiiEvT_S1_T0_` contains `int*` twice, once from the
    /// argument's compound type and once from the `T_` reference.
    fn record(&mut self, s: &str) {
        self.subs.push(s.to_string());
    }

    /// A length-prefixed source name.
    fn source_name(&mut self) -> Option<String> {
        let split = self.b[self.pos..]
            .iter()
            .position(|b| !b.is_ascii_digit())?;
        if split == 0 {
            return None;
        }
        let len: usize = std::str::from_utf8(&self.b[self.pos..self.pos + split])
            .ok()?
            .parse()
            .ok()?;
        let start = self.pos + split;
        let end = start.checked_add(len)?;
        if end > self.b.len() {
            return None;
        }
        let name = String::from_utf8_lossy(&self.b[start..end]).into_owned();
        self.pos = end;
        Some(name)
    }

    /// <encoding>'s function name: a nested name or an unscoped one.
    fn name(&mut self) -> Option<Name> {
        self.depth += 1;
        if self.depth > Self::MAX_DEPTH {
            self.depth -= 1;
            return None;
        }
        let r = self.name_inner();
        self.depth -= 1;
        r
    }

    fn name_inner(&mut self) -> Option<Name> {
        if self.eat(b'N') {
            let mut quals = self.cv_quals();
            // An optional member function ref-qualifier. In this position
            // only a source name (digits) or `S…` can follow, so R and O
            // are unambiguous.
            if matches!(self.peek(), Some(b'R') | Some(b'O')) {
                quals.push_str(if self.peek() == Some(b'R') {
                    " &"
                } else {
                    " &&"
                });
                self.pos += 1;
            }
            let mut ends_with_template = false;
            let mut first = true;
            loop {
                if self.eat(b'E') {
                    break;
                }
                if !first {
                    self.print("::");
                }
                first = false;
                let (was_template, records) = self.prefix_component()?;
                if !was_template && records && self.peek() != Some(b'E') {
                    // An intermediate prefix (never the complete name).
                    let acc = self.out.clone();
                    self.record(&acc);
                }
                ends_with_template = was_template;
            }
            return Some(Name {
                ends_with_template,
                quals,
                no_return: self.ctor_name,
            });
        }
        // Unscoped: [L] [St] <unqualified-name> [<template-args>]
        self.eat(b'L'); // internal linkage: `_ZL3foo`
        let std_prefix = self.eat2(b'S', b't');
        self.unqualified_name()?;
        if std_prefix {
            let name = self.out.clone();
            self.out = format!("std::{name}");
        }
        // A plain unscoped name is not a substitution candidate, but an
        // unscoped *template* name is: `_ZSt4fillIPiiEvT_S1_T0_` has
        // S_ = std::fill. The complete name never records.
        let ends_with_template = if self.peek() == Some(b'I') {
            let bare = self.out.clone();
            self.record(&bare);
            self.template_args()?;
            true
        } else {
            false
        };
        Some(Name {
            ends_with_template,
            quals: String::new(),
            no_return: self.ctor_name,
        })
    }

    /// Collects " const"/" volatile"/" restrict" of a member function.
    fn cv_quals(&mut self) -> String {
        let mut quals = String::new();
        while let Some(q) = self.peek() {
            match q {
                b'K' => quals.push_str(" const"),
                b'V' => quals.push_str(" volatile"),
                b'r' => quals.push_str(" restrict"),
                _ => break,
            }
            self.pos += 1;
        }
        quals
    }

    /// One component of a nested name's prefix chain; returns whether it
    /// was a template-id and whether it records prefix candidates (an
    /// abbreviation or backref component never does: `NS_4pathE` adds no
    /// candidate for the re-emitted `std::filesystem` prefix).
    fn prefix_component(&mut self) -> Option<(bool, bool)> {
        let mut bare_records = true;
        if self.eat2(b'S', b't') {
            self.print("std");
            let name = self.source_name()?;
            self.last_component = name.clone();
            self.print(&format!("::{name}"));
        } else if self.peek() == Some(b'S') {
            bare_records = false;
            let s = self.substitution()?;
            self.last_component = base_name_of(&s);
            self.print(&s);
        } else {
            self.unqualified_name()?;
        }
        if self.peek() == Some(b'I') {
            // The accumulated name before the arguments is a prefix
            // candidate even for the last component (`4pickIiE` records
            // "bakery::pick"). The name after them records only when more
            // components follow: a complete name — the encoding's own
            // included — never records.
            if bare_records {
                let pre_args = self.out.clone();
                self.record(&pre_args);
            }
            self.template_args()?;
            if self.peek() != Some(b'E') {
                let acc = self.out.clone();
                self.record(&acc);
            }
            return Some((true, bare_records));
        }
        Some((false, bare_records))
    }

    /// An unqualified name: source name, constructor, destructor or
    /// operator.
    fn unqualified_name(&mut self) -> Option<()> {
        let tag = self.peek()?;
        let is_ctor_dtor = (tag == b'C' || tag == b'D')
            && matches!(self.b.get(self.pos + 1), Some(b'0'..=b'5') | Some(b'I'));
        if is_ctor_dtor {
            let ctor = self.next()? == b'C';
            // An inherited constructor: CI1/CI2 <type>, where the type is
            // the class whose constructor is inherited (not shown).
            if self.eat(b'I') {
                if !matches!(self.peek(), Some(b'0'..=b'5')) {
                    return None;
                }
                self.pos += 1;
                let _ = self.type_as_string()?;
            } else {
                self.pos += 1; // the 0..=5
            }
            // Both print the enclosing class, tracked as the last
            // component name printed (without template arguments).
            let class = if self.last_component.is_empty() {
                return None;
            } else {
                std::mem::take(&mut self.last_component)
            };
            self.last_component = class.clone();
            if ctor {
                self.print(&class);
            } else {
                self.print(&format!("~{class}"));
            }
            // A constructor/destructor template-id shows its own arguments
            // (`C1I…E` prints as `basic_string<…>`), but they are not a
            // `T_` context for the parameters that follow.
            if self.peek() == Some(b'I') {
                let saved = std::mem::take(&mut self.template_params);
                self.template_args()?;
                self.template_params = saved;
            }
            self.ctor_name = true;
            return Some(());
        }
        self.operator_or_source_name()
    }

    fn operator_or_source_name(&mut self) -> Option<()> {
        self.ctor_name = false;
        let two: [u8; 2] = [*self.b.get(self.pos)?, *self.b.get(self.pos + 1)?];
        // Word operators are shown with a space, symbol operators without.
        let op: String = match two {
            [b'n', b'w'] => " new".into(),
            [b'n', b'a'] => " new[]".into(),
            [b'd', b'l'] => " delete".into(),
            [b'd', b'a'] => " delete[]".into(),
            [b'p', b's'] => "+".into(),
            [b'n', b'g'] => "-".into(),
            [b'a', b'd'] => "&".into(),
            [b'd', b'e'] => "*".into(),
            [b'c', b'o'] => "~".into(),
            [b'p', b'l'] => "+".into(),
            [b'm', b'i'] => "-".into(),
            [b'm', b'l'] => "*".into(),
            [b'd', b'v'] => "/".into(),
            [b'r', b'm'] => "%".into(),
            [b'a', b'n'] => "&".into(),
            [b'o', b'r'] => "|".into(),
            [b'e', b'o'] => "^".into(),
            [b'a', b'S'] => "=".into(),
            [b'p', b'L'] => "+=".into(),
            [b'm', b'I'] => "-=".into(),
            [b'm', b'L'] => "*=".into(),
            [b'd', b'V'] => "/=".into(),
            [b'r', b'M'] => "%=".into(),
            [b'a', b'N'] => "&=".into(),
            [b'o', b'R'] => "|=".into(),
            [b'e', b'O'] => "^=".into(),
            [b'l', b's'] => "<<".into(),
            [b'r', b's'] => ">>".into(),
            [b'l', b'S'] => "<<=".into(),
            [b'r', b'S'] => ">>=".into(),
            [b'e', b'q'] => "==".into(),
            [b'n', b'e'] => "!=".into(),
            [b'l', b't'] => "<".into(),
            [b'g', b't'] => ">".into(),
            [b'l', b'e'] => "<=".into(),
            [b'g', b'e'] => ">=".into(),
            [b's', b's'] => "<=>".into(),
            [b'n', b't'] => "!".into(),
            [b'a', b'a'] => "&&".into(),
            [b'o', b'o'] => "||".into(),
            [b'p', b'p'] => "++".into(),
            [b'm', b'm'] => "--".into(),
            [b'c', b'm'] => ",".into(),
            [b'p', b'm'] => "->*".into(),
            [b'p', b't'] => "->".into(),
            [b'c', b'l'] => "()".into(),
            [b'i', b'x'] => "[]".into(),
            [b'q', b'u'] => "?".into(),
            [b's', b't'] => " sizeof".into(),
            [b's', b'z'] => " sizeof".into(),
            [b'a', b't'] => " alignof".into(),
            [b'a', b'z'] => " alignof".into(),
            [b'c', b'v'] => {
                // A conversion operator takes the target type inline.
                self.pos += 2;
                let start = self.out.len();
                self.type_()?;
                let ty = self.out[start..].to_string();
                self.out.truncate(start);
                self.print(&format!("operator {ty}"));
                return Some(());
            }
            [b'l', b'i'] => {
                // A user-defined literal suffix.
                self.pos += 2;
                let name = self.source_name()?;
                self.print(&format!("operator \"\" {name}"));
                return Some(());
            }
            _ => {
                let name = self.source_name()?;
                self.last_component = name.clone();
                self.print(&name);
                return Some(());
            }
        };
        self.pos += 2;
        self.last_component = format!("operator{op}");
        self.print(&self.last_component.clone());
        Some(())
    }

    /// Parses `I <args> E`. `own_args` is set for a function's own template
    /// arguments, where every argument — including built-in types — is a
    /// substitution candidate (how g++ can emit `T_S1_` for
    /// `max<int>(int, int)`). Class prefix arguments follow the normal type
    /// rules: built-in types do not record.
    fn template_args(&mut self) -> Option<()> {
        if !self.eat(b'I') {
            return None;
        }
        // A space after an operator< / operator<< name, like c++filt:
        // `operator<< <wchar_t, …>`.
        if self.out.ends_with('<') {
            self.print(" ");
        }
        self.print("<");
        // Template arguments must not clobber the last component name: a
        // following constructor or destructor prints the class, not an
        // argument (`codecvtI…11__mbstate_tED0Ev` is ~codecvt).
        let saved_component = self.last_component.clone();
        let mut args: Vec<String> = Vec::new();
        while !self.eat(b'E') {
            if self.pos >= self.b.len() {
                return None;
            }
            if !args.is_empty() {
                self.print(", ");
            }
            let start = self.out.len();
            self.template_arg()?;
            let arg = self.out[start..].to_string();
            args.push(arg);
        }
        self.last_component = saved_component;
        if self.out.ends_with('>') {
            self.print(" "); // old-style "> >" closings, like nm -C
        }
        self.print(">");
        // `T_` parameter references resolve to these arguments (and using
        // one records its resolved type — see `type_inner`).
        self.template_params = args;
        Some(())
    }

    fn template_arg(&mut self) -> Option<()> {
        if self.eat(b'J') {
            // An argument pack: its elements expand in place.
            let mut first = true;
            while !self.eat(b'E') {
                if self.pos >= self.b.len() {
                    return None;
                }
                if !first {
                    self.print(", ");
                }
                first = false;
                self.template_arg()?;
            }
            return Some(());
        }
        if self.eat(b'L') {
            // A literal: L <type> <value> E. Only integer and bool values
            // are handled.
            let start = self.out.len();
            self.type_()?;
            let ty = self.out[start..].to_string();
            self.out.truncate(start);
            let mut value = String::new();
            if self.eat(b'n') {
                value.push('-');
            }
            while let Some(d) = self.peek() {
                if d.is_ascii_digit() {
                    value.push(d as char);
                    self.pos += 1;
                } else {
                    break;
                }
            }
            if !self.eat(b'E') {
                return None; // non-integer literals are not handled
            }
            if value.is_empty() {
                // L <type> E with no value: an external name literal.
                self.print(&ty);
            } else if ty == "bool" {
                self.print(if value == "-0" || value == "0" {
                    "false"
                } else {
                    "true"
                });
            } else {
                // Integer literals carry their type suffix (`1l`, `1ul`,
                // `1ll`, `1ull`); other built-ins and named types (an
                // enum, usually) are parenthesized: `(short)1`,
                // "(gnu_cxx::_Lock_policy)2".
                let suffix = match ty.as_str() {
                    "int" => "",
                    "long" => "l",
                    "unsigned long" => "ul",
                    "long long" => "ll",
                    "unsigned long long" => "ull",
                    _ => "",
                };
                if suffix.is_empty() && ty != "int" {
                    self.print(&format!("({ty}){value}"));
                } else {
                    self.print(&format!("{value}{suffix}"));
                }
            }
            return Some(());
        }
        if self.eat(b'X') {
            return None; // an expression argument
        }
        self.type_()
    }

    /// A substitution reference, or one of the standard abbreviations.
    fn substitution(&mut self) -> Option<String> {
        if !self.eat(b'S') {
            return None;
        }
        let named = match self.peek()? {
            b'a' => Some("std::allocator"),
            b'b' => Some("std::basic_string"),
            b's' => Some("std::basic_string<char, std::char_traits<char>, std::allocator<char> >"),
            b'i' => Some("std::basic_istream<char, std::char_traits<char> >"),
            b'o' => Some("std::basic_ostream<char, std::char_traits<char> >"),
            b'd' => Some("std::basic_iostream<char, std::char_traits<char> >"),
            _ => None,
        };
        if let Some(s) = named {
            self.pos += 1;
            // A named abbreviation: its bare form is never recorded here
            // and its arguments are the caller's to parse (prefix and type
            // positions record differently).
            return Some(s.to_string());
        }
        // S_ = 0, and digits are the value plus one (base 36): S0_ = 1, ...
        let mut index: usize = 0;
        let mut digits = 0;
        while let Some(d) = self.peek() {
            let v = match d {
                b'0'..=b'9' => (d - b'0') as usize,
                b'A'..=b'Z' => 10 + (d - b'A') as usize,
                _ => break,
            };
            index = index.checked_mul(36)?.checked_add(v)?;
            self.pos += 1;
            digits += 1;
        }
        if !self.eat(b'_') {
            return None;
        }
        if digits > 0 {
            index += 1;
        }
        self.subs.get(index).cloned()
    }

    /// The parameter list after the function name, and the return type
    /// ("" unless the name is a template-id, which encodes it first —
    /// constructors and destructors never encode one).
    fn rest_args(&mut self, name_is_template: bool, no_return: bool) -> Option<(String, String)> {
        if self.pos >= self.b.len() {
            return Some((String::new(), String::new())); // a data symbol
        }
        let mut types: Vec<String> = Vec::new();
        while self.pos < self.b.len() {
            types.push(self.type_as_string()?);
        }
        if types.is_empty() {
            return Some((String::new(), String::new()));
        }
        let ret = if name_is_template && !no_return {
            types.remove(0) // the return type
        } else {
            String::new()
        };
        if types.len() == 1 && types[0] == "void" {
            types.clear(); // f(void) is f()
        }
        Some((ret, format!("({})", types.join(", "))))
    }

    /// Parses a type and returns its rendering, leaving `out` unchanged.
    fn type_as_string(&mut self) -> Option<String> {
        let start = self.out.len();
        self.type_()?;
        let s = self.out[start..].to_string();
        self.out.truncate(start);
        Some(s)
    }

    fn type_(&mut self) -> Option<()> {
        self.depth += 1;
        if self.depth > Self::MAX_DEPTH {
            self.depth -= 1;
            return None;
        }
        let r = self.type_inner();
        self.depth -= 1;
        r
    }

    fn type_inner(&mut self) -> Option<()> {
        let start = self.out.len();
        let tag = self.peek()?;
        // Built-in types (no substitution candidates).
        let builtin = match tag {
            b'v' => Some("void"),
            b'w' => Some("wchar_t"),
            b'b' => Some("bool"),
            b'c' => Some("char"),
            b'a' => Some("signed char"),
            b'h' => Some("unsigned char"),
            b's' => Some("short"),
            b't' => Some("unsigned short"),
            b'i' => Some("int"),
            b'j' => Some("unsigned int"),
            b'l' => Some("long"),
            b'm' => Some("unsigned long"),
            b'x' => Some("long long"),
            b'y' => Some("unsigned long long"),
            b'n' => Some("__int128"),
            b'o' => Some("unsigned __int128"),
            b'f' => Some("float"),
            b'd' => Some("double"),
            b'e' => Some("long double"),
            b'g' => Some("__float128"),
            b'z' => Some("..."),
            _ => None,
        };
        if let Some(t) = builtin {
            self.pos += 1;
            self.print(t);
            return Some(());
        }
        match tag {
            b'P' | b'R' | b'O' | b'K' | b'V' | b'r' => {
                self.pos += 1;
                // The pointee is parsed first, so its substitution
                // candidates record before the compound's. Every compound
                // records: `RS0_` makes `X&` a candidate even though the
                // pointee was itself written as a backref.
                let inner = self.type_as_string()?;
                let combined = match tag {
                    b'P' => format!("{inner}*"),
                    b'R' => format!("{inner}&"),
                    b'O' => format!("{inner}&&"),
                    b'K' => format!("{inner} const"),
                    b'V' => format!("{inner} volatile"),
                    _ => format!("{inner} restrict"),
                };
                self.record(&combined);
                self.print(&combined);
            }
            b'T' => {
                // A template parameter: T_ is the first, T0_ the second...
                self.pos += 1;
                let mut index = 0usize;
                let mut digits = 0;
                while let Some(d) = self.peek() {
                    let v = match d {
                        b'0'..=b'9' => (d - b'0') as usize,
                        b'A'..=b'Z' => 10 + (d - b'A') as usize,
                        _ => break,
                    };
                    index = index.checked_mul(36)?.checked_add(v)?;
                    self.pos += 1;
                    digits += 1;
                }
                if !self.eat(b'_') {
                    return None;
                }
                if digits > 0 {
                    index += 1;
                }
                let name = self.template_params.get(index).cloned()?;
                // Using a parameter records its resolved type: the return
                // `T_` of `_Z3gloIiET_S0_` is what makes S0_ = int.
                self.record(&name);
                self.print(&name);
            }
            b'S' if self.b.get(self.pos + 1) == Some(&b't') => {
                self.pos += 2;
                if self.peek().is_some_and(|b| b.is_ascii_digit()) {
                    // `St<name>[I<args>E]`: a std:: name in type position.
                    // The bare name records before its arguments (every
                    // prefix is a candidate), the full form after them.
                    let name = self.source_name()?;
                    self.print(&format!("std::{name}"));
                    if self.peek() == Some(b'I') {
                        let bare = self.out[start..].to_string();
                        self.record(&bare);
                        // A type's own arguments are not a `T_` context
                        // for whatever follows them.
                        let saved = self.template_params.clone();
                        self.template_args()?;
                        self.template_params = saved;
                    }
                    let full = self.out[start..].to_string();
                    self.record(&full);
                } else {
                    // `St` alone: the std namespace itself.
                    self.print("std");
                }
            }
            b'S' => {
                // A standard abbreviation (Sa, Sb, Ss, ...) or a numbered
                // backref. The bare form never records; with template
                // arguments only the full form does.
                let s = self.substitution()?;
                self.print(&s);
                if self.peek() == Some(b'I') {
                    let saved = self.template_params.clone();
                    self.template_args()?;
                    self.template_params = saved;
                    let full = self.out[start..].to_string();
                    self.record(&full);
                }
            }
            b'N' => {
                // A nested name in type position: its prefixes record via
                // the component loop, and the whole name records once
                // here (the `d_name` tail, in c++filt's terms). Its
                // template arguments do not outlive it as a `T_` context.
                let saved = std::mem::take(&mut self.out);
                let saved_component = std::mem::take(&mut self.last_component);
                let saved_params = self.template_params.clone();
                self.name()?;
                self.template_params = saved_params;
                let full = self.out.clone();
                self.out = saved;
                self.last_component = saved_component;
                self.record(&full);
                self.print(&full);
            }
            b'D' => match self.b.get(self.pos + 1) {
                // A pack expansion: printed as the expanded type, and a
                // substitution candidate of its own.
                Some(&b'p') => {
                    self.pos += 2;
                    let start_len = self.out.len();
                    self.type_()?;
                    let pack = self.out[start_len..].to_string();
                    self.record(&pack);
                }
                // The builtin-like types g++ writes with a D prefix;
                // builtins never record.
                Some(&b'n') => {
                    self.pos += 2;
                    self.print("decltype(nullptr)");
                }
                Some(&b's') => {
                    self.pos += 2;
                    self.print("char16_t");
                }
                Some(&b'i') => {
                    self.pos += 2;
                    self.print("char32_t");
                }
                Some(&b'a') => {
                    self.pos += 2;
                    self.print("auto");
                }
                // decltype and vector types are not handled.
                _ => return None,
            },
            _ => {
                // An unscoped type name: the bare name records before its
                // template arguments, the full form after them.
                self.unqualified_name()?;
                if self.peek() == Some(b'I') {
                    let bare = self.out[start..].to_string();
                    self.record(&bare);
                    let saved = self.template_params.clone();
                    self.template_args()?;
                    self.template_params = saved;
                }
                let full = self.out[start..].to_string();
                self.record(&full);
            }
        }
        Some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rust_legacy() {
        assert_eq!(
            demangle("_ZN4loaf5toast17h0123456789abcdefE"),
            Some("loaf::toast".into())
        );
        assert_eq!(
            demangle("_ZN4loaf13show$LT$T$GT$E"),
            Some("loaf::show<T>".into())
        );
        assert_eq!(
            demangle("_ZN4loaf5copy417h0123456789abcdefE.cold.1"),
            Some("loaf::copy4.cold.1".into())
        );
    }

    #[test]
    fn rust_v0_basics() {
        assert_eq!(
            demangle("_RNvNtCs1234_7mycrate3foo3bar"),
            Some("mycrate::foo::bar".into())
        );
        assert_eq!(
            demangle("_RINvNtC3std3mem8align_ofjE"),
            Some("std::mem::align_of::<usize>".into())
        );
        assert_eq!(
            demangle("_RINvNtC3std3mem8align_ofRcE"),
            Some("std::mem::align_of::<&char>".into())
        );
        assert_eq!(
            demangle("_RINvNtC3std3mem8align_ofQTReuEE"),
            Some("std::mem::align_of::<&mut (&str, ())>".into())
        );
        // A trait-impl vtable shim as rustc really emits it (verified
        // against rustc-demangle 0.1).
        assert_eq!(
            demangle("_RNSNvYNCINvNtCsgS5PnzgE3Z5_3std2rt10lang_startuE0INtNtNtCs94eATGASGt5_4core3ops8function6FnOnceuE9call_once6vtableCs7hsvuEhd5V7_3zoo"),
            Some(
                "<std::rt::lang_start<()>::{closure#0} as core::ops::function::FnOnce<()>>::call_once::{shim:vtable#0}"
                    .into()
            )
        );
        // Closures, and backrefs into earlier parts of the symbol. (The
        // RFC's own example output here is wrong; verified against
        // rustc-demangle.)
        assert_eq!(
            demangle("_RNCNtC7mycrate3foo3bar"),
            Some("mycrate::foo::{closure:bar#0}".into())
        );
        assert_eq!(
            demangle("_RINtNtC3std4iter5ChainINtB2_3ZipINtNtB4_3vec8IntoItermEBt_EE"),
            Some("std::iter::Chain::<std::iter::Zip<std::vec::IntoIter<u32>, _>>".into())
        );
    }

    #[test]
    fn rust_v0_consts() {
        assert_eq!(demangle("_RIC3fooKb1_E"), Some("foo::<true>".into()));
        assert_eq!(demangle("_RIC3fooKl5_E"), Some("foo::<5i32>".into()));
        assert_eq!(demangle("_RIC3fooKpE"), Some("foo::<_>".into()));
    }

    #[test]
    fn cpp_basics() {
        assert_eq!(demangle("_ZN3foo3barE"), Some("foo::bar".into()));
        assert_eq!(
            demangle("_ZN4bake5breadEi"),
            Some("bake::bread(int)".into())
        );
        assert_eq!(demangle("_Z3fooi"), Some("foo(int)".into()));
        assert_eq!(demangle("_Z3fooPKc"), Some("foo(char const*)".into()));
        assert_eq!(
            demangle("_ZN6bakery5toastEv"),
            Some("bakery::toast()".into())
        );
        assert_eq!(
            demangle("_ZNSt6vectorIiSaIiEE9push_backERKi"),
            Some("std::vector<int, std::allocator<int> >::push_back(int const&)".into())
        );
        // A template function encodes its return type first, and g++
        // refers to the template argument through a substitution recorded
        // by the return type's own `T_` reference.
        assert_eq!(
            demangle("_ZN6bakery3maxIiEET_S1_S1_"),
            Some("int bakery::max<int>(int, int)".into())
        );
        // S0_ there names the "bakery::max" prefix, like c++filt shows.
        assert_eq!(
            demangle("_ZN6bakery3maxIiEET_S0_S0_"),
            Some("int bakery::max<int>(bakery::max, bakery::max)".into())
        );
        // The unscoped template name records (S_ = std::fill), the
        // argument's compound records (S0_), and the parameter reference
        // records the argument again (S1_).
        assert_eq!(
            demangle("_ZSt4fillIPiiEvT_S1_T0_"),
            Some("void std::fill<int*, int>(int*, int*, int)".into())
        );
    }

    #[test]
    fn plain_names_are_not_mangled() {
        assert_eq!(demangle("main"), None);
        assert_eq!(demangle("printf"), None);
        assert_eq!(demangle("_Z"), None);
        assert_eq!(demangle("_ZN"), None);
    }
}
