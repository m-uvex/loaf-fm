//! The binary inspector tab: ELF header, build id, loader, sections and
//! symbols, with best-effort demangling of Rust and C++ names.
//!
//! Reading is random-access: the header and the section table first, then
//! only the symbol and string tables the tab asks for, so a multi-gigabyte
//! binary costs no more than its tables. Everything crosses the bridge as
//! JSON (see `Overview`, `SymbolPage`).

use serde::Serialize;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// A symbol table plus its string table bigger than this is refused: a
/// `.debug` file can carry hundreds of megabytes of symbols, and the viewer
/// is for a quick look, not a several-second parse on every keystroke.
const MAX_TABLE_BYTES: u64 = 96 * 1024 * 1024;
/// Largest page of rows `symbols` answers.
pub const MAX_PAGE: usize = 1000;

/// ELF magic, the first four bytes of every ELF file.
const MAGIC: [u8; 4] = [0x7f, b'E', b'L', b'F'];

/// Whether `path` starts with the ELF magic. Cheap: opens and reads 4 bytes.
pub fn is_elf(path: &Path) -> bool {
    let mut magic = [0u8; 4];
    File::open(path)
        .and_then(|mut f| f.read_exact(&mut magic))
        .is_ok()
        && magic == MAGIC
}

#[derive(Serialize, Default, Debug)]
pub struct Overview {
    pub ok: bool,
    pub error: String,
    pub path: String,
    pub name: String,
    pub size: u64,
    pub class: String,
    pub endianness: String,
    pub machine: String,
    pub abi: String,
    /// "Relocatable", "Executable", "Executable (PIE)", "Shared object", ...
    pub elf_type: String,
    /// Entry point as "0x…".
    pub entry: String,
    /// The PT_INTERP loader path, "" for static binaries and objects.
    pub interpreter: String,
    pub build_id: String,
    /// Processor flags (e_flags) as "0x…".
    pub flags: String,
    pub program_headers: u32,
    pub section_count: u32,
    /// Rows in .symtab (0 when the binary is stripped).
    pub symtab_count: u32,
    /// Rows in .dynsym (imports and exports).
    pub dynsym_count: u32,
    pub sections: Vec<SectionRow>,
}

#[derive(Serialize, Default, Debug)]
pub struct SectionRow {
    pub name: String,
    /// "PROGBITS", "SYMTAB", "NOTE", ...
    pub kind: String,
    /// Load address as "0x…".
    pub address: String,
    /// Byte offset inside the file.
    pub offset: u64,
    pub size: u64,
    /// "WA", "AX", ... like readelf.
    pub flags: String,
}

#[derive(Serialize, Default, Debug)]
pub struct SymbolRow {
    pub name: String,
    /// Demangled name, "" when it is no different from `name`.
    pub demangled: String,
    /// "0x…".
    pub address: String,
    pub size: u64,
    /// "FUNC", "OBJECT", ...
    pub kind: String,
    /// "GLOBAL", "LOCAL", "WEAK", ...
    pub bind: String,
    /// Section name, or "UND" / "ABS" / "COMMON".
    pub section: String,
}

#[derive(Serialize, Default, Debug)]
pub struct SymbolPage {
    pub ok: bool,
    pub error: String,
    /// Rows after filtering and searching, before paging.
    pub total: usize,
    pub offset: usize,
    pub rows: Vec<SymbolRow>,
}

/// Header, sections and file handle state for one inspection.
struct Parsed {
    is64: bool,
    big: bool,
    elf_type: u16,
    machine: u16,
    entry: u64,
    flags: u32,
    osabi: u8,
    phoff: u64,
    phentsize: u16,
    phnum: u16,
    sections: Vec<Section>,
}

struct Section {
    name: String,
    sh_type: u32,
    flags: u64,
    addr: u64,
    off: u64,
    size: u64,
    link: u32,
    entsize: u64,
}

/// Random access to one file, with every read bounds-checked.
struct Reader {
    file: File,
    len: u64,
}

impl Reader {
    fn new(path: &Path) -> Result<Reader, String> {
        let file = File::open(path).map_err(|e| e.to_string())?;
        let len = file.metadata().map_err(|e| e.to_string())?.len();
        Ok(Reader { file, len })
    }

    fn take(&mut self, off: u64, len: u64, what: &str) -> Result<Vec<u8>, String> {
        let end = off
            .checked_add(len)
            .filter(|end| *end <= self.len)
            .ok_or_else(|| format!("the file ends in the middle of its {what}"))?;
        self.file
            .seek(SeekFrom::Start(off))
            .map_err(|e| e.to_string())?;
        let mut buf = vec![0u8; (end - off) as usize];
        self.file
            .read_exact(&mut buf)
            .map_err(|e| format!("could not read the {what}: {e}"))?;
        Ok(buf)
    }
}

