//! A host that draws formulas itself gets every one as TeX, streamed or whole.
use markit::{Flavor, StreamRenderer, Style};

const TEXT: &str = "Say $x^2$ and \\(\\nosuchcommand{y}\\).\n\n$$\n\\frac{a}{b}\n$$\n\n\
    - one $a$\n- two $b$\n- three $c$\n- four $d$\n\n\
    | n | f |\n| - | - |\n| 1 | $e$ |\n| 2 | $f$ |\n| 3 | $g$ |\n| 4 | $h$ |\n\n`$code$`\n";

fn formulas(renderer: &mut StreamRenderer, step: usize) -> Vec<(String, bool, bool)> {
    let mut blocks = Vec::new();
    let chars: Vec<char> = TEXT.chars().collect();
    let count = chars.len().div_ceil(step);
    for (index, part) in chars.chunks(step).enumerate() {
        let part: String = part.iter().collect();
        let patch = renderer.append(&part, index + 1 == count);
        blocks.truncate(patch.replace_from);
        blocks.extend(patch.blocks);
    }
    let documents = blocks.iter().filter_map(|block| block.document.as_ref());
    documents
        .flat_map(|document| &document.spans)
        .filter_map(|span| match &span.style {
            Style::Math {
                tex, display, png, ..
            } => Some((tex.trim().to_owned(), *display, png.is_empty())),
            _ => None,
        })
        .collect()
}

#[test]
fn every_formula_comes_over_as_tex_without_a_picture() {
    let mut expected = vec![
        ("x^2".to_owned(), false, true),
        ("\\nosuchcommand{y}".to_owned(), false, true),
        ("\\frac{a}{b}".to_owned(), true, true),
    ];
    expected.extend(["a", "b", "c", "d", "e", "f", "g", "h"].map(|tex| (tex.into(), false, true)));
    for flavor in [Flavor::Default, Flavor::Agent, Flavor::Github] {
        for step in [1, 7, TEXT.len()] {
            let mut renderer = StreamRenderer::new_native()
                .with_flavor(flavor)
                .with_source_math(true);
            assert_eq!(formulas(&mut renderer, step), expected, "{flavor:?} {step}");
        }
    }
}

#[cfg(not(target_arch = "wasm32"))]
#[test]
fn formulas_are_drawn_unless_the_host_asks_for_tex() {
    let drawn = formulas(&mut StreamRenderer::new_native(), TEXT.len());
    assert_eq!(drawn.len(), 10);
    assert!(drawn.iter().all(|(.., no_picture)| !no_picture));
}
