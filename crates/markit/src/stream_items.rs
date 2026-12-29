//! Incremental rendering of one open top-level list or table. Its finished
//! items (or rows) are rendered once and kept; each append parses and renders
//! only the last few. The result is the block a full render of the same text
//! gives, checked against one when tracking starts, and anything that could
//! reach back into finished items ends tracking.
use crate::document::{Block, Document, Style};
use crate::fence_doc::{FenceChange, FenceExtension};
use crate::stream_part::{join_blocks, shift, Mode, Part, Run};
use crate::{References, RenderedBlock};
use pulldown_cmark::{Event, Tag, TagEnd};
use std::borrow::Cow;
use std::ops::Range;

/// Smaller blocks are cheap to render whole.
const WORTH_BYTES: usize = 512;
/// The last item is open, and the one before it shows whether the list is
/// loose.
const OPEN_ITEMS: usize = 2;
const TABLE_END: &str = "</tbody></table>\n";

/// A table's opening through its header, drawn once.
struct Head {
    /// The header and delimiter lines, parsed again in front of the rows.
    lines: String,
    html: String,
    text: usize,
    units: usize,
    spans: usize,
}

enum Shape {
    /// The first item's number when the list is ordered.
    List(Option<u64>),
    Table(Head),
}

pub(crate) struct OpenItems {
    /// Where the first open item's line starts.
    checkpoint: usize,
    shape: Shape,
    /// Whether the list wraps its items' text in paragraphs, once known.
    loose: Option<bool>,
    items: usize,
    next_task: usize,
    /// The block's opening (with a table's header) and its finished items.
    kept: Part,
    kept_html_units: usize,
    open: Part,
}

/// How an update changed the block.
pub(crate) struct Step {
    pub changed: bool,
    /// What the host's copy keeps: the items finished before this update.
    units: usize,
    spans: usize,
    html_units: usize,
    codes: usize,
    /// The items finished by this update.
    finished: Part,
}

/// One item or row, with each event's range in the parsed text.
struct Item<'a> {
    /// Where its line starts.
    at: usize,
    events: Vec<(Event<'a>, Range<usize>)>,
}

/// Text that is one list or table and nothing else.
struct Parsed<'a> {
    open: Event<'a>,
    head: Vec<Event<'a>>,
    items: Vec<Item<'a>>,
}

fn read<'a>(
    text: &str,
    prepared: &crate::math::Prepared<'_>,
    parser: impl Iterator<Item = (Event<'a>, Range<usize>)>,
) -> Option<Parsed<'a>> {
    let mut parsed: Option<Parsed<'a>> = None;
    let mut depth = 0usize;
    for (event, range) in parser {
        let range =
            prepared.original_offset(range.start, false)..prepared.original_offset(range.end, true);
        let level = depth;
        match event {
            Event::Start(_) => depth += 1,
            Event::End(_) => depth -= 1,
            _ => {}
        }
        if level == 0 {
            if parsed.is_some() || !matches!(event, Event::Start(Tag::List(_) | Tag::Table(_))) {
                return None;
            }
            parsed = Some(Parsed {
                open: event,
                head: Vec::new(),
                items: Vec::new(),
            });
            continue;
        }
        if depth == 0 {
            continue;
        }
        let parsed = parsed.as_mut()?;
        if level == 1 && matches!(event, Event::Start(Tag::Item | Tag::TableRow)) {
            // Indentation decides which later lines belong to an item.
            let at = text[..range.start].rfind('\n').map_or(0, |at| at + 1);
            if !text[at..range.start].trim().is_empty() {
                return None;
            }
            parsed.items.push(Item {
                at,
                events: Vec::new(),
            });
        }
        match parsed.items.last_mut() {
            Some(item) => item.events.push((event, range)),
            None => parsed.head.push(event),
        }
    }
    parsed
}

