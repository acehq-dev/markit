//! Fast continuation only for unindented, top-level open fences. Markdown
//! containers, normalized CR/NUL input and closing fences use the parser.
use std::sync::Arc;

/// The web block of a fence, which the page fills with its code.
pub(crate) const WEB_SECTION: &str =
    "<section class=\"mk-codeblock\" data-markit-code=\"0\"></section>\n";

pub(crate) struct OpenFence {
    body: usize,
    recheck: usize,
    marker: u8,
    width: usize,
    info: String,
    html: Option<crate::html::CodeHtml>,
    doc: Option<crate::fence_doc::FenceDoc>,
    lexer: crate::highlight::GrowingLex,
    rows: crate::fence::GrowingDiff,
    body_utf16: usize,
    /// Source end of the code last rendered, initially the code the parser
    /// rendered when the fence was found.
    rendered_end: usize,
    /// `rendered_end` in UTF-16 units.
    rendered_utf16: usize,
    /// No fast-path render yet: the last block came from the parser.
    pub(crate) fresh: bool,
}

impl OpenFence {
    pub(crate) fn new(source: &str, start: usize, info: &str) -> Option<Self> {
        // Up to three spaces before the fence are taken off every line.
        if source[..start].ends_with(' ') {
            return None;
        }
        let opening_end = source[start..].find('\n')? + start + 1;
        let opening = &source[start..opening_end - 1];
        let marker = *opening.as_bytes().first()?;
        if !matches!(marker, b'`' | b'~') {
            return None;
        }
        let width = opening.bytes().take_while(|&b| b == marker).count();
        if width < 3 {
            return None;
        }
        let body_utf16 = crate::highlight::utf16_len(&source[..opening_end]);
        let mut fence = Self {
            body: opening_end,
            recheck: opening_end,
            marker,
            width,
            info: info.to_owned(),
            html: None,
            doc: None,
            lexer: Default::default(),
            rows: Default::default(),
            body_utf16,
            rendered_end: opening_end,
            rendered_utf16: body_utf16,
            fresh: true,
        };
        fence.read(source);
        fence.continue_source(source).then_some(fence)
    }

    pub(crate) fn continue_source(&mut self, source: &str) -> bool {
        let suffix = &source[self.recheck..];
        if suffix.contains(['\r', '\0']) || suffix.split('\n').any(|line| self.closes(line)) {
            return false;
        }
        self.recheck = source[self.body..]
            .rfind('\n')
            .map_or(self.body, |at| self.body + at + 1);
        true
    }

    fn closes(&self, line: &str) -> bool {
        let indent = line.bytes().take_while(|&b| b == b' ').count();
        if indent > 3 {
            return false;
        }
        let line = &line[indent..];
        let width = line.bytes().take_while(|&b| b == self.marker).count();
        width >= self.width && line[width..].trim_matches([' ', '\t']).is_empty()
    }

    /// Fence body as pulldown reports it. It only grows while the fence is open.
    fn code<'a>(&self, source: &'a str) -> &'a str {
        let code = &source[self.body..];
        // pulldown omits an unfinished last line of up to three spaces, which
        // may still indent the closing fence.
        let line = code.rfind('\n').map_or(0, |at| at + 1);
        if matches!(&code[line..], "" | " " | "  " | "   ") {
            &code[..line]
        } else {
            code
        }
    }

    /// The fence body now, recorded as rendered.
    fn read<'a>(&mut self, source: &'a str) -> &'a str {
        let code = self.code(source);
        let end = self.body + code.len();
        self.rendered_utf16 += crate::highlight::utf16_len(&source[self.rendered_end..end]);
        self.rendered_end = end;
        code
    }

    pub(crate) fn rendered_end(&self) -> usize {
        self.rendered_end
    }

    /// Native-only update that reports what changed instead of building the
    /// whole document. [`document`](Self::document) rebuilds it on demand.
    pub(crate) fn native_change(&mut self, source: &str) -> crate::fence_doc::FenceChange {
        self.fresh = false;
        let code = self.read(source);
        let info = crate::fence_info(&self.info);
        let runs = self.lexer.runs(code, &info.language);
        self.doc
            .get_or_insert_with(|| crate::fence_doc::FenceDoc::new(&info))
            .change(code, &info, &runs)
    }

    /// Web update for a worker that has the last one: only the colours and
    /// diff rows after those it can keep.
    pub(crate) fn web_change(&mut self, source: &str) -> crate::web_patch::WebFence {
        let code = self.read(source);
        let info = crate::fence_info(&self.info);
        crate::web_patch::WebFence {
            utf16: (self.body_utf16 as u32, self.rendered_utf16 as u32),
            ranges: self.lexer.packed(code, &info.language),
            rows: info.diff.then(|| self.rows.packed(code)),
            info,
        }
    }

    /// The web block of the last [`web_change`](Self::web_change).
    pub(crate) fn web_block(&self, source: &str) -> super::RenderedBlock {
        super::RenderedBlock {
            html: WEB_SECTION.into(),
            document: None,
            codes: vec![super::WebCode {
                source: source[self.body..self.rendered_end].to_owned(),
                info: crate::fence_info(&self.info),
                utf16: Some((self.body_utf16 as u32, self.rendered_utf16 as u32)),
            }],
        }
    }

    /// The native document of the last [`native_change`](Self::native_change).
    pub(crate) fn document(&self, source: &str) -> crate::Document {
        let info = crate::fence_info(&self.info);
        let code = &source[self.body..self.rendered_end];
        match self.doc.as_ref() {
            Some(doc) => doc.current(code, &info),
            None => crate::fence_doc::FenceDoc::new(&info).render(
                code,
                &info,
                &crate::highlight::lex_runs(code, &info.language),
            ),
        }
    }

    pub(crate) fn render(
        &mut self,
        source: &str,
        html_only: bool,
        native_only: bool,
        web: bool,
    ) -> Arc<super::RenderedBlock> {
        self.fresh = false;
        let code_text = self.read(source);
        if web {
            return Arc::new(self.web_block(source));
        }
        let info = crate::fence_info(&self.info);
        let runs = self.lexer.runs(code_text, &info.language);
        let html = if native_only {
            String::new()
        } else {
            self.html
                .get_or_insert_with(|| crate::html::CodeHtml::new(&info))
                .render(code_text, &info, &runs)
        };
        let document = (!html_only).then(|| {
            self.doc
                .get_or_insert_with(|| crate::fence_doc::FenceDoc::new(&info))
                .render(code_text, &info, &runs)
        });
        Arc::new(super::RenderedBlock {
            html,
            document,
            codes: Vec::new(),
        })
    }
}
