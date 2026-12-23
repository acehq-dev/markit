//! Long lists and tables render only their open items on each append, and
//! text around footnotes settles. Hosts must still end up, after every append,
//! with what a full render of the same text shows: random documents built from
//! lines that join, split, loosen, nest or end a list or table, or that define
//! and use notes, are streamed in random pieces.
#[path = "fixtures/mkbp.rs"]
mod mkbp;
#[path = "fixtures/mknp.rs"]
mod mknp;

use markit::{Flavor, RenderedBlock, StreamRenderer};
use serde_json::Value;
use std::sync::Arc;

struct Random(u64);
impl Random {
    fn below(&mut self, n: usize) -> usize {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 33) as usize % n
    }
    fn pick<'a>(&mut self, from: &[&'a str]) -> &'a str {
        from[self.below(from.len())]
    }
}

const WORDS: &[&str] = &[
    "plain words",
    "`code`",
    "**bold**",
    "[a link](https://example.com/a)",
    "https://example.com",
    "costs $5",
    "$x + 1$",
    "\\(y\\)",
    "\\[z",
    "$$w",
    "$$",
    "\\]",
    "é 😀",
    "[shortcut]",
    "a | b",
    "<kbd>K</kbd>",
    "<b>open",
    "`half",
    "**half",
    ":tada:",
    "#12",
    "src/main.rs:4",
    "~~gone~~",
    "![alt](https://x.test/a.png)",
    "$HOME",
    "\\",
    "[^1]",
];
const LISTS: &[&str] = &[
    "- ", "- ", "- ", "- ", "- ", "- ", "- [ ] ", "- [x] ", "  - ", " - ", "    ", "  ", "", "\t",
];
const ORDERED: &[&str] = &[
    "1. ", "2. ", "7. ", "1. ", "3. ", "   - ", "   ", " 4. ", "1) ",
];
const RARE: &[&str] = &[
    "",
    "",
    "",
    "* star",
    "---",
    "***",
    "# Heading",
    "> quote",
    "```ts",
    "```",
    "   ```ts",
    "   ```",
    "  ```mermaid",
    "  ```",
    "[shortcut]: https://late.example\n",
    "[^1]: A note.\n",
    "    indented",
    "<details>",
    "</details>",
    "-",
    "1.",
    "<!-- c",
    "| x |",
    "text after",
];

fn document(random: &mut Random) -> String {
    let mut out = String::from(random.pick(&["", "Intro.\n\n", "Intro\n", "> q\n\n", "    \n"]));
    let kind = random.below(3);
    let loose = random.below(3) == 0;
    let eol = if random.below(8) == 0 { "\r\n" } else { "\n" };
    // How often a line is an odd one: never, seldom, or often.
    let odd = [usize::MAX, usize::MAX, 24, 6][random.below(4)];
    if kind == 2 {
        out += random.pick(&["| a | b |", "a | b", "| a |", "| | |", "| $a | b |"]);
        out += eol;
        out += random.pick(&["|---|:-:|", "--|--", "|---|", "| - | -: |"]);
        out += eol;
    }
    for _ in 0..16 + random.below(24) {
        if odd != usize::MAX && random.below(odd) == 0 {
            out += random.pick(RARE);
            out += eol;
            continue;
        }
        let plain = odd == usize::MAX && random.below(4) > 0;
        let mut words = String::new();
        for _ in 0..random.below(5) {
            words += if plain {
                "plain words"
            } else {
                random.pick(WORDS)
            };
            words += " ";
        }
        match kind {
            0 => {
                out += &format!(
                    "{}{words}",
                    random.pick(if plain { &["- "] } else { LISTS })
                )
            }
            1 => {
                out += &format!(
                    "{}{words}",
                    random.pick(if plain { &["1. "] } else { ORDERED })
                )
            }
            _ => out += &format!("| {words} | {} |", random.pick(WORDS)),
        }
        out += eol;
        if loose && kind != 2 && random.below(8) > 0 {
            out += eol;
        }
    }
    out
}

const NOTED: &[&str] = &[
    "Plain words that settle.\n\n",
    "Plain words that settle.\n\n",
    "One[^1] and two[^2].\n\n",
    "Late[^late], again[^1] and [^LATE].\n\n",
    "- item[^2]\n- [ ] task[^3]\n\n",
    "    indented\n\n",
    "[^1]: The first `note`.\n\n",
    "[^2]: Second, see[^3].\n    More of it.\n\n",
    "[^1]: Twice.\n",
    "[^3]: Third with $x$\n\n    ```rust\n    let a = 1;\n    ```\n\n",
    "[^late]: Late.\n",
    "> [^3]: Quoted.\n\n",
    "```ts\nlet b = 2;\n```\n\n",
    "[^4]: Nobody asked.\n\n",
    "# Title[^3]\n\n",
    "<details>\n\n",
    "</details>\n\n",
    "***\n\n",
    "Costs $5 and $$open\n\n",
    "[ref] and [^4]\n\n",
];

fn noted_document(random: &mut Random) -> String {
    let count = 6 + random.below(14);
    (0..count).map(|_| random.pick(NOTED)).collect()
}

fn pieces(random: &mut Random, text: &str) -> Vec<String> {
    let most = [3, 20, 90][random.below(3)];
    let mut parts = Vec::new();
    let mut part = String::new();
    let mut want = 1;
    for c in text.chars() {
        part.push(c);
        if part.chars().count() >= want {
            parts.push(std::mem::take(&mut part));
            want = 1 + random.below(most);
        }
    }
    parts.push(part);
    parts
}

