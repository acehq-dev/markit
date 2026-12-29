use crate::{Document, References};
use serde::{Deserialize, Serialize};
use std::{ops::Range, sync::Arc};

/// Code payload for deferred web line rendering. No token objects or HTML rows.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WebCode {
    pub source: String,
    pub info: crate::FenceInfo,
    /// UTF-16 offsets of `source` inside the stream's Markdown, when `source`
    /// is an exact slice. Nested fences that the parser rewrites leave this
    /// empty and the web patch carries the body bytes instead.
    #[serde(skip)]
    pub utf16: Option<(u32, u32)>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RenderedBlock {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub codes: Vec<WebCode>,
    pub html: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub document: Option<Document>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RenderPatch {
    pub replace_from: usize,
    /// Immutable blocks shared with the renderer and any retained patches.
    /// Serialization is identical to an owned block vector.
    pub blocks: Vec<Arc<RenderedBlock>>,
    pub finalized: bool,
    pub source_bytes: usize,
    /// Source bytes reconsidered this update. Excludes repeated parser passes.
    pub parsed_bytes: usize,
}

/// A rule between settled notes and the open text, which an indented first
/// line would otherwise add to the last note.
const NOTES_END: &str = "***\n\n";

/// Append-only renderer with stable top-level blocks. The last block stays open
/// for setext headings, tables, loose lists and incomplete fences. Definitions
/// can change older references, so updates containing them invalidate the prefix.
/// Hosts retain prior blocks and replace only the suffix named by each patch.
#[derive(Default)]
pub struct StreamRenderer {
    source: String,
    open_fence: Option<crate::stream_fence::OpenFence>,
    blocks: Vec<Arc<RenderedBlock>>,
    /// Markdown source of each block, kept only while the block can still be
    /// reopened. Identical source with unchanged references reuses the block.
    block_sources: Vec<Arc<str>>,
    settled: usize,
    settled_count: usize,
    references: References,
    /// Where the last link definition ends in the source.
    definitions_end: usize,
    html_only: bool,
    native_only: bool,
    source_math: bool,
    web: bool,
    /// The last block is an open fence whose document was sent as an MKNP v2
    /// extension and not rebuilt. It is rebuilt before any other update.
    stale_fence: bool,
    flavor: crate::Flavor,
    /// GitHub flavour: the text defines a footnote, so the last block is the
    /// notes.
    footnotes: bool,
    /// GitHub flavour: Markdown of the settled footnote definitions, read
    /// again in front of the open text, and the numbers settled text gave.
    notes: String,
    note_numbers: crate::github::Numbers,
    /// GitHub flavour: task boxes in settled blocks.
    settled_tasks: usize,
    /// GitHub flavour: source byte offset and first task index of each block,
    /// which a reused block must also match.
    block_keys: Vec<(usize, usize)>,
    /// The last block is a long list or table whose finished items are kept.
    open_items: Option<crate::stream_items::OpenItems>,
    /// Its latest items were sent as an extension and the block not rebuilt.
    stale_items: bool,
    /// Source length at which an untracked last block is tried again.
    track_at: usize,
    /// The block whose HTML the web worker still has: the last one sent.
    web_block: Option<usize>,
}

/// How an append may answer instead of rebuilding the last block.
#[derive(Clone, Copy, PartialEq)]
enum Lazy {
    No,
    Native,
    Web,
}

/// Result of an append.
enum Appended {
    Patch(RenderPatch),
    /// Only the block at `index` changed, by `change`.
    Native {
        index: usize,
        change: crate::fence_doc::FenceChange,
        finalized: bool,
        source_bytes: usize,
        parsed_bytes: usize,
    },
    Web(crate::web_patch::WebExtension),
}

impl StreamRenderer {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn new_html() -> Self {
        Self {
            html_only: true,
            ..Self::default()
        }
    }
    pub fn new_web() -> Self {
        Self {
            web: true,
            html_only: true,
            ..Self::default()
        }
    }
    pub fn new_native() -> Self {
        Self {
            native_only: true,
            ..Self::default()
        }
    }
    /// Render in `flavor` from the next update on. Resets the stream when
    /// the flavour changes.
    pub fn with_flavor(mut self, flavor: crate::Flavor) -> Self {
        self.set_flavor(flavor);
        self
    }
    /// See [`with_flavor`](Self::with_flavor).
    pub fn set_flavor(&mut self, flavor: crate::Flavor) {
        if flavor != self.flavor {
            self.flavor = flavor;
            self.reset();
        }
    }
    pub fn flavor(&self) -> crate::Flavor {
        self.flavor
    }
    /// Hand formulas over as TeX in [`Style::Math`](crate::Style::Math), with no
    /// picture, for a host that draws them itself. Every formula comes over,
    /// also one this crate can't draw. HTML output is not affected. Off by
    /// default. Resets the stream when it changes.
    pub fn with_source_math(mut self, on: bool) -> Self {
        if on != self.source_math {
            self.source_math = on;
            self.reset();
        }
        self
    }
    pub fn reset(&mut self) {
        *self = Self {
            html_only: self.html_only,
            web: self.web,
            native_only: self.native_only,
            source_math: self.source_math,
            flavor: self.flavor,
            ..Self::default()
        };
    }
    pub fn source(&self) -> &str {
        &self.source
    }

    pub fn append(&mut self, delta: &str, finalized: bool) -> RenderPatch {
        match self.append_with(delta, finalized, Lazy::No) {
            Appended::Patch(patch) => patch,
            _ => unreachable!("only lazy appends defer a block"),
        }
    }

    /// Append and encode the update as an MKNP version 2 patch. In a native
    /// stream an open fence, list or table sends only its changed suffix, so a
    /// long live one costs time and bytes proportional to each append rather
    /// than to the block. Other streams send whole documents. See
    /// docs/binary-transport.md.
    pub fn append_native_patch(
        &mut self,
        delta: &str,
        finalized: bool,
    ) -> Result<Vec<u8>, crate::BinaryError> {
        let lazy = if self.native_only {
            Lazy::Native
        } else {
            Lazy::No
        };
        match self.append_with(delta, finalized, lazy) {
            Appended::Patch(patch) => crate::binary::encode_native_patch_v2(&patch),
            Appended::Web(_) => unreachable!("only web appends defer HTML"),
            Appended::Native {
                index,
                change,
                finalized,
                source_bytes,
                parsed_bytes,
            } => crate::binary::encode_fence_patch(
                index,
                &change,
                finalized,
                source_bytes,
                parsed_bytes,
            ),
        }
    }

    /// Append and encode the update as an MKWP patch for the web worker. In a
    /// web stream a long open list or table sends only its changed suffix.
    pub fn append_web_patch(&mut self, delta: &str, finalized: bool) -> Vec<u8> {
        let lazy = if self.web { Lazy::Web } else { Lazy::No };
        match self.append_with(delta, finalized, lazy) {
            Appended::Patch(patch) => {
                if !patch.blocks.is_empty() {
                    self.web_block = Some(patch.replace_from + patch.blocks.len() - 1);
                }
                crate::encode_web_patch(&patch)
            }
            Appended::Web(extension) => crate::web_patch::encode_web_extension(&extension),
            Appended::Native { .. } => unreachable!("only native appends defer documents"),
        }
    }

    fn mode(&self) -> crate::stream_part::Mode {
        crate::stream_part::Mode {
            web: self.web,
            html: !self.native_only,
            native: !self.html_only,
            flavor: self.flavor,
            source_math: self.source_math,
        }
    }

    /// Continue the tracked list or table. `None` when there is none, or the
    /// update reaches past its open items and everything must be read again.
    fn append_items(&mut self, finalized: bool, lazy: Lazy) -> Option<Appended> {
        let mut items = self.open_items.take()?;
        let mode = self.mode();
        let index = self.blocks.len() - 1;
        let Some(step) = items.step(&self.source, &self.references, mode) else {
            if std::mem::take(&mut self.stale_items) {
                self.blocks[index] = Arc::new(items.block(mode));
            }
            // The block outgrew the source it was recorded with.
            self.block_sources[index] = Arc::from("\0");
            return None;
        };
        let source_bytes = self.source.len();
        let parsed_bytes = items.open_bytes(&self.source);
        let changed = step.changed;
        let replace_from = if changed { index } else { index + 1 };
        let appended = match lazy {
            Lazy::Native => {
                self.stale_items |= changed;
                Appended::Native {
                    index,
                    change: items.native_change(step),
                    finalized,
                    source_bytes,
                    parsed_bytes,
                }
            }
            Lazy::Web if changed && self.web_block == Some(index) => {
                self.stale_items = true;
                Appended::Web(crate::web_patch::WebExtension {
                    index,
                    change: crate::web_patch::WebChange::Items(items.web_change(step)),
                    finalized,
                    source_bytes,
                    parsed_bytes,
                })
            }
            _ => {
                if changed || self.stale_items {
                    self.stale_items = false;
                    self.blocks[index] = Arc::new(items.block(mode));
                }
                let blocks = self.blocks[replace_from..].to_vec();
                Appended::Patch(RenderPatch {
                    replace_from,
                    blocks,
                    finalized,
                    source_bytes,
                    parsed_bytes,
                })
            }
        };
        self.open_items = Some(items);
        Some(appended)
    }

    /// Track the last block, a list or table at byte `at`, when it is long
    /// enough. One that cannot be tracked is tried again at twice the length.
    fn track_items(&mut self, at: usize, first_task: usize) {
        let start = self.source[..at].rfind('\n').map_or(0, |at| at + 1);
        self.open_items = self.blocks.last().and_then(|whole| {
            crate::stream_items::OpenItems::track(
                &self.source,
                start,
                first_task,
                whole,
                &self.references,
                self.mode(),
            )
        });
        if self.open_items.is_none() {
            self.track_at = start + 2 * (self.source.len() - start);
        }
    }

    /// Rebuild the last block as `fence` last sent it.
    fn materialize_fence(&mut self, fence: &crate::stream_fence::OpenFence) {
        if !std::mem::take(&mut self.stale_fence) {
            return;
        }
        if let Some(last) = self.blocks.last_mut() {
            *last = Arc::new(if self.web {
                fence.web_block(&self.source)
            } else {
                RenderedBlock {
                    codes: Vec::new(),
                    html: String::new(),
                    document: Some(fence.document(&self.source)),
                }
            });
        }
    }

    fn append_with(&mut self, delta: &str, finalized: bool, lazy: Lazy) -> Appended {
        self.source.push_str(delta);
        if let Some(appended) = self.append_items(finalized, lazy) {
            return appended;
        }
        if let Some(mut fence) = self.open_fence.take() {
            let continues = fence.continue_source(&self.source);
            if lazy == Lazy::Native && continues {
                let fresh = fence.fresh;
                let mut change = fence.native_change(&self.source);
                if let crate::fence_doc::FenceChange::Replace(document) = &change {
                    // The parser already sent this fence; skip an identical copy.
                    if fresh
                        && self.blocks.last().and_then(|block| block.document.as_ref())
                            == Some(document)
                    {
                        change = crate::fence_doc::FenceChange::Unchanged;
                    }
                }
                let index = self.blocks.len() - 1;
                self.stale_fence = true;
                self.open_fence = Some(fence);
                return Appended::Native {
                    index,
                    change,
                    finalized,
                    source_bytes: self.source.len(),
                    parsed_bytes: self.source.len() - self.settled,
                };
            }
            let last = self.blocks.len() - 1;
            if lazy == Lazy::Web && continues && !fence.fresh && self.web_block == Some(last) {
                let source_bytes = self.source.len();
                let parsed_bytes = source_bytes - self.settled;
                let before = fence.rendered_end();
                let change = fence.web_change(&self.source);
                let grew = fence.rendered_end() != before;
                self.stale_fence |= grew;
                self.open_fence = Some(fence);
                if !grew {
                    return Appended::Patch(RenderPatch {
                        replace_from: last + 1,
                        blocks: Vec::new(),
                        finalized,
                        source_bytes,
                        parsed_bytes,
                    });
                }
                return Appended::Web(crate::web_patch::WebExtension {
                    index: last,
                    change: crate::web_patch::WebChange::Fence(change),
                    finalized,
                    source_bytes,
                    parsed_bytes,
                });
            }
            self.materialize_fence(&fence);
            if lazy != Lazy::Native && continues {
                let fresh = fence.fresh;
                let before = fence.rendered_end();
                let next = fence.render(&self.source, self.html_only, self.native_only, self.web);
                // A longer fence body always changes the block. Comparing every
                // span would make each append linear in the fence length.
                let grew = !fresh && fence.rendered_end() != before;
                let changed = grew || self.blocks[last] != next;
                let replace_from = if changed { last } else { last + 1 };
                let blocks = if changed {
                    self.blocks[last] = next.clone();
                    vec![next]
                } else {
                    Vec::new()
                };
                self.open_fence = Some(fence);
                return Appended::Patch(RenderPatch {
                    replace_from,
                    blocks,
                    finalized,
                    source_bytes: self.source.len(),
                    parsed_bytes: self.source.len() - self.settled,
                });
            }
        }
        let github = self.flavor.github_markdown();
        if github && self.settled > 0 && crate::github::may_define(&self.source[self.settled..]) {
            // A new footnote can turn settled text into references.
            self.settled = 0;
            self.settled_count = 0;
            self.settled_tasks = 0;
            self.notes.clear();
            self.note_numbers.clear();
        }
        let noted = match self.notes.as_str() {
            "" => String::new(),
            notes => format!("{notes}{NOTES_END}{}", &self.source[self.settled..]),
        };
        let (open_text, mut lead) = match noted.as_str() {
            "" => (&self.source[self.settled..], 0),
            noted => (noted, noted.len() - (self.source.len() - self.settled)),
        };
        let mut prepared = crate::math::prepare(open_text).with_source_math(self.source_math);
        // The parser owns block discovery and definition discovery together.
        // Its fallback only needs older definitions: new ones resolve in-parser.
        let mut previous_references = self.references.clone();
        let mut parser = crate::parser_for(&prepared.source, &previous_references, self.flavor);
        let mut references_changed = false;
        let defines = parser.reference_definitions().iter().next().is_some();
        // A half-written definition can turn back into text.
        if defines || self.definitions_end > self.settled {
            references_changed = true;
            // The whole text defines all its links, so none are carried over.
            if self.settled > 0 || !previous_references.is_empty() {
                drop(parser);
                previous_references.clear();
                prepared = crate::math::prepare(&self.source).with_source_math(self.source_math);
                parser = crate::parser_for(&prepared.source, &previous_references, self.flavor);
            }
            self.settled = 0;
            self.settled_count = 0;
            self.settled_tasks = 0;
            self.notes.clear();
            self.note_numbers.clear();
            lead = 0;
            self.references.clear();
            self.definitions_end = 0;
            for (label, definition) in parser.reference_definitions().iter() {
                let end = prepared.original_offset(definition.span.end, true);
                self.definitions_end = self.definitions_end.max(end);
                self.references
                    .entry(crate::reference_key(label))
                    .or_insert_with(|| {
                        (
                            definition.dest.to_string(),
                            definition.title.as_deref().unwrap_or("").to_owned(),
                        )
                    });
            }
        }
        let tail = &self.source[self.settled..];
        let parsed_bytes = tail.len();
        let mut ranges: Vec<Range<usize>> = Vec::new();
        let mut depth = 0usize;
        let mut start = 0;
        let mut block_events = Vec::new();
        let mut events = Vec::new();
        // GitHub flavour: each event's source range, for task offsets.
        let mut block_spans = Vec::new();
        let mut spans = Vec::new();
        let mut settled_definitions = Vec::new();
        for (event, range) in parser.into_offset_iter() {
            let range = prepared.original_offset(range.start, false)
                ..prepared.original_offset(range.end, true);
            if range.start < lead {
                if range.start < lead - NOTES_END.len() {
                    settled_definitions.push(event);
                }
                continue;
            }
            let range = range.start - lead..range.end - lead;
            if depth > 0
                || matches!(
                    event,
                    pulldown_cmark::Event::Start(_) | pulldown_cmark::Event::Rule
                )
            {
                events.push(event.clone());
                if github {
                    spans.push(range.clone());
                }
            }
            match event {
                pulldown_cmark::Event::Start(_) => {
                    if depth == 0 {
                        start = range.start;
                    }
                    depth += 1;
                }
                pulldown_cmark::Event::End(_) => {
                    depth -= 1;
                    if depth == 0 {
                        ranges.push(start..range.end);
                        block_events.push(std::mem::take(&mut events));
                        block_spans.push(std::mem::take(&mut spans));
                    }
                }
                pulldown_cmark::Event::Rule if depth == 0 => {
                    ranges.push(range);
                    block_events.push(std::mem::take(&mut events));
                    block_spans.push(std::mem::take(&mut spans));
                }
                _ => {}
            }
        }
        let plan = github.then(|| {
            let blocks = std::mem::take(&mut ranges)
                .into_iter()
                .zip(std::mem::take(&mut block_events))
                .zip(block_spans)
                .map(|((range, events), spans)| (range, events, spans))
                .collect();
            let settled = crate::github::stream::Settled {
                base: self.settled,
                first_task: self.settled_tasks,
                numbers: &self.note_numbers,
                definitions: settled_definitions,
            };
            let mut plan = crate::github::stream::plan(&self.source, settled, blocks);
            for group in &mut plan.groups {
                ranges.push(group.range.clone());
                block_events.push(std::mem::take(&mut group.events));
            }
            plan
        });
        if let Some(plan) = &plan {
            self.footnotes =
                !(self.notes.is_empty() && plan.definitions.is_empty()) || plan.nested_definitions;
        }
        if prepared.unclosed.is_none() && !(github && self.footnotes) {
            if let (Some(range), Some(events)) = (ranges.last(), block_events.last()) {
                if let Some(pulldown_cmark::Event::Start(pulldown_cmark::Tag::CodeBlock(
                    pulldown_cmark::CodeBlockKind::Fenced(info),
                ))) = events.first()
                {
                    self.open_fence = crate::stream_fence::OpenFence::new(
                        &self.source,
                        self.settled + range.start,
                        info,
                    );
                }
            }
        }
        let (list, table) = match block_events.last().and_then(|events| events.first()) {
            Some(pulldown_cmark::Event::Start(pulldown_cmark::Tag::List(_))) => (true, false),
            Some(pulldown_cmark::Event::Start(pulldown_cmark::Tag::Table(_))) => (false, true),
            _ => (false, false),
        };
        let mut next: Vec<Arc<RenderedBlock>> = Vec::new();
        let mut next_sources: Vec<Arc<str>> = Vec::new();
        let mut next_keys: Vec<(usize, usize)> = Vec::new();
        for (at, (range, events)) in ranges.iter().zip(block_events).enumerate() {
            let source = &tail[range.clone()];
            let index = self.settled_count + next.len();
            let group = plan.as_ref().map(|plan| &plan.groups[at]);
            let key = (
                self.settled + range.start,
                group.map_or(0, |group| group.first_task),
            );
            // A footnote's number can change with older text.
            let reusable = !references_changed
                && group.is_none_or(|group| !(group.references && self.footnotes))
                && (!github || self.block_keys.get(index) == Some(&key));
            if reusable {
                if let (Some(previous), Some(existing)) =
                    (self.block_sources.get(index), self.blocks.get(index))
                {
                    if previous.as_ref() == source {
                        next.push(existing.clone());
                        next_sources.push(previous.clone());
                        next_keys.push(key);
                        continue;
                    }
                }
            }
            next_sources.push(Arc::from(source));
            next_keys.push(key);
            if let (Some(plan), Some(group)) = (plan.as_ref(), group) {
                let block = crate::github::stream::render(
                    &crate::github::stream::Target {
                        prepared: &prepared,
                        source: &self.source,
                        start: self.settled + range.start,
                        block: source,
                        web: self.web,
                        html: !self.native_only,
                        native: !self.html_only,
                        flavor: self.flavor,
                    },
                    &plan.footnotes,
                    Some((events, group)),
                );
                next.push(Arc::new(block));
                continue;
            }
            let mut html = String::new();
            let mut codes = Vec::new();
            if self.web {
                let block_source = source;
                crate::html::render_html_code(
                    block_source,
                    &mut html,
                    &self.references,
                    &mut |source, info| {
                        let index = codes.len();
                        codes.push(WebCode {
                            source: source.into(),
                            info: info.clone(),
                            utf16: None,
                        });
                        format!("<section class=\"mk-codeblock\" data-markit-code=\"{index}\"></section>\n")
                    },
                );
                place_codes(
                    &self.source,
                    self.settled + range.start,
                    block_source,
                    &mut codes,
                );
            } else if !self.native_only {
                crate::html::render_events(&prepared, events.clone(), &mut html);
            }
            let document = (!self.html_only)
                .then(|| crate::document::parse_events(&prepared, events.into_iter()));
            next.push(Arc::new(RenderedBlock {
                html,
                document,
                codes,
            }));
        }
        if let Some(plan) = plan.as_ref().filter(|plan| !plan.footnotes.is_empty()) {
            let block = crate::github::stream::render(
                &crate::github::stream::Target {
                    prepared: &prepared,
                    source: &self.source,
                    start: self.source.len(),
                    block: "",
                    web: self.web,
                    html: !self.native_only,
                    native: !self.html_only,
                    flavor: self.flavor,
                },
                &plan.footnotes,
                None,
            );
            next.push(Arc::new(block));
            next_sources.push(Arc::from(""));
            next_keys.push((usize::MAX, 0));
        }
        let common = self
            .blocks
            .iter()
            .skip(self.settled_count)
            .zip(&next)
            .take_while(|(old, new)| Arc::ptr_eq(old, new) || old == new)
            .count();
        let replace_from = self.settled_count + common;
        let blocks = next[common..].to_vec();
        self.blocks.truncate(replace_from);
        self.blocks.extend(next.into_iter().skip(common));
        self.block_sources.truncate(replace_from);
        self.block_sources
            .extend(next_sources.into_iter().skip(common));
        if github {
            self.block_keys.truncate(replace_from);
            self.block_keys.extend(next_keys.into_iter().skip(common));
        }
        let settled = self.settled_count.min(self.block_sources.len());
        for source in &mut self.block_sources[..settled] {
            if !source.is_empty() {
                *source = Arc::from("");
            }
        }
        let track = ((list || table)
            && !finalized
            && !self.footnotes
            && self.source.len() >= self.track_at)
            .then(|| {
                let group = plan.as_ref().and_then(|plan| plan.groups.last());
                (
                    self.settled + ranges[ranges.len() - 1].start,
                    group.map_or(0, |group| group.first_task),
                )
            });
        // A partial first line can still join the preceding table/list, and a
        // table with a partial second line the preceding paragraph. Hold two
        // blocks until those lines complete, and one block afterward.
        let lines = if table { 2 } else { 1 };
        let hold = if ranges
            .last()
            .is_some_and(|last| tail[last.start..].matches('\n').nth(lines - 1).is_some())
        {
            1
        } else {
            2
        };
        let available = ranges.len().saturating_sub(hold);
        let stable = ranges[..available]
            .iter()
            .take_while(|range| {
                prepared
                    .unclosed
                    .is_none_or(|unclosed| lead + range.end <= unclosed)
            })
            .count();
        // Notes inside other blocks are not kept, so all text stays open.
        if stable > 0 && !plan.as_ref().is_some_and(|plan| plan.nested_definitions) {
            let end = ranges[stable - 1].end;
            if let Some(plan) = plan.as_ref().filter(|_| self.footnotes) {
                self.note_numbers = plan.numbers_until(end);
                for note in plan.definitions.iter().filter(|note| note.end <= end) {
                    let line = tail[..note.start].rfind('\n').map_or(0, |at| at + 1);
                    self.notes.push_str(&tail[line..note.end]);
                    self.notes.push_str("\n\n");
                }
            }
            self.settled += end;
            self.settled_count += stable;
            if let Some(plan) = &plan {
                self.settled_tasks += plan.groups[..stable]
                    .iter()
                    .map(|group| group.tasks)
                    .sum::<usize>();
            }
        }
        if let Some((at, first_task)) = track {
            self.track_items(at, first_task);
        }
        Appended::Patch(RenderPatch {
            replace_from,
            blocks,
            finalized,
            source_bytes: self.source.len(),
            parsed_bytes,
        })
    }
}

/// Give each web code payload the UTF-16 range of its body in the stream's
/// Markdown when the body is an exact slice of the block at `start`.
pub(crate) fn place_codes(markdown: &str, start: usize, block_source: &str, codes: &mut [WebCode]) {
    if codes.is_empty() {
        return;
    }
    let block_utf16 = crate::highlight::utf16_len(&markdown[..start]);
    for code in codes {
        if code.source.is_empty() {
            continue;
        }
        if let Some(at) = block_source.find(&code.source) {
            if at == 0 || block_source.as_bytes()[at - 1] == b'\n' {
                let start = block_utf16 + crate::highlight::utf16_len(&block_source[..at]);
                let end = start + crate::highlight::utf16_len(&code.source);
                code.utf16 = Some((start as u32, end as u32));
            }
        }
    }
}
