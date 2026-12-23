//! Compact web-worker patch. Prose HTML is still text. Top-level fence bodies
//! are UTF-16 offsets into the Markdown the host already has, plus packed
//! highlight words, so the worker does not JSON-encode or re-scan the source.
//! A block that grows is sent as what follows the part the page already has.
use crate::highlight::WordChange;
use crate::{FenceInfo, RenderPatch, WebCode};

const MAGIC: &[u8; 4] = b"MKWP";

fn put_u32(out: &mut Vec<u8>, value: u32) {
    out.extend_from_slice(&value.to_le_bytes());
}

fn put_bytes(out: &mut Vec<u8>, bytes: &[u8]) {
    put_u32(out, bytes.len() as u32);
    out.extend_from_slice(bytes);
}

/// More items or rows for the open last block.
pub(crate) struct WebItems {
    /// UTF-16 units of the block's current HTML that stay.
    pub keep_utf16: usize,
    pub html: String,
    /// Code bodies that stay.
    pub keep_codes: usize,
    pub codes: Vec<WebCode>,
}

/// More code for the open fence that is the last block.
pub(crate) struct WebFence {
    pub utf16: (u32, u32),
    pub info: FenceInfo,
    pub ranges: WordChange,
    pub rows: Option<WordChange>,
}

pub(crate) enum WebChange {
    Items(WebItems),
    Fence(WebFence),
}

/// The open last block, sent as what follows the part the page already has.
pub(crate) struct WebExtension {
    pub index: usize,
    pub change: WebChange,
    pub finalized: bool,
    pub source_bytes: usize,
    pub parsed_bytes: usize,
}

/// Version 3 little-endian patch. Each block starts with the UTF-16 units of
/// the HTML the page holds for it that stay in front of the block's own, and
/// how many of its code bodies stay. `flags` bit 0 embeds source bytes, bit 1
/// is a diff fence, bit 2 embeds a file name, bit 3 appends diff rows. Packed
/// words match `highlight_packed`; diff rows match `diff_rows_packed`. Each
/// list of words starts with how many the page keeps in front of it.
pub fn encode_web_patch(patch: &RenderPatch) -> Vec<u8> {
    let mut out = Vec::with_capacity(256);
    encode_header(
        &mut out,
        patch.replace_from,
        patch.finalized,
        patch.source_bytes,
        patch.parsed_bytes,
        patch.blocks.len(),
    );
    for block in &patch.blocks {
        encode_block(&mut out, (0, &block.html), (0, &block.codes));
    }
    out
}

pub(crate) fn encode_web_extension(extension: &WebExtension) -> Vec<u8> {
    let mut out = Vec::with_capacity(256);
    encode_header(
        &mut out,
        extension.index,
        extension.finalized,
        extension.source_bytes,
        extension.parsed_bytes,
        1,
    );
    match &extension.change {
        WebChange::Items(items) => encode_block(
            &mut out,
            (items.keep_utf16, &items.html),
            (items.keep_codes, &items.codes),
        ),
        WebChange::Fence(fence) => {
            put_u32(&mut out, crate::stream_fence::WEB_SECTION.len() as u32);
            put_bytes(&mut out, b"");
            put_u32(&mut out, 0);
            put_u32(&mut out, 1);
            encode_code(&mut out, fence, None);
        }
    }
    out
}

fn encode_header(
    out: &mut Vec<u8>,
    replace_from: usize,
    finalized: bool,
    source_bytes: usize,
    parsed_bytes: usize,
    blocks: usize,
) {
    out.extend_from_slice(MAGIC);
    put_u32(out, 3);
    put_u32(out, replace_from as u32);
    put_u32(out, u32::from(finalized));
    put_u32(out, source_bytes as u32);
    put_u32(out, parsed_bytes as u32);
    put_u32(out, blocks as u32);
}

/// `html` and `codes`, each after how much of the page's own stays.
fn encode_block(out: &mut Vec<u8>, html: (usize, &str), codes: (usize, &[WebCode])) {
    put_u32(out, html.0 as u32);
    put_bytes(out, html.1.as_bytes());
    put_u32(out, codes.0 as u32);
    put_u32(out, codes.1.len() as u32);
    for code in codes.1 {
        let fence = WebFence {
            utf16: code.utf16.unwrap_or((0, 0)),
            info: code.info.clone(),
            ranges: WordChange {
                keep: 0,
                words: crate::highlight_packed(&code.source, &code.info.language),
            },
            rows: code.info.diff.then(|| WordChange {
                keep: 0,
                words: crate::diff_rows_packed(&code.source),
            }),
        };
        encode_code(out, &fence, code.utf16.is_none().then_some(&code.source));
    }
}