/// Byte cursor that decodes integers in the file's endianness.
struct Cur<'a> {
    b: &'a [u8],
    big: bool,
    pos: usize,
}

impl Cur<'_> {
    fn new(b: &[u8], big: bool) -> Cur<'_> {
        Cur { b, big, pos: 0 }
    }

    fn at(b: &[u8], pos: usize, big: bool) -> Cur<'_> {
        Cur { b, big, pos }
    }

    fn remaining(&self) -> usize {
        self.b.len().saturating_sub(self.pos)
    }

    fn need(&mut self, n: usize) -> bool {
        let ok = self.remaining() >= n;
        if !ok {
            self.pos = self.b.len();
        }
        ok
    }

    fn u8(&mut self) -> u8 {
        if self.need(1) {
            let v = self.b[self.pos];
            self.pos += 1;
            v
        } else {
            0
        }
    }

    fn u16(&mut self) -> u16 {
        if self.need(2) {
            let p = self.pos;
            self.pos += 2;
            let b = [self.b[p], self.b[p + 1]];
            if self.big {
                u16::from_be_bytes(b)
            } else {
                u16::from_le_bytes(b)
            }
        } else {
            0
        }
    }

    fn u32(&mut self) -> u32 {
        if self.need(4) {
            let p = self.pos;
            self.pos += 4;
            let b = [self.b[p], self.b[p + 1], self.b[p + 2], self.b[p + 3]];
            if self.big {
                u32::from_be_bytes(b)
            } else {
                u32::from_le_bytes(b)
            }
        } else {
            0
        }
    }

    fn u64(&mut self) -> u64 {
        if self.need(8) {
            let p = self.pos;
            self.pos += 8;
            let mut b = [0u8; 8];
            b.copy_from_slice(&self.b[p..p + 8]);
            if self.big {
                u64::from_be_bytes(b)
            } else {
                u64::from_le_bytes(b)
            }
        } else {
            0
        }
    }

    /// An address-sized field (entry points, section offsets, symbol values).
    fn addr(&mut self, is64: bool) -> u64 {
        if is64 {
            self.u64()
        } else {
            self.u32() as u64
        }
    }

    /// Skips `len` bytes rounded up to a 4-byte boundary (note tables).
    fn skip_padded(&mut self, len: u32) {
        self.pos = (self.pos + len as usize + 3) & !3;
    }
}

/// One section header, before names are resolved.
struct RawSection {
    name_off: u32,
    sh_type: u32,
    flags: u64,
    addr: u64,
    off: u64,
    size: u64,
    link: u32,
    entsize: u64,
}

fn read_shdr(c: &mut Cur, is64: bool) -> RawSection {
    let name_off = c.u32();
    let sh_type = c.u32();
    let (flags, addr, off, size, link, entsize) = if is64 {
        let flags = c.u64();
        let addr = c.u64();
        let off = c.u64();
        let size = c.u64();
        let link = c.u32();
        let _info = c.u32();
        let _align = c.u64();
        let entsize = c.u64();
        (flags, addr, off, size, link, entsize)
    } else {
        let flags = c.u32() as u64;
        let addr = c.u32() as u64;
        let off = c.u32() as u64;
        let size = c.u32() as u64;
        let link = c.u32();
        let _info = c.u32();
        let _align = c.u32();
        let entsize = c.u32() as u64;
        (flags, addr, off, size, link, entsize)
    };
    RawSection {
        name_off,
        sh_type,
        flags,
        addr,
        off,
        size,
        link,
        entsize,
    }
}

/// A NUL-terminated string at `off`, or "" when out of bounds.
fn cstr(buf: &[u8], off: usize) -> String {
    if off >= buf.len() {
        return String::new();
    }
    let end = buf[off..]
        .iter()
        .position(|&b| b == 0)
        .map(|p| off + p)
        .unwrap_or(buf.len());
    String::from_utf8_lossy(&buf[off..end]).into_owned()
}

