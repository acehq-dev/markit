//! Character classes: a bit for each ASCII character and sorted ranges for the
//! rest. `\p{L}` is 5 KB here and is held once, however many patterns use it.

use std::{
    collections::HashMap,
    sync::{Arc, LazyLock, Mutex, PoisonError},
};

use regex_syntax::{
    hir::{Class, ClassUnicode, ClassUnicodeRange, HirKind},
    ParserBuilder,
};

const ASCII_END: u32 = 0x80;

#[derive(PartialEq, Eq, Hash)]
pub(crate) struct CharSet {
    ascii: [u32; 4],
    /// Ranges above ASCII, inclusive, sorted and disjoint.
    wide: Box<[(u32, u32)]>,
}

impl CharSet {
    pub(crate) fn from_ranges(ranges: impl IntoIterator<Item = (char, char)>) -> CharSet {
        let mut ascii = [0u32; 4];
        let mut wide: Vec<(u32, u32)> = Vec::new();
        for (start, end) in ranges {
            let (start, end) = (u32::from(start), u32::from(end));
            for c in start..=end.min(ASCII_END - 1) {
                ascii[(c >> 5) as usize] |= 1 << (c & 31);
            }
            if end >= ASCII_END {
                wide.push((start.max(ASCII_END), end));
            }
        }
        wide.sort_unstable();
        let mut merged: Vec<(u32, u32)> = Vec::with_capacity(wide.len());
        for (start, end) in wide {
            match merged.last_mut() {
                Some(last) if start <= last.1 + 1 => last.1 = last.1.max(end),
                _ => merged.push((start, end)),
            }
        }
        CharSet {
            ascii,
            wide: merged.into(),
        }
    }

    #[inline]
    pub(crate) fn has_ascii(&self, byte: u8) -> bool {
        self.ascii[usize::from(byte >> 5)] >> (byte & 31) & 1 != 0
    }

    pub(crate) fn has_wide(&self, c: u32) -> bool {
        // `.` and negated classes are one range.
        if let [(start, end)] = *self.wide {
            return start <= c && c <= end;
        }
        let at = self.wide.partition_point(|&(_, end)| end < c);
        self.wide.get(at).is_some_and(|&(start, _)| start <= c)
    }

    #[inline]
    pub(crate) fn contains(&self, c: char) -> bool {
        if c.is_ascii() {
            self.has_ascii(c as u8)
        } else {
            self.has_wide(u32::from(c))
        }
    }

    pub(crate) fn ascii(&self) -> [u32; 4] {
        self.ascii
    }

    pub(crate) fn any_wide(&self) -> bool {
        !self.wide.is_empty()
    }

    pub(crate) fn ranges(&self) -> impl Iterator<Item = (char, char)> + '_ {
        let ascii = (0..ASCII_END as u8)
            .filter(|&byte| self.has_ascii(byte))
            .map(|byte| (char::from(byte), char::from(byte)));
        let wide = self.wide.iter().filter_map(|&(start, end)| {
            // Ranges come from `char`s, so their ends are always `char`s.
            Some((char::from_u32(start)?, char::from_u32(end)?))
        });
        ascii.chain(wide)
    }

    pub(crate) fn disjoint(&self, other: &CharSet) -> bool {
        self.ascii.iter().zip(&other.ascii).all(|(a, b)| a & b == 0)
            && self.wide.iter().all(|&(start, end)| {
                let at = other.wide.partition_point(|&(_, last)| last < start);
                other.wide.get(at).is_none_or(|&(first, _)| first > end)
            })
    }
}

#[derive(Default)]
struct Sets {
    /// By class text as written, so `[_$\p{L}]` is read once.
    parsed: HashMap<(Box<str>, bool), Arc<CharSet>>,
    unique: HashMap<Arc<CharSet>, ()>,
}

/// There are a few hundred distinct classes in all the bundled grammars
/// together, so they are kept.
static SETS: LazyLock<Mutex<Sets>> = LazyLock::new(Mutex::default);

pub(crate) fn intern(set: CharSet) -> Arc<CharSet> {
    SETS.lock()
        .unwrap_or_else(PoisonError::into_inner)
        .intern(set)
}

impl Sets {
    fn intern(&mut self, set: CharSet) -> Arc<CharSet> {
        if let Some((found, ())) = self.unique.get_key_value(&set) {
            return found.clone();
        }
        let set = Arc::new(set);
        self.unique.insert(set.clone(), ());
        set
    }
}

fn from_class(class: &ClassUnicode) -> CharSet {
    CharSet::from_ranges(class.iter().map(|range| (range.start(), range.end())))
}

/// The class written as `text`, in the syntax of the `regex` crate.
pub(crate) fn class(text: &str, fold: bool) -> Option<Arc<CharSet>> {
    let mut sets = SETS.lock().unwrap_or_else(PoisonError::into_inner);
    let key = (Box::from(text), fold);
    if let Some(found) = sets.parsed.get(&key) {
        return Some(found.clone());
    }
    let hir = ParserBuilder::new()
        .case_insensitive(fold)
        .build()
        .parse(text)
        .ok()?;
    let set = match hir.kind() {
        HirKind::Class(Class::Unicode(class)) => from_class(class),
        HirKind::Class(Class::Bytes(class)) => from_class(&class.to_unicode_class()?),
        HirKind::Literal(literal) => {
            let mut chars = std::str::from_utf8(&literal.0).ok()?.chars();
            let c = chars.next().filter(|_| chars.next().is_none())?;
            CharSet::from_ranges([(c, c)])
        }
        _ => return None,
    };
    let set = sets.intern(set);
    sets.parsed.insert(key, set.clone());
    Some(set)
}

/// `c` and the characters that differ from it only by case.
pub(crate) fn folded(c: char) -> CharSet {
    let mut class = ClassUnicode::new([ClassUnicodeRange::new(c, c)]);
    // Fails only when the case tables are not linked; the class is then `c`.
    let _ = class.try_case_fold_simple();
    from_class(&class)
}

/// Letters, marks, digits and connectors: what `\b` calls a word.
static WORD: LazyLock<CharSet> = LazyLock::new(|| {
    class(r"\w", false).map_or_else(
        || CharSet::from_ranges([('0', '9'), ('A', 'Z'), ('_', '_'), ('a', 'z')]),
        |set| CharSet::from_ranges(set.ranges()),
    )
});

pub(crate) fn is_word(c: char) -> bool {
    if c.is_ascii() {
        c.is_ascii_alphanumeric() || c == '_'
    } else {
        WORD.has_wide(u32::from(c))
    }
}