fn encode_code(out: &mut Vec<u8>, code: &WebFence, source: Option<&str>) {
    let mut flags = 0u32;
    if source.is_some() {
        flags |= 1;
    }
    if code.info.diff {
        flags |= 2;
    }
    if code.info.file.is_some() {
        flags |= 4;
    }
    if code.rows.is_some() {
        flags |= 8;
    }
    put_u32(out, flags);
    put_u32(out, code.utf16.0);
    put_u32(out, code.utf16.1);
    put_bytes(out, code.info.language.as_bytes());
    if let Some(file) = &code.info.file {
        put_bytes(out, file.as_bytes());
    }
    if let Some(source) = source {
        put_bytes(out, source.as_bytes());
    }
    put_words(out, &code.ranges);
    if let Some(rows) = &code.rows {
        put_words(out, rows);
    }
}

fn put_words(out: &mut Vec<u8>, change: &WordChange) {
    put_u32(out, change.keep as u32);
    put_u32(out, change.words.len() as u32);
    out.reserve(change.words.len() * 4);
    for word in &change.words {
        put_u32(out, *word);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::StreamRenderer;

    fn take_u32(bytes: &[u8], at: &mut usize) -> u32 {
        let value = u32::from_le_bytes(bytes[*at..*at + 4].try_into().unwrap());
        *at += 4;
        value
    }
    fn take_bytes<'a>(bytes: &'a [u8], at: &mut usize) -> &'a [u8] {
        let len = take_u32(bytes, at) as usize;
        let slice = &bytes[*at..*at + len];
        *at += len;
        slice
    }

    #[test]
    fn top_level_fence_patch_uses_utf16_offsets_and_packed_ranges() {
        let markdown = "```rust\nfn café() {\n    let s = \"😀\";\n}\n";
        let mut stream = StreamRenderer::new_web();
        let patch = stream.append(markdown, false);
        let code = &patch.blocks[0].codes[0];
        let (start, end) = code.utf16.expect("top-level body is a slice");
        let units: Vec<u16> = markdown.encode_utf16().collect();
        let body = String::from_utf16(&units[start as usize..end as usize]).unwrap();
        assert_eq!(body, code.source);
        let encoded = encode_web_patch(&patch);
        assert_eq!(&encoded[..4], b"MKWP");
        let mut at = 4;
        assert_eq!(take_u32(&encoded, &mut at), 3);
        assert_eq!(take_u32(&encoded, &mut at), 0);
        let _finalized = take_u32(&encoded, &mut at);
        let _source_bytes = take_u32(&encoded, &mut at);
        let _parsed = take_u32(&encoded, &mut at);
        assert_eq!(take_u32(&encoded, &mut at), 1);
        assert_eq!(take_u32(&encoded, &mut at), 0);
        let html = take_bytes(&encoded, &mut at);
        assert!(std::str::from_utf8(html).unwrap().contains("mk-codeblock"));
        assert_eq!(take_u32(&encoded, &mut at), 0);
        assert_eq!(take_u32(&encoded, &mut at), 1);
        let flags = take_u32(&encoded, &mut at);
        assert_eq!(flags & 1, 0, "source bytes stay on the host");
        assert_eq!(take_u32(&encoded, &mut at), start);
        assert_eq!(take_u32(&encoded, &mut at), end);
        assert_eq!(take_bytes(&encoded, &mut at), b"rust");
        assert_eq!(take_u32(&encoded, &mut at), 0);
        let words = take_u32(&encoded, &mut at) as usize;
        let mut packed = Vec::with_capacity(words);
        for _ in 0..words {
            packed.push(take_u32(&encoded, &mut at));
        }
        assert_eq!(packed, crate::highlight_packed(&code.source, "rust"));
        assert_eq!(at, encoded.len());
    }

    #[test]
    fn diff_fence_patch_ends_with_its_numbered_rows() {
        let markdown = "```diff\n@@ -1 +1 @@\n-a\n+b\n```\n";
        let mut stream = StreamRenderer::new_web();
        let encoded = encode_web_patch(&stream.append(markdown, true));
        let rows = crate::diff_rows_packed("@@ -1 +1 @@\n-a\n+b\n");
        assert_eq!(rows[..2], [1, 1]);
        let mut tail = Vec::new();
        put_u32(&mut tail, rows.len() as u32);
        for word in &rows {
            put_u32(&mut tail, *word);
        }
        assert!(encoded.ends_with(&tail));
    }

    #[test]
    fn nested_fence_patch_embeds_rewritten_source() {
        let markdown = "> ```ts title=\"nested.ts\"\n> const x = 1;\n> const y = 2;\n> ```\n";
        let mut stream = StreamRenderer::new_web();
        let patch = stream.append(markdown, true);
        let code = patch
            .blocks
            .iter()
            .flat_map(|block| block.codes.iter())
            .next()
            .expect("nested fence");
        assert!(code.utf16.is_none());
        let encoded = encode_web_patch(&patch);
        assert!(encoded
            .windows(code.source.len())
            .any(|window| window == code.source.as_bytes()));
    }
}