fn parse(path: &Path) -> Result<(Reader, Parsed), String> {
    let mut reader = Reader::new(path)?;
    let ident = reader.take(0, 16, "file header")?;
    if !ident.starts_with(&MAGIC) {
        return Err("not an ELF file".into());
    }
    let is64 = match ident[4] {
        1 => false,
        2 => true,
        _ => return Err("unknown ELF class".into()),
    };
    let big = match ident[5] {
        1 => false,
        2 => true,
        _ => return Err("unknown ELF data encoding".into()),
    };
    let osabi = ident[7];
    let head = reader.take(16, if is64 { 48 } else { 36 }, "file header")?;
    let mut c = Cur::new(&head, big);
    let elf_type = c.u16();
    let machine = c.u16();
    let _version = c.u32();
    let entry = c.addr(is64);
    let phoff = c.addr(is64);
    let shoff = c.addr(is64);
    let flags = c.u32();
    let _ehsize = c.u16();
    let phentsize = c.u16();
    let phnum = c.u16();
    let shentsize = c.u16();
    let shnum = c.u16();
    let shstrndx = c.u16();

    let mut sections = Vec::new();
    if shoff != 0 {
        let min_entsize = if is64 { 64 } else { 40 };
        if (shentsize as u64) < min_entsize as u64 {
            return Err("bad section header entry size".into());
        }
        let entsize = shentsize as u64;
        let mut count = shnum as u64;
        if count == 0 {
            // With 65536+ sections the count lives in header 0's size.
            let first = reader.take(shoff, entsize, "section table")?;
            count = read_shdr(&mut Cur::new(&first, big), is64).size;
        }
        if count > 0 {
            if count > 65536 * 4 {
                return Err("too many sections".into());
            }
            let table = reader.take(shoff, entsize * count, "section table")?;
            let mut raw = Vec::with_capacity(count as usize);
            for i in 0..count as usize {
                let mut c = Cur::at(&table, i * entsize as usize, big);
                raw.push(read_shdr(&mut c, is64));
            }
            // SHN_XINDEX means the real name-table index is in header 0.
            let mut strndx = shstrndx as usize;
            if strndx == 0xffff {
                strndx = raw[0].link as usize;
            }
            let mut names: Vec<u8> = Vec::new();
            if strndx != 0 {
                let s = raw
                    .get(strndx)
                    .ok_or_else(|| "bad section name table index".to_string())?;
                names = reader.take(s.off, s.size, "section names")?;
            }
            sections = raw
                .into_iter()
                .map(|r| Section {
                    name: cstr(&names, r.name_off as usize),
                    sh_type: r.sh_type,
                    flags: r.flags,
                    addr: r.addr,
                    off: r.off,
                    size: r.size,
                    link: r.link,
                    entsize: r.entsize,
                })
                .collect();
        }
    }

    Ok((
        reader,
        Parsed {
            is64,
            big,
            elf_type,
            machine,
            entry,
            flags,
            osabi,
            phoff,
            phentsize,
            phnum,
            sections,
        },
    ))
}

fn machine_name(m: u16) -> String {
    let s = match m {
        0 => "None",
        2 => "SPARC",
        3 => "x86",
        8 => "MIPS",
        15 => "PA-RISC",
        18 => "SPARC32+",
        20 => "PowerPC",
        21 => "PowerPC64",
        22 => "S390",
        40 => "ARM",
        42 => "SuperH",
        43 => "SPARC V9",
        50 => "IA-64",
        62 => "x86-64",
        183 => "AArch64",
        243 => "RISC-V",
        247 => "BPF",
        258 => "LoongArch",
        _ => return format!("machine 0x{m:x}"),
    };
    s.to_string()
}

fn abi_name(a: u8) -> String {
    let s = match a {
        0 => "System V",
        1 => "HP-UX",
        2 => "NetBSD",
        3 => "Linux",
        6 => "Solaris",
        8 => "IRIX",
        9 => "FreeBSD",
        10 => "Tru64",
        12 => "OpenBSD",
        13 => "OpenVMS",
        16 => "ARM EABI", // embedded variants of the ARM ABI
        97 => "ARM",
        255 => "Standalone",
        _ => return format!("0x{a:02x}"),
    };
    s.to_string()
}

fn section_type_name(t: u32) -> String {
    let s = match t {
        0 => "NULL",
        1 => "PROGBITS",
        2 => "SYMTAB",
        3 => "STRTAB",
        4 => "RELA",
        5 => "HASH",
        6 => "DYNAMIC",
        7 => "NOTE",
        8 => "NOBITS",
        9 => "REL",
        10 => "SHLIB",
        11 => "DYNSYM",
        14 => "INIT_ARRAY",
        15 => "FINI_ARRAY",
        16 => "PREINIT_ARRAY",
        17 => "GROUP",
        18 => "SYMTAB INDICES",
        0x6ffffff5 => "GNU ATTRIBUTES",
        0x6ffffff6 => "GNU HASH",
        0x6ffffffd => "GNU VERDEF",
        0x6ffffffe => "GNU VERNEED",
        0x6fffffff => "GNU VERSYM",
        _ => return format!("0x{t:x}"),
    };
    s.to_string()
}

fn symbol_kind_name(k: u8) -> String {
    let s = match k {
        0 => "NOTYPE",
        1 => "OBJECT",
        2 => "FUNC",
        3 => "SECTION",
        4 => "FILE",
        5 => "COMMON",
        6 => "TLS",
        10 => "IFUNC",
        _ => return format!("0x{k:x}"),
    };
    s.to_string()
}