fn whole(text: &str, stream: StreamRenderer) -> Vec<Arc<RenderedBlock>> {
    let mut stream = stream;
    stream.append(text, true).blocks
}

fn html_of(blocks: &[Arc<RenderedBlock>]) -> String {
    blocks.iter().map(|block| block.html.as_str()).collect()
}

fn word(bytes: &[u8], at: &mut usize) -> usize {
    let value = u32::from_le_bytes(bytes[*at..*at + 4].try_into().unwrap()) as usize;
    *at += 4;
    value
}

/// Applies a patch the way `render-core.js` and the page do: the worker holds
/// only the HTML it decoded `last`. Code payloads are only skipped: the web
/// tests check those.
fn apply_web(host: &mut Vec<String>, last: &mut String, bytes: &[u8]) {
    let mut at = 4;
    assert_eq!(word(bytes, &mut at), 2);
    let replace_from = word(bytes, &mut at);
    at += 12;
    let count = word(bytes, &mut at);
    host.truncate(replace_from);
    let before = last.clone();
    for _ in 0..count {
        let keep = word(bytes, &mut at);
        let len = word(bytes, &mut at);
        let kept: Vec<u16> = match keep {
            0 => Vec::new(),
            _ => before.encode_utf16().collect(),
        };
        let html = std::str::from_utf8(&bytes[at..at + len]).unwrap();
        *last = String::from_utf16(&kept[..keep]).unwrap() + html;
        host.push(last.clone());
        at += len;
        for _ in 0..word(bytes, &mut at) {
            let flags = word(bytes, &mut at);
            at += 8;
            for _ in 0..1 + usize::from(flags & 4 != 0) + usize::from(flags & 1 != 0) {
                at += word(bytes, &mut at);
            }
            for _ in 0..1 + usize::from(flags & 8 != 0) {
                at += 4 * word(bytes, &mut at);
            }
        }
    }
    assert_eq!(at, bytes.len());
}

fn check(seed: u64, document: fn(&mut Random) -> String) -> usize {
    let mut random = Random(seed.wrapping_mul(0x9e37_79b9_7f4a_7c15) | 1);
    let text = document(&mut random);
    let flavor = [Flavor::Default, Flavor::Github, Flavor::Agent][random.below(3)];
    let parts = pieces(&mut random, &text);
    let mut both = StreamRenderer::new().with_flavor(flavor);
    let mut native = StreamRenderer::new_native().with_flavor(flavor);
    let mut web = StreamRenderer::new_web().with_flavor(flavor);
    let (mut both_host, mut native_host, mut web_host) = (Vec::new(), Vec::new(), Vec::new());
    let mut worker = String::new();
    let mut source = String::new();
    let mut extensions = 0;
    for part in &parts {
        source.push_str(part);
        let patch = both.append(part, false);
        both_host.truncate(patch.replace_from);
        both_host.extend(patch.blocks);
        extensions += mknp::apply(
            &mut native_host,
            &native.append_native_patch(part, false).unwrap(),
        );
        apply_web(
            &mut web_host,
            &mut worker,
            &web.append_web_patch(part, false),
        );

        let expected = whole(&source, StreamRenderer::new().with_flavor(flavor));
        let label = format!("seed {seed} {flavor:?} after {source:?}");
        assert_eq!(html_of(&both_host), html_of(&expected), "html, {label}");
        let documents: Vec<Value> = expected
            .iter()
            .map(|block| serde_json::to_value(block.document.as_ref().unwrap()).unwrap())
            .collect();
        let shown: Vec<Value> = both_host
            .iter()
            .map(|block| serde_json::to_value(block.document.as_ref().unwrap()).unwrap())
            .collect();
        assert_eq!(shown, documents, "documents, {label}");
        assert_eq!(native_host, documents, "native patches, {label}");
        let expected = whole(&source, StreamRenderer::new_web().with_flavor(flavor));
        assert_eq!(
            web_host.concat(),
            html_of(&expected),
            "web patches, {label}"
        );
    }
    extensions
}

/// Checks 150 documents, from `MARKIT_SEED` when set. With
/// `MARKIT_KEEP_GOING` every failure is printed.
fn check_many(document: fn(&mut Random) -> String) -> usize {
    let from: u64 = std::env::var("MARKIT_SEED").map_or(1, |seed| seed.parse().unwrap());
    let keep_going = std::env::var("MARKIT_KEEP_GOING").is_ok();
    (from..from + 150)
        .map(|seed| match keep_going {
            false => check(seed, document),
            true => std::panic::catch_unwind(|| check(seed, document)).unwrap_or(0),
        })
        .sum()
}

#[test]
fn random_lists_and_tables_match_a_full_render_after_every_append() {
    let extensions = check_many(document);
    assert!(extensions > 500, "only {extensions} updates were small");
}

#[test]
fn random_footnotes_match_a_full_render_after_every_append() {
    check_many(noted_document);
}

#[test]
fn text_after_a_footnote_settles() {
    let mut stream = StreamRenderer::new_html().with_flavor(Flavor::Agent);
    stream.append("The claim.[^1]\n\n[^1]: The source.\n\n", false);
    let long = "A settled paragraph.\n\n".repeat(50);
    stream.append(&long, false);
    let patch = stream.append("The next one[^1]", false);
    assert!(
        patch.parsed_bytes < 100,
        "read {} bytes",
        patch.parsed_bytes
    );
    assert!(
        patch.blocks.len() <= 2,
        "sent {} blocks",
        patch.blocks.len()
    );
}
