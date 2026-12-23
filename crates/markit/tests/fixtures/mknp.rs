//! An independent model of a host that applies MKNP version 2 patches.
use super::mkbp;
use serde_json::Value;

fn word(bytes: &[u8], at: &mut usize) -> usize {
    let value = u32::from_le_bytes(bytes[*at..*at + 4].try_into().unwrap()) as usize;
    *at += 4;
    value
}

/// Applies one patch the way the Swift and Kotlin readers do. Returns the
/// number of extension records.
pub fn apply(host: &mut Vec<Value>, bytes: &[u8]) -> usize {
    assert_eq!(&bytes[..4], b"MKNP");
    let mut at = 4;
    assert_eq!(word(bytes, &mut at), 2);
    let replace_from = word(bytes, &mut at);
    let _finalized = word(bytes, &mut at);
    let _source = word(bytes, &mut at);
    let _parsed = word(bytes, &mut at);
    let count = word(bytes, &mut at);
    let mut previous = host.split_off(replace_from.min(host.len()));
    let mut extensions = 0;
    for i in 0..count {
        let kind = word(bytes, &mut at);
        let header: Vec<usize> = if kind == 1 {
            (0..4).map(|_| word(bytes, &mut at)).collect()
        } else {
            assert_eq!(kind, 0);
            Vec::new()
        };
        let len = word(bytes, &mut at);
        let mut document = mkbp::decode(&bytes[at..at + len]);
        at += len;
        if kind == 1 {
            extensions += 1;
            let old = previous
                .get_mut(i)
                .expect("extension of a block the host holds");
            let (keep_text, head, keep_from, keep_to) =
                (header[0], header[1], header[2], header[3]);
            let old_text: Vec<u16> = old["text"].as_str().unwrap().encode_utf16().collect();
            let mut text = String::from_utf16(&old_text[..keep_text]).unwrap();
            text.push_str(document["text"].as_str().unwrap());
            let fresh = document["spans"].as_array().unwrap().clone();
            let old_spans = old["spans"].as_array().unwrap();
            let mut spans = fresh[..head].to_vec();
            spans.extend_from_slice(&old_spans[keep_from..keep_to]);
            spans.extend_from_slice(&fresh[head..]);
            document["text"] = Value::String(text);
            document["spans"] = Value::Array(spans);
        }
        host.push(document);
    }
    assert_eq!(at, bytes.len());
    drop(previous.drain(..));
    extensions
}
