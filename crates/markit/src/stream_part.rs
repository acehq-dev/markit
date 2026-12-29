//! Drawing a run of list items or table rows on its own, so it can be joined
//! to the ones drawn before it.
use crate::document::{Block, Span};
use crate::{Flavor, WebCode};
use pulldown_cmark::Event;
use std::ops::Range;

#[derive(Clone, Copy)]
pub(crate) struct Mode {
    pub web: bool,
    pub html: bool,
    pub native: bool,
    pub flavor: Flavor,
    pub source_math: bool,
}

/// Rendered items. Document offsets are relative to the part's own start.
#[derive(Clone, PartialEq, Default)]
pub(crate) struct Part {
    pub html: String,
    pub codes: Vec<WebCode>,
    pub text: String,
    pub units: usize,
    pub spans: Vec<Span>,
    pub blocks: Vec<Block>,
}

impl Part {
    pub(crate) fn append(&mut self, mut next: Self) {
        self.html.push_str(&next.html);
        self.codes.extend(next.codes);
        self.text.push_str(&next.text);
        shift(&mut next.spans, self.units);
        self.spans.append(&mut next.spans);
        join_blocks(&mut self.blocks, next.blocks, self.units);
        self.units += next.units;
    }
}

pub(crate) fn shift(spans: &mut [Span], by: usize) {
    for span in spans {
        span.start += by;
        span.end += by;
    }
}

/// Text on both sides of a boundary is one native pane.
pub(crate) fn join_blocks(blocks: &mut Vec<Block>, next: Vec<Block>, by: usize) {
    for mut block in next {
        block.start += by;
        block.end += by;
        match blocks.last_mut() {
            Some(last)
                if last.kind == "text" && block.kind == "text" && last.end == block.start =>
            {
                last.end = block.end;
            }
            _ => blocks.push(block),
        }
    }
}

/// Where a run of items is drawn.
pub(crate) struct Run<'r, 'p> {
    pub prepared: &'r crate::math::Prepared<'p>,
    pub mode: Mode,
    /// The stream's Markdown, and where the run starts and ends in it.
    pub source: &'r str,
    pub range: Range<usize>,
    pub first_task: usize,
    pub first_code: usize,
}

impl Run<'_, '_> {
    pub(crate) fn draw<'a>(&self, events: Vec<Event<'a>>, marks: crate::github::Marks) -> Part {
        let mut part = Part::default();
        let github = self.mode.flavor.github_markdown();
        let none = crate::github::Footnotes::default();
        let front =
            |marks| crate::github::Front::new(&none, marks, self.first_task, self.mode.flavor);
        let native = self.mode.native.then(|| events.clone());
        if self.mode.html {
            let mut placeholder = |source: &str, info: &crate::FenceInfo| {
                let index = self.first_code + part.codes.len();
                part.codes.push(WebCode {
                    source: source.into(),
                    info: info.clone(),
                    utf16: None,
                });
                format!("<section class=\"mk-codeblock\" data-markit-code=\"{index}\"></section>\n")
            };
            let mut highlighted = crate::html::render_code;
            let code: &mut crate::html::CodeRenderer<'_> = if self.mode.web {
                &mut placeholder
            } else {
                &mut highlighted
            };
            if github {
                let front = front(marks.clone());
                crate::github::render_block(self.prepared, front, events, &mut part.html, code);
            } else {
                let events = events.into_iter();
                crate::html::push_events(self.prepared, events, &mut part.html, code, false);
            }
            crate::stream::place_codes(
                self.source,
                self.range.start,
                &self.source[self.range.clone()],
                &mut part.codes,
            );
        }
        if let Some(events) = native {
            let document = if github {
                crate::github::block_document(self.prepared, front(marks), events)
            } else {
                crate::document::parse_events(self.prepared, events.into_iter())
            };
            part.units = crate::highlight::utf16_len(&document.text);
            part.text = document.text;
            part.spans = document.spans;
            part.blocks = document.blocks;
        }
        part
    }
}
