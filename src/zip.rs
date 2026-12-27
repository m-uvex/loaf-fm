//! Read-only ZIP access for the formats that are really ZIP files (EPUB,
//! Office and OpenDocument). Stored and deflated entries, which is all they use.

use std::collections::HashMap;
use std::fs;
use std::path::Path;

/// No single part of a document is unpacked past this, so a ZIP bomb can't
/// fill the memory.
const MAX_ENTRY: usize = 256 * 1024 * 1024;
const MAX_FILE: u64 = 1024 * 1024 * 1024;

struct Entry {
    encrypted: bool,
    size: usize,
    method: usize,
    packed: usize,
    header: usize,
}

pub struct Zip {
    data: Vec<u8>,
    entries: HashMap<String, Entry>,
}

fn u16_at(d: &[u8], i: usize) -> Option<usize> {
    Some(u16::from_le_bytes(d.get(i..i + 2)?.try_into().ok()?) as usize)
}

fn u32_at(d: &[u8], i: usize) -> Option<usize> {
    Some(u32::from_le_bytes(d.get(i..i + 4)?.try_into().ok()?) as usize)
}

impl Zip {
    pub fn open(path: &Path) -> std::io::Result<Option<Zip>> {
        if fs::metadata(path)?.len() > MAX_FILE {
            return Ok(None);
        }
        Ok(Zip::from_bytes(fs::read(path)?))
    }

    pub fn from_bytes(data: Vec<u8>) -> Option<Zip> {
        let d = &data[..];
        let from = d.len().saturating_sub(65_557);
        let eocd = (from..d.len().saturating_sub(21))
            .rev()
            .find(|&i| d[i..i + 4] == [0x50, 0x4b, 0x05, 0x06])?;
        let count = u16_at(d, eocd + 10)?;
        let mut p = u32_at(d, eocd + 16)?;
        let mut entries = HashMap::new();
        for _ in 0..count {
            if d.get(p..p + 4) != Some(&[0x50, 0x4b, 0x01, 0x02]) {
                return None;
            }
            let entry = Entry {
                encrypted: u16_at(d, p + 8)? & 1 == 1,
                size: u32_at(d, p + 24)?,
                method: u16_at(d, p + 10)?,
                packed: u32_at(d, p + 20)?,
                header: u32_at(d, p + 42)?,
            };
            let name_len = u16_at(d, p + 28)?;
            let skip = u16_at(d, p + 30)? + u16_at(d, p + 32)?;
            let name = String::from_utf8_lossy(d.get(p + 46..p + 46 + name_len)?).to_string();
            p += 46 + name_len + skip;
            entries.insert(name, entry);
        }
        Some(Zip { data, entries })
    }

    pub fn names(&self) -> impl Iterator<Item = &String> {
        self.entries.keys()
    }

    /// Every entry with its unpacked size.
    pub fn sizes(&self) -> impl Iterator<Item = (&String, u64)> {
        self.entries.iter().map(|(name, e)| (name, e.size as u64))
    }

    pub fn encrypted(&self) -> bool {
        self.entries.values().any(|e| e.encrypted)
    }

    pub fn has(&self, name: &str) -> bool {
        self.entries.contains_key(name)
    }

    pub fn read(&self, name: &str) -> Option<Vec<u8>> {
        let e = self.entries.get(name)?;
        let d = &self.data[..];
        let start = e.header + 30 + u16_at(d, e.header + 26)? + u16_at(d, e.header + 28)?;
        let raw = d.get(start..start.checked_add(e.packed)?)?;
        match e.method {
            0 => Some(raw.to_vec()),
            8 => miniz_oxide::inflate::decompress_to_vec_with_limit(raw, MAX_ENTRY).ok(),
            _ => None,
        }
    }
}
