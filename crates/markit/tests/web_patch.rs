//! MKWP patches applied by an independent page model must give, after every
//! append, the HTML, code, colours and diff rows a full render gives.
#[path = "fixtures/mkwp.rs"]
mod mkwp;
#[path = "fixtures/stream_sequences.rs"]
mod sequences;

use markit::StreamRenderer;

fn check(parts: &[String], label: &str) -> usize {
    let mut stream = StreamRenderer::new_web();
    let (mut page, mut markdown, mut kept) = (Vec::new(), String::new(), 0);
    for (i, part) in parts.iter().enumerate() {
        markdown.push_str(part);
        let finalized = i + 1 == parts.len();
        let bytes = stream.append_web_patch(part, finalized);
        kept += mkwp::apply(&mut page, &bytes, &markdown);
        let expected = mkwp::blocks_of(&StreamRenderer::new_web().append(&markdown, true));
        assert_eq!(page, expected, "{label}: after part {i} {part:?}");
    }
    kept
}

fn chunks(source: &str, size: usize) -> Vec<String> {
    let chars: Vec<char> = source.chars().collect();
    chars.chunks(size).map(|c| c.iter().collect()).collect()
}

fn by_line(source: &str) -> Vec<String> {
    source.split_inclusive('\n').map(String::from).collect()
}

#[test]
fn patches_rebuild_full_renders_for_stream_fixtures() {
    for (i, parts) in sequences::sequences().into_iter().enumerate() {
        // The first is one long heading list, which has no code to check.
        if i > 0 {
            check(&parts, &format!("sequence {i}"));
        }
    }
}

#[test]
fn growing_code_keeps_what_the_page_has() {
    let rust = "fn café(v: i64) -> i64 {\n    /* 🦀\n     still */ v + 1 // end\n}\n".repeat(6);
    let python = "def f(x):\n    \"\"\"doc 🦀\n    more\"\"\"\n    return x  # c\n".repeat(6);
    let diff = "@@ -1,2 +1,2 @@ fn é\n-old café\n+new\n ctx\ndiff --git a/x b/x\n".repeat(5);
    let open_comment = format!(
        "fn a() {{}}\n/* open\n{}*/ fn x() {{}}\n",
        "still\n".repeat(9)
    );
    for (name, source) in [
        (
            "rust",
            format!("Intro 🦀.\n\n```rust\n{rust}```\n\nAfter.\n"),
        ),
        ("python", format!("```python\n{python}")),
        ("diff", format!("```diff title=\"a b.diff\"\n{diff}```\n")),
        ("diff that never ends", format!("```diff\n{diff}")),
        ("plain", format!("```\n{rust}```\n")),
        ("open comment", format!("```rust\n{open_comment}```\nEnd")),
    ] {
        assert!(check(&by_line(&source), name) > 0, "{name}: nothing kept");
        for size in [1, 7, 40] {
            check(&chunks(&source, size), &format!("{name} by {size}"));
        }
    }
}

#[test]
fn code_in_finished_list_items_stays() {
    let source: String = (0..24)
        .map(|i| {
            format!(
                "{}. Step {i}\n\n   ```ts\n   const v{i} = {i};\n   ```\n",
                i + 1
            )
        })
        .collect();
    let mut stream = StreamRenderer::new_web();
    let (mut page, mut markdown, mut most) = (Vec::new(), String::new(), 0);
    for (i, part) in chunks(&source, 9).iter().enumerate() {
        markdown.push_str(part);
        let bytes = stream.append_web_patch(part, false);
        mkwp::apply(&mut page, &bytes, &markdown);
        let expected = mkwp::blocks_of(&StreamRenderer::new_web().append(&markdown, true));
        assert_eq!(page, expected, "after part {i}");
        if markdown.len() > source.len() / 2 {
            most = most.max(bytes.len());
        }
    }
    assert!(most < 2048, "an update sent {most} bytes");
}

#[test]
fn an_update_of_long_code_stays_small() {
    for (language, line) in [
        ("ts", "const v = f(1, \"é\"); // note\n"),
        ("diff", "+added\n"),
    ] {
        let mut stream = StreamRenderer::new_web();
        stream.append_web_patch(&format!("```{language}\n"), false);
        let largest = (0..3000)
            .map(|_| stream.append_web_patch(line, false).len())
            .skip(10)
            .max();
        assert!(largest < Some(512), "{language}: {largest:?} bytes");
    }
}

#[test]
fn full_and_patch_appends_can_interleave() {
    let body = "let x = \"v\"; // é\n".repeat(30);
    let source = format!("```rust\n{body}```\n\nTail\n");
    let mut stream = StreamRenderer::new_web();
    let (mut page, mut markdown) = (Vec::new(), String::new());
    for (i, part) in chunks(&source, 11).iter().enumerate() {
        markdown.push_str(part);
        if i % 3 == 0 {
            let patch = stream.append(part, false);
            page.truncate(patch.replace_from);
            page.extend(mkwp::blocks_of(&patch));
        } else {
            mkwp::apply(&mut page, &stream.append_web_patch(part, false), &markdown);
        }
        let expected = mkwp::blocks_of(&StreamRenderer::new_web().append(&markdown, true));
        assert_eq!(page, expected, "after part {i}");
    }
}