/// Whether the items' text is wrapped in paragraphs, if any item shows it.
fn looseness(items: &[Item<'_>]) -> Option<bool> {
    items.iter().find_map(|item| {
        let mut depth = 0usize;
        item.events.iter().find_map(|(event, _)| {
            let level = depth;
            match event {
                Event::Start(_) => depth += 1,
                Event::End(_) => depth -= 1,
                _ => {}
            }
            match event {
                _ if level != 1 => None,
                Event::Start(Tag::Paragraph) => Some(true),
                Event::Start(
                    Tag::BlockQuote(_)
                    | Tag::CodeBlock(_)
                    | Tag::Heading { .. }
                    | Tag::HtmlBlock
                    | Tag::List(_)
                    | Tag::Table(_),
                )
                | Event::End(_)
                | Event::Rule => None,
                _ => Some(false),
            }
        })
    })
}

impl OpenItems {
    /// Start tracking the open block whose first line starts at `start`,
    /// which a full render drew as `whole`. `None` when it is not a list or
    /// table worth tracking.
    pub(crate) fn track(
        source: &str,
        start: usize,
        first_task: usize,
        whole: &RenderedBlock,
        references: &References,
        mode: Mode,
    ) -> Option<Self> {
        let text = &source[start..];
        if text.len() < WORTH_BYTES {
            return None;
        }
        let mut items = Self {
            checkpoint: start,
            shape: Shape::List(None),
            loose: None,
            items: 0,
            next_task: first_task,
            kept: Part::default(),
            kept_html_units: 0,
            open: Part::default(),
        };
        if let Some((head, kept)) = Head::draw(source, start, references, mode) {
            items.checkpoint += head.lines.len();
            items.shape = Shape::Table(head);
            items.kept = kept;
        } else if mode.html {
            items.kept.html = whole.html[..whole.html.find('\n')? + 1].into();
        }
        items.kept_html_units = crate::highlight::utf16_len(&items.kept.html);
        items.step(source, references, mode)?;
        let block = items.block(mode);
        let same = items.items > 0
            && block.html == whole.html
            && block.document == whole.document
            && block.codes.len() == whole.codes.len()
            && (block.codes.iter().zip(&whole.codes))
                .all(|(a, b)| a.source == b.source && a.info == b.info);
        same.then_some(items)
    }

    /// Bytes of `source` that belong to no finished item.
    pub(crate) fn open_bytes(&self, source: &str) -> usize {
        source.len() - self.checkpoint
    }

    /// Read `source`, which has only grown. On `None` nothing changed here
    /// and the block must be rendered whole.
    pub(crate) fn step(
        &mut self,
        source: &str,
        references: &References,
        mode: Mode,
    ) -> Option<Step> {
        let rest = &source[self.checkpoint..];
        if mode.flavor.github_markdown() && rest.contains("[^") {
            return None;
        }
        let (text, lead) = match &self.shape {
            Shape::List(_) => (Cow::Borrowed(rest), 0),
            Shape::Table(head) => (Cow::Owned(head.lines.clone() + rest), head.lines.len()),
        };
        let prepared = crate::math::prepare(&text).with_source_math(mode.source_math);
        let parser = crate::parser_for(&prepared.source, references, mode.flavor);
        if parser.reference_definitions().iter().next().is_some() {
            return None;
        }
        let mut parsed = read(&text, &prepared, parser.into_offset_iter())?;
        if parsed.items.first()?.at != lead {
            return None;
        }
        let starting = self.items == 0;
        let first = match (&self.shape, &parsed.open) {
            (Shape::Table(_), Event::Start(Tag::Table(_))) => None,
            (Shape::List(_), Event::Start(Tag::List(first))) if starting => *first,
            (Shape::List(first), Event::Start(Tag::List(found)))
                if first.is_some() == found.is_some() =>
            {
                *first
            }
            _ => return None,
        };
        let loose = looseness(&parsed.items);
        if !starting && loose.is_some() && loose != self.loose {
            return None;
        }

        // An item is finished once later text cannot change how it reads.
        let decided = prepared.undecided.unwrap_or(usize::MAX);
        let count = parsed.items[..parsed.items.len().saturating_sub(OPEN_ITEMS - 1)]
            .iter()
            .skip(1)
            .take_while(|next| next.at <= decided)
            .count();
        // The open items must show on their own what the whole list does.
        if starting && looseness(&parsed.items[count..]) != loose {
            return None;
        }
        let open_items = parsed.items.split_off(count);
        let split = open_items[0].at;
        let finished_items = std::mem::take(&mut parsed.items);

        let mut marks = crate::github::MarkScanner::new(source, self.next_task);
        let mut draw = |items: Vec<Item<'_>>, before: usize, codes: usize, range: Range<usize>| {
            let in_source = |at: usize| self.checkpoint + at.saturating_sub(lead);
            let mut events = Vec::new();
            match &self.shape {
                Shape::List(_) => {
                    let number = first.map(|first| first.saturating_add(before as u64));
                    events.push(Event::Start(Tag::List(number)));
                }
                Shape::Table(_) => {
                    events.push(parsed.open.clone());
                    events.extend(parsed.head.iter().cloned());
                }
            }
            let first_task = marks.next_index();
            for (event, range) in items.into_iter().flat_map(|item| item.events) {
                marks.event(&event, in_source(range.start)..in_source(range.end));
                events.push(event);
            }
            events.push(Event::End(match &self.shape {
                Shape::List(_) => TagEnd::List(first.is_some()),
                Shape::Table(_) => TagEnd::Table,
            }));
            let run = Run {
                prepared: &prepared,
                mode,
                source,
                range: in_source(range.start)..in_source(range.end),
                first_task,
                first_code: codes,
            };
            let part = self
                .shape
                .unwrap(run.draw(events, marks.take()), before, mode)?;
            Some((part, marks.next_index()))
        };
        let codes = self.kept.codes.len();
        let (finished, next_task) = if count > 0 {
            draw(finished_items, self.items, codes, lead..split)?
        } else {
            (Part::default(), self.next_task)
        };
        let codes = codes + finished.codes.len();
        let (open, _) = draw(open_items, self.items + count, codes, split..text.len())?;

        let step = Step {
            changed: count > 0 || open != self.open,
            units: self.kept.units,
            spans: self.kept.spans.len(),
            html_units: self.kept_html_units,
            codes: self.kept.codes.len(),
            finished: finished.clone(),
        };
        self.checkpoint += split - lead;
        self.items += count;
        self.next_task = next_task;
        self.kept_html_units += crate::highlight::utf16_len(&finished.html);
        self.kept.append(finished);
        self.open = open;
        self.loose = self.loose.or(loose);
        if let Shape::List(slot) = &mut self.shape {
            *slot = first;
        }
        Some(step)
    }

    fn close(&self) -> &'static str {
        match self.shape {
            Shape::List(None) => "</ul>\n",
            Shape::List(Some(_)) => "</ol>\n",
            Shape::Table(_) => TABLE_END,
        }
    }

    /// Native panes of the whole block.
    fn blocks(&self) -> Vec<Block> {
        let end = self.kept.units + self.open.units;
        if matches!(self.shape, Shape::Table(_)) {
            return vec![Block {
                start: 0,
                end,
                kind: "table".into(),
            }];
        }
        let mut blocks = self.kept.blocks.clone();
        join_blocks(&mut blocks, self.open.blocks.clone(), self.kept.units);
        blocks
    }

    /// The whole block as a full render draws it.
    pub(crate) fn block(&self, mode: Mode) -> RenderedBlock {
        let mut part = self.kept.clone();
        part.append(self.open.clone());
        if mode.html {
            part.html.push_str(self.close());
        }
        if let (Shape::Table(_), Some(table)) = (&self.shape, part.spans.first_mut()) {
            table.end = part.units;
        }
        RenderedBlock {
            codes: part.codes,
            html: part.html,
            document: mode.native.then(|| Document {
                version: 2,
                text: part.text,
                spans: part.spans,
                blocks: self.blocks(),
            }),
        }
    }

    /// `step` for a host that holds the native document before it.
    pub(crate) fn native_change(&self, step: Step) -> FenceChange {
        if !step.changed {
            return FenceChange::Unchanged;
        }
        let mut fresh = step.finished;
        fresh.append(self.open.clone());
        shift(&mut fresh.spans, step.units);
        // A table's own span covers every row.
        let head = usize::from(matches!(self.shape, Shape::Table(_)));
        if head == 1 {
            let mut table = self.kept.spans[0].clone();
            table.end = self.kept.units + self.open.units;
            fresh.spans.insert(0, table);
        }
        FenceChange::Extend(FenceExtension {
            keep_text_utf16: step.units,
            head,
            keep_from: head,
            keep_to: step.spans,
            document: Document {
                version: 2,
                text: fresh.text,
                spans: fresh.spans,
                blocks: self.blocks(),
            },
        })
    }

    /// `step` for a host that holds the HTML and code bodies before it.
    pub(crate) fn web_change(&self, step: Step) -> crate::web_patch::WebItems {
        let mut codes = step.finished.codes;
        codes.extend(self.open.codes.iter().cloned());
        crate::web_patch::WebItems {
            keep_utf16: step.html_units,
            html: step.finished.html + &self.open.html + self.close(),
            keep_codes: step.codes,
            codes,
        }
    }
}