fn symbol_bind_name(b: u8) -> String {
    let s = match b {
        0 => "LOCAL",
        1 => "GLOBAL",
        2 => "WEAK",
        10 => "UNIQUE",
        _ => return format!("0x{b:x}"),
    };
    s.to_string()
}

/// Section flags as readelf-style letters.
fn section_flags_str(f: u64) -> String {
    const LETTERS: &[(u64, char)] = &[
        (0x1, 'W'),
        (0x2, 'A'),
        (0x4, 'X'),
        (0x10, 'M'),
        (0x20, 'S'),
        (0x40, 'I'),
        (0x80, 'L'),
        (0x100, 'O'),
        (0x200, 'G'),
        (0x400, 'T'),
        (0x800, 'C'),
        (0x20000000, 'x'),
        (0x80000000, 'E'),
    ];
    let mut out = String::new();
    for (bit, letter) in LETTERS {
        if f & bit != 0 {
            out.push(*letter);
        }
    }
    out
}

/// Rows in a symbol table section, without reading it (size / entry size).
fn table_count(sec: &Section, is64: bool) -> u64 {
    let min = if is64 { 24 } else { 16 };
    let entsize = if sec.entsize >= min { sec.entsize } else { min };
    sec.size / entsize
}

/// The PT_INTERP loader path, "" for static binaries and objects.
fn interpreter(r: &mut Reader, p: &Parsed) -> Result<String, String> {
    if p.phoff == 0 || p.phnum == 0 {
        return Ok(String::new());
    }
    let min = if p.is64 { 56 } else { 32 };
    if (p.phentsize as u64) < min as u64 {
        return Err("bad program header entry size".into());
    }
    let table = r.take(
        p.phoff,
        p.phentsize as u64 * p.phnum as u64,
        "program headers",
    )?;
    for i in 0..p.phnum as usize {
        let mut c = Cur::at(&table, i * p.phentsize as usize, p.big);
        let p_type = c.u32();
        if p_type != 3 {
            continue; // PT_INTERP
        }
        let (off, filesz) = if p.is64 {
            let _flags = c.u32();
            let off = c.u64();
            let _vaddr = c.u64();
            let _paddr = c.u64();
            let filesz = c.u64();
            (off, filesz)
        } else {
            let off = c.u32() as u64;
            let _vaddr = c.u32();
            let _paddr = c.u32();
            let filesz = c.u32() as u64;
            (off, filesz)
        };
        let bytes = r.take(off, filesz, "interpreter")?;
        let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
        return Ok(String::from_utf8_lossy(&bytes[..end]).into_owned());
    }
    Ok(String::new())
}

/// The GNU build id from `.note.gnu.build-id`, "" when there is none.
fn build_id(r: &mut Reader, p: &Parsed) -> Result<String, String> {
    let Some(sec) = p
        .sections
        .iter()
        .find(|s| s.sh_type == 7 && s.name == ".note.gnu.build-id")
    else {
        return Ok(String::new());
    };
    let bytes = r.take(sec.off, sec.size, "build id")?;
    let mut c = Cur::new(&bytes, p.big);
    while c.remaining() >= 12 {
        let namesz = c.u32();
        let descsz = c.u32();
        let ntype = c.u32();
        let name_pos = c.pos;
        let name = cstr(&bytes, name_pos);
        c.skip_padded(namesz);
        if name == "GNU" && ntype == 3 && descsz > 0 && descsz <= 64 {
            let start = c.pos.min(bytes.len());
            let end = (start + descsz as usize).min(bytes.len());
            return Ok(bytes[start..end]
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect());
        }
        c.skip_padded(descsz);
    }
    Ok(String::new())
}

fn elf_type_name(elf_type: u16, has_interp: bool) -> String {
    match elf_type {
        1 => "Relocatable".to_string(),
        2 => "Executable".to_string(),
        // ET_DYN is both a shared library and a position-independent
        // executable; a loader path tells the two apart.
        3 if has_interp => "Executable (PIE)".to_string(),
        3 => "Shared object".to_string(),
        4 => "Core dump".to_string(),
        n => format!("type {n}"),
    }
}

/// The header, build id, loader and sections of `path` as JSON for the tab.
pub fn overview(path: &Path) -> Overview {
    let mut out = Overview {
        path: path.to_string_lossy().to_string(),
        name: path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
        ..Default::default()
    };
    match overview_inner(path) {
        Ok(o) => o,
        Err(e) => {
            out.error = e;
            out
        }
    }
}

