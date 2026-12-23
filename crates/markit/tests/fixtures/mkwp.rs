//! An independent model of the page that applies MKWP patches (see
//! docs/binary-transport.md) to the blocks it already has.
use markit::{FenceInfo, RenderPatch};

#[derive(Debug, Clone, PartialEq)]
pub struct Code {
    pub source: String,
    pub info: FenceInfo,
    pub words: Vec<u32>,
    pub rows: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Block {
    pub html: String,
    pub codes: Vec<Code>,
}

struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl Reader<'_> {
    fn word(&mut self) -> usize {
        let word = &self.bytes[self.at..self.at + 4];
        self.at += 4;
        u32::from_le_bytes(word.try_into().unwrap()) as usize
    }
    fn text(&mut self) -> String {
        let len = self.word();
        self.at += len;
        let text = &self.bytes[self.at - len..self.at];
        String::from_utf8(text.to_vec()).unwrap()
    }
    fn words(&mut self) -> Vec<u32> {
        (0..self.word()).map(|_| self.word() as u32).collect()
    }
}

/// Applies `bytes`, which `markdown` gave, and returns how many parts of
/// `page` it kept.
pub fn apply(page: &mut Vec<Block>, bytes: &[u8], markdown: &str) -> usize {
    let units: Vec<u16> = markdown.encode_utf16().collect();
    let mut read = Reader { bytes, at: 4 };
    assert_eq!((&bytes[..4], read.word()), (&b"MKWP"[..], 3));
    let replace_from = read.word();
    let _finalized = read.word();
    assert_eq!(read.word(), markdown.len());
    let _parsed = read.word();
    let held = page.split_off(replace_from);
    let mut kept = 0;
    for index in 0..read.word() {
        let last = held.get(index);
        let keep = read.word();
        let mut html = match keep {
            0 => String::new(),
            keep => {
                let units: Vec<u16> = last.unwrap().html.encode_utf16().collect();
                String::from_utf16(&units[..keep]).unwrap()
            }
        };
        html += &read.text();
        let keep_codes = read.word();
        let mut codes = last
            .map_or(&[][..], |last| &last.codes[..keep_codes])
            .to_vec();
        kept += keep + keep_codes;
        for at in 0..read.word() {
            let flags = read.word();
            let (start, end) = (read.word(), read.word());
            let info = FenceInfo {
                language: read.text(),
                diff: flags & 2 != 0,
                file: (flags & 4 != 0).then(|| read.text()),
            };
            let source = match flags & 1 {
                0 => String::from_utf16(&units[start..end]).unwrap(),
                _ => read.text(),
            };
            let before = last.and_then(|last| last.codes.get(keep_codes + at));
            let keep = read.word();
            let mut words = match keep {
                0 => Vec::new(),
                keep => before.unwrap().words[..keep].to_vec(),
            };
            words.extend(read.words());
            kept += keep;
            let mut rows = Vec::new();
            if flags & 8 != 0 {
                let keep = read.word();
                let new = read.words();
                rows.extend(&new[..2]);
                if keep > 0 {
                    rows.extend(&before.unwrap().rows[2..keep]);
                }
                rows.extend(&new[2..]);
                kept += keep;
            }
            codes.push(Code {
                source,
                info,
                words,
                rows,
            });
        }
        page.push(Block { html, codes });
    }
    assert_eq!(read.at, bytes.len());
    kept
}

/// What a page shows for a patch that sent everything.
pub fn blocks_of(patch: &RenderPatch) -> Vec<Block> {
    let blocks = patch.blocks.iter().map(|block| Block {
        html: block.html.clone(),
        codes: (block.codes.iter())
            .map(|code| Code {
                source: code.source.clone(),
                info: code.info.clone(),
                words: markit::highlight_packed(&code.source, &code.info.language),
                rows: match code.info.diff {
                    true => markit::diff_rows_packed(&code.source),
                    false => Vec::new(),
                },
            })
            .collect(),
    });
    blocks.collect()
}