impl Head {
    fn draw(
        source: &str,
        start: usize,
        references: &References,
        mode: Mode,
    ) -> Option<(Self, Part)> {
        let text = &source[start..];
        let line = text.find('\n')? + 1;
        let lines = &text[..line + text[line..].find('\n')? + 1];
        // A formula opened in the header reads on into the rows.
        if lines.contains(['$', '\\']) {
            return None;
        }
        let prepared = crate::math::prepare(lines).with_source_math(mode.source_math);
        let parser = crate::parser_for(lines, references, mode.flavor);
        let parsed = read(lines, &prepared, parser.into_offset_iter())?;
        if !matches!(parsed.open, Event::Start(Tag::Table(_))) || !parsed.items.is_empty() {
            return None;
        }
        let mut events = vec![parsed.open];
        events.extend(parsed.head);
        events.push(Event::End(TagEnd::Table));
        let run = Run {
            prepared: &prepared,
            mode,
            source,
            range: start..start + lines.len(),
            first_task: 0,
            first_code: 0,
        };
        let mut kept = run.draw(events, Default::default());
        if mode.html {
            kept.html.truncate(kept.html.strip_suffix(TABLE_END)?.len());
        }
        if mode.native {
            // Rows sort after a header only when it takes up room.
            if kept.units == 0 {
                return None;
            }
            // With rows, the table is the longest span and comes first.
            let table = (kept.spans.iter()).position(|span| span.style == Style::Table)?;
            kept.spans[..=table].rotate_right(1);
        }
        let head = Self {
            lines: lines.into(),
            html: kept.html.clone(),
            text: kept.text.len(),
            units: kept.units,
            spans: kept.spans.len(),
        };
        Some((head, kept))
    }
}

impl Shape {
    /// `part` without the list or table drawn around its items, `before` of
    /// which came earlier. `None` when the next item's spans would not sort
    /// after its own.
    fn unwrap(&self, mut part: Part, before: usize, mode: Mode) -> Option<Part> {
        match self {
            Self::List(_) if mode.html => {
                let end = part.html.len().checked_sub("</ul>\n".len())?;
                part.html = part.html[part.html.find('\n')? + 1..end].into();
            }
            Self::List(_) => {}
            Self::Table(head) => {
                if mode.html {
                    let rows = part.html.strip_prefix(&*head.html)?;
                    part.html = rows.strip_suffix(TABLE_END)?.into();
                }
                if mode.native {
                    part.text.drain(..head.text);
                    part.units -= head.units;
                    part.spans.drain(..head.spans);
                    for span in &mut part.spans {
                        span.start = span.start.checked_sub(head.units)?;
                        span.end -= head.units;
                        if let Style::TableCell { row, .. } = &mut span.style {
                            *row += before;
                        }
                    }
                    part.blocks.clear();
                }
            }
        }
        let sorts = (part.spans.last()).is_none_or(|span| span.start < part.units);
        sorts.then_some(part)
    }
}