fn overview_inner(path: &Path) -> Result<Overview, String> {
    let meta = std::fs::metadata(path).map_err(|e| e.to_string())?;
    if meta.is_dir() {
        return Err("is a folder".into());
    }
    let (mut reader, p) = parse(path)?;
    let interp = interpreter(&mut reader, &p)?;
    let symtab = p
        .sections
        .iter()
        .find(|s| s.sh_type == 2)
        .map(|s| table_count(s, p.is64))
        .unwrap_or(0);
    let dynsym = p
        .sections
        .iter()
        .find(|s| s.sh_type == 11)
        .map(|s| table_count(s, p.is64))
        .unwrap_or(0);
    Ok(Overview {
        ok: true,
        error: String::new(),
        path: path.to_string_lossy().to_string(),
        name: path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
        size: meta.len(),
        class: if p.is64 { "64-bit" } else { "32-bit" }.to_string(),
        endianness: if p.big { "Big" } else { "Little" }.to_string(),
        machine: machine_name(p.machine),
        abi: abi_name(p.osabi),
        elf_type: elf_type_name(p.elf_type, !interp.is_empty()),
        entry: format!("0x{:x}", p.entry),
        interpreter: interp,
        build_id: build_id(&mut reader, &p)?,
        flags: format!("0x{:x}", p.flags),
        program_headers: p.phnum as u32,
        section_count: p.sections.len() as u32,
        symtab_count: symtab.saturating_sub(1) as u32,
        dynsym_count: dynsym.saturating_sub(1) as u32,
        sections: p
            .sections
            .iter()
            .skip(1) // the NULL header carries no information
            .map(|s| SectionRow {
                name: s.name.clone(),
                kind: section_type_name(s.sh_type),
                address: format!("0x{:x}", s.addr),
                offset: s.off,
                size: s.size,
                flags: section_flags_str(s.flags),
            })
            .collect(),
    })
}

/// One parsed symbol, before it becomes a row.
struct RawSym {
    name: String,
    /// Demangled, "" when no different from `name`.
    demangled: String,
    value: u64,
    size: u64,
    kind: u8,
    bind: u8,
    shndx: u16,
}

/// One page of the symbol table, filtered, searched, sorted and sliced.
///
/// * `table`: "symtab" or "dynsym".
/// * `filter`: "all", "func", "object", "import" (undefined) or "export"
///   (defined and global or weak).
/// * `order`: "address", "name" or "size".
pub fn symbols(
    path: &Path,
    table: &str,
    filter: &str,
    order: &str,
    query: &str,
    offset: usize,
    limit: usize,
) -> SymbolPage {
    let mut out = SymbolPage::default();
    match symbols_inner(path, table, filter, order, query, offset, limit) {
        Ok(page) => page,
        Err(e) => {
            out.error = e;
            out
        }
    }
}

fn symbols_inner(
    path: &Path,
    table: &str,
    filter: &str,
    order: &str,
    query: &str,
    offset: usize,
    limit: usize,
) -> Result<SymbolPage, String> {
    let want_type = match table {
        "dynsym" => 11,
        _ => 2, // "symtab"
    };
    let (mut reader, p) = parse(path)?;
    let Some(sec) = p.sections.iter().find(|s| s.sh_type == want_type) else {
        // No such table (a stripped binary has no .symtab): an empty page,
        // not an error — the tab explains what is missing.
        return Ok(SymbolPage {
            ok: true,
            ..Default::default()
        });
    };
    let link = sec.link as usize;
    let strs_sec = p
        .sections
        .get(link)
        .ok_or_else(|| "the symbol table's string table link is broken".to_string())?;
    if sec.size + strs_sec.size > MAX_TABLE_BYTES {
        return Err("this symbol table is too large to show".into());
    }
    let syms = reader.take(sec.off, sec.size, "symbol table")?;
    let strs = reader.take(strs_sec.off, strs_sec.size, "string table")?;

    let min = if p.is64 { 24usize } else { 16 };
    let entsize = if sec.entsize >= min as u64 {
        sec.entsize as usize
    } else {
        min
    };
    let count = syms.len() / entsize.max(1);
    let mut rows: Vec<RawSym> = Vec::with_capacity(count);
    for i in 1..count {
        // Entry 0 is the null symbol.
        let mut c = Cur::at(&syms, i * entsize, p.big);
        let (name_off, info, shndx, value, size) = if p.is64 {
            let name_off = c.u32();
            let info = c.u8();
            let _other = c.u8();
            let shndx = c.u16();
            let value = c.u64();
            let size = c.u64();
            (name_off, info, shndx, value, size)
        } else {
            let name_off = c.u32();
            let value = c.u32() as u64;
            let size = c.u32() as u64;
            let info = c.u8();
            let _other = c.u8();
            let shndx = c.u16();
            (name_off, info, shndx, value, size)
        };
        let name = cstr(&strs, name_off as usize);
        if name.is_empty() {
            continue; // padding and unnamed section symbols
        }
        let demangled = crate::demangle::demangle(&name).unwrap_or_default();
        rows.push(RawSym {
            demangled: if demangled == name {
                String::new()
            } else {
                demangled
            },
            name,
            value,
            size,
            kind: info & 0xf,
            bind: info >> 4,
            shndx,
        });
    }

    let is_import = |s: &RawSym| s.shndx == 0;
    let is_export = |s: &RawSym| {
        s.shndx != 0 && matches!(s.bind, 1 | 2 | 10) && matches!(s.kind, 1 | 2 | 6 | 10)
    };
    let needle = query.trim().to_lowercase();
    let mut rows: Vec<RawSym> = rows
        .into_iter()
        .filter(|s| match filter {
            "func" => s.kind == 2,
            "object" => s.kind == 1,
            "import" => is_import(s) && matches!(s.kind, 1 | 2),
            "export" => is_export(s),
            _ => true,
        })
        .filter(|s| {
            needle.is_empty()
                || s.name.to_lowercase().contains(&needle)
                || s.demangled.to_lowercase().contains(&needle)
        })
        .collect();
    rows.sort_by(|a, b| {
        let key = |s: &RawSym| {
            if s.demangled.is_empty() {
                s.name.clone()
            } else {
                s.demangled.clone()
            }
        };
        match order {
            "name" => key(a).cmp(&key(b)).then(a.value.cmp(&b.value)),
            "size" => b.size.cmp(&a.size).then(a.value.cmp(&b.value)),
            _ => a.value.cmp(&b.value).then(key(a).cmp(&key(b))),
        }
    });

    let total = rows.len();
    let limit = limit.clamp(1, MAX_PAGE);
    let offset = offset.min(total);
    let end = offset.saturating_add(limit).min(total);
    let section_name = |shndx: u16| -> String {
        match shndx {
            0 => "UND".to_string(),
            0xfff1 => "ABS".to_string(),
            0xfff2 => "COMMON".to_string(),
            i => p
                .sections
                .get(i as usize)
                .map(|s| s.name.clone())
                .unwrap_or_else(|| format!("[{i}]")),
        }
    };
    Ok(SymbolPage {
        ok: true,
        error: String::new(),
        total,
        offset,
        rows: rows[offset..end]
            .iter()
            .map(|s| SymbolRow {
                name: s.name.clone(),
                demangled: s.demangled.clone(),
                address: format!("0x{:x}", s.value),
                size: s.size,
                kind: symbol_kind_name(s.kind),
                bind: symbol_bind_name(s.bind),
                section: section_name(s.shndx),
            })
            .collect(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;

    fn tmpdir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("loaf-binary-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    /// A small ELF64 little-endian file with the given symbols, so the
    /// parsing paths can be checked without a toolchain.
    fn build_elf(symbols: &[(&str, u64, u64, u8, u16)]) -> Vec<u8> {
        fn push_cstr(tab: &mut Vec<u8>, s: &str) -> u32 {
            let off = tab.len() as u32;
            tab.extend_from_slice(s.as_bytes());
            tab.push(0);
            off
        }
        fn place(out: &mut Vec<u8>, data: &[u8]) -> u64 {
            let off = out.len() as u64;
            out.extend_from_slice(data);
            off
        }
        fn put(out: &mut Vec<u8>, pos: usize, bytes: &[u8]) {
            out[pos..pos + bytes.len()].copy_from_slice(bytes);
        }
        #[allow(clippy::too_many_arguments)]
        fn push_shdr(
            shdrs: &mut Vec<u8>,
            name: u32,
            ty: u32,
            flags: u64,
            addr: u64,
            off: u64,
            size: u64,
            link: u32,
            entsize: u64,
        ) {
            let mut h = Vec::with_capacity(64);
            h.extend_from_slice(&name.to_le_bytes());
            h.extend_from_slice(&ty.to_le_bytes());
            h.extend_from_slice(&flags.to_le_bytes());
            h.extend_from_slice(&addr.to_le_bytes());
            h.extend_from_slice(&off.to_le_bytes());
            h.extend_from_slice(&size.to_le_bytes());
            h.extend_from_slice(&link.to_le_bytes());
            h.extend_from_slice(&0u32.to_le_bytes());
            h.extend_from_slice(&8u64.to_le_bytes());
            h.extend_from_slice(&entsize.to_le_bytes());
            shdrs.extend_from_slice(&h);
        }

        let mut shstrtab: Vec<u8> = vec![0];
        let mut strtab: Vec<u8> = vec![0];
        let _ = push_cstr(&mut shstrtab, ".text"); // name offset 1
        let _ = push_cstr(&mut shstrtab, ".symtab"); // 7
        let _ = push_cstr(&mut shstrtab, ".strtab"); // 15
        let _ = push_cstr(&mut shstrtab, ".shstrtab"); // 23

        let text = vec![0x90u8; 32];
        let mut symtab: Vec<u8> = vec![0; 24]; // the null symbol
        for (name, value, size, info, shndx) in symbols {
            let off = push_cstr(&mut strtab, name);
            symtab.extend_from_slice(&off.to_le_bytes());
            symtab.push(*info);
            symtab.push(0);
            symtab.extend_from_slice(&shndx.to_le_bytes());
            symtab.extend_from_slice(&value.to_le_bytes());
            symtab.extend_from_slice(&size.to_le_bytes());
        }

        let mut out = vec![0u8; 64]; // ehdr, filled below
        let text_off = place(&mut out, &text);
        let symtab_off = place(&mut out, &symtab);
        let strtab_off = place(&mut out, &strtab);
        let shstrtab_off = place(&mut out, &shstrtab);

        out[..4].copy_from_slice(&MAGIC);
        out[4] = 2; // ELFCLASS64
        out[5] = 1; // little endian
        out[6] = 1; // version
        out[7] = 0; // System V
        put(&mut out, 16, &2u16.to_le_bytes()); // e_type = ET_EXEC
        put(&mut out, 18, &62u16.to_le_bytes()); // e_machine = x86-64
        put(&mut out, 20, &1u32.to_le_bytes()); // e_version
        put(&mut out, 24, &0x1000u64.to_le_bytes()); // e_entry
        put(&mut out, 32, &0u64.to_le_bytes()); // e_phoff
        put(&mut out, 40, &0u64.to_le_bytes()); // e_shoff, fixed below
        put(&mut out, 48, &0u32.to_le_bytes()); // e_flags
        put(&mut out, 52, &64u16.to_le_bytes()); // e_ehsize
        put(&mut out, 54, &56u16.to_le_bytes()); // e_phentsize
        put(&mut out, 56, &0u16.to_le_bytes()); // e_phnum
        put(&mut out, 58, &64u16.to_le_bytes()); // e_shentsize
        put(&mut out, 60, &5u16.to_le_bytes()); // e_shnum
        put(&mut out, 62, &4u16.to_le_bytes()); // e_shstrndx

        // section headers: NULL, .text, .symtab, .strtab, .shstrtab
        let mut shdrs: Vec<u8> = vec![0; 64]; // NULL
        push_shdr(
            &mut shdrs,
            1,
            1,
            0x6,
            0x1000,
            text_off,
            text.len() as u64,
            0,
            0,
        ); // .text, AX
        push_shdr(
            &mut shdrs,
            7,
            2,
            0,
            0,
            symtab_off,
            symtab.len() as u64,
            3,
            24,
        );
        push_shdr(
            &mut shdrs,
            15,
            3,
            0,
            0,
            strtab_off,
            strtab.len() as u64,
            0,
            0,
        );
        push_shdr(
            &mut shdrs,
            23,
            3,
            0,
            0,
            shstrtab_off,
            shstrtab.len() as u64,
            0,
            0,
        );
        let shoff = out.len() as u64;
        out.extend_from_slice(&shdrs);
        put(&mut out, 40, &shoff.to_le_bytes());
        out
    }

    #[test]
    fn reads_header_and_sections() {
        let d = tmpdir("hdr");
        let p = d.join("a.out");
        fs::write(&p, build_elf(&[])).unwrap();
        let o = overview(&p);
        assert!(o.ok, "{}", o.error);
        assert_eq!(o.class, "64-bit");
        assert_eq!(o.endianness, "Little");
        assert_eq!(o.machine, "x86-64");
        assert_eq!(o.elf_type, "Executable");
        assert_eq!(o.entry, "0x1000");
        assert_eq!(o.abi, "System V");
        assert_eq!(o.section_count, 5);
        assert_eq!(o.symtab_count, 0);
        assert!(o.interpreter.is_empty());
        let text = o.sections.iter().find(|s| s.name == ".text").unwrap();
        assert_eq!(text.kind, "PROGBITS");
        assert_eq!(text.flags, "AX");
        assert_eq!(text.address, "0x1000");
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn symbols_filter_search_sort_and_page() {
        let d = tmpdir("sym");
        let p = d.join("a.out");
        // name, value, size, info(bind<<4|type), shndx
        let syms: &[(&str, u64, u64, u8, u16)] = &[
            ("_ZN4loaf4read17h0123456789abcdefE", 0x1100, 40, 0x12, 1), // GLOBAL FUNC
            ("loaf_count", 0x1200, 8, 0x11, 1),                         // GLOBAL OBJECT
            ("_ZN4loaf6hiddenE", 0x1300, 16, 0x22, 1),                  // WEAK FUNC
            ("printf", 0, 0, 0x12, 0),                                  // undefined FUNC
        ];
        fs::write(&p, build_elf(syms)).unwrap();

        let all = symbols(&p, "symtab", "all", "address", "", 0, 100);
        assert!(all.ok, "{}", all.error);
        assert_eq!(all.total, 4);
        assert_eq!(all.rows.len(), 4);
        // Address order: the undefined import (value 0) comes first.
        assert_eq!(all.rows[0].name, "printf");
        assert_eq!(all.rows[0].section, "UND");
        assert_eq!(all.rows[1].name, "_ZN4loaf4read17h0123456789abcdefE");
        assert_eq!(all.rows[1].demangled, "loaf::read");
        assert_eq!(all.rows[1].address, "0x1100");
        assert_eq!(all.rows[1].kind, "FUNC");
        assert_eq!(all.rows[1].bind, "GLOBAL");
        assert_eq!(all.rows[1].section, ".text");

        let funcs = symbols(&p, "symtab", "func", "all", "", 0, 100);
        assert_eq!(funcs.total, 3);
        let objects = symbols(&p, "symtab", "object", "all", "", 0, 100);
        assert_eq!(objects.total, 1);
        assert_eq!(objects.rows[0].name, "loaf_count");

        let imports = symbols(&p, "symtab", "import", "all", "", 0, 100);
        assert_eq!(imports.total, 1);
        assert_eq!(imports.rows[0].name, "printf");
        let exports = symbols(&p, "symtab", "export", "all", "", 0, 100);
        assert_eq!(exports.total, 3);
        assert!(exports.rows.iter().all(|r| r.section != "UND"));

        // Search matches the raw and the demangled name.
        let hit = symbols(&p, "symtab", "all", "all", "loaf::read", 0, 100);
        assert_eq!(hit.total, 1);
        let raw = symbols(&p, "symtab", "all", "all", "loaf_count", 0, 100);
        assert_eq!(raw.total, 1);

        let by_name = symbols(&p, "symtab", "all", "name", "", 0, 100);
        // Sorted by the demangled name: "loaf::hidden" sorts first.
        assert_eq!(by_name.rows[0].name, "_ZN4loaf6hiddenE");
        let by_size = symbols(&p, "symtab", "all", "size", "", 0, 100);
        assert_eq!(by_size.rows[0].size, 40);

        let page = symbols(&p, "symtab", "all", "address", "", 1, 2);
        assert_eq!(page.offset, 1);
        assert_eq!(page.rows.len(), 2);
        assert_eq!(page.total, 4);
        let past_end = symbols(&p, "symtab", "all", "address", "", 99, 2);
        assert_eq!(past_end.rows.len(), 0);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn empty_and_missing_tables() {
        let d = tmpdir("missing");
        let p = d.join("a.out");
        fs::write(&p, build_elf(&[])).unwrap();
        assert!(is_elf(&p));
        // No .dynsym in the file under test: an empty, successful page.
        let none = symbols(&p, "dynsym", "all", "all", "", 0, 100);
        assert!(none.ok, "{}", none.error);
        assert_eq!(none.total, 0);
        // Symtab exists but holds only the null symbol.
        let empty = symbols(&p, "symtab", "all", "all", "", 0, 100);
        assert_eq!(empty.total, 0);

        fs::write(&p, b"definitely not an elf").unwrap();
        assert!(!is_elf(&p));
        assert!(!is_elf(&d.join("no-such-file")));
        assert!(!overview(&p).ok);
        assert!(!symbols(&p, "symtab", "all", "all", "", 0, 10).ok);
        fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn reads_a_real_system_binary() {
        let p = Path::new("/bin/ls");
        if !p.exists() {
            return; // not every CI image has it
        }
        let o = overview(p);
        assert!(o.ok, "{}", o.error);
        assert!(o.section_count > 5);
        assert!(o.dynsym_count > 10, "ls imports more than this");
        assert!(!o.build_id.is_empty(), "distribution ls carries a build id");
        assert!(o.interpreter.contains("ld"), "{}", o.interpreter);
        assert!(o.elf_type.contains("Executable"));
        let imports = symbols(p, "dynsym", "import", "all", "", 0, 50);
        assert!(imports.ok && imports.total > 10);
        assert!(imports.rows.iter().any(|r| r.kind == "FUNC"));
        let funcs = symbols(p, "dynsym", "export", "all", "", 0, 50);
        assert!(funcs.ok);
    }
}
