//! A small regex matcher for grammar highlighting in WebAssembly.
//!
//! syntect's portable backend asks a crate named `fancy-regex` to run the
//! patterns of a grammar. The published crate compiles each of them to byte
//! automata. Grammars use Unicode classes such as `\p{L}` in most patterns, and
//! each use unrolls to thousands of states: colouring one TypeScript file keeps
//! about 85 MB. A page has to hold that for as long as it colours code, since
//! WebAssembly memory never shrinks.
//!
//! This crate takes its place in this workspace (`[patch.crates-io]` in the root
//! manifest) with only the interface syntect calls. It is partly derived from that
//! crate, [fancy-regex 0.16.2](https://github.com/fancy-regex/fancy-regex)
//! (MIT, Copyright 2015 The Fancy Regex Authors; see `LICENSE-MIT`): the
//! interface, the reading of patterns and the rules for loops that match nothing
//! follow it. The Unicode and case tables are those of the `regex-syntax` crate,
//! a dependency. What differs is how patterns are kept and run:
//!
//! - a pattern becomes a short program over characters, and classes are range
//!   tables that every pattern shares ([`set`]);
//! - equal patterns share one program, whichever grammar they came from, and
//!   programs nobody used lately are dropped and rebuilt on demand ([`pool`]);
//! - matching backtracks, with a first-character filter in front and a memory of
//!   failed states behind, so a line cannot take exponential time ([`vm`]).
//!
//! Results are those of the published crate in Oniguruma mode: leftmost match,
//! first alternative wins. Named groups, conditionals, `\K` and subroutine calls
//! are not in any bundled grammar and are reported as errors.

use std::{fmt, sync::Arc};

mod compile;
mod parse;
mod pool;
mod set;
mod vm;

use pool::Shared;
use vm::NONE;

/// A pattern that could not be compiled.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Error {
    /// Byte offset in the pattern.
    pub at: usize,
    pub reason: &'static str,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} at byte {}", self.reason, self.at)
    }
}

impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;

/// Builds a [`Regex`].
pub struct RegexBuilder {
    pattern: String,
}

impl RegexBuilder {
    pub fn new(pattern: &str) -> RegexBuilder {
        RegexBuilder {
            pattern: pattern.into(),
        }
    }

    /// Kept for syntect. Patterns are always read as Oniguruma does, so `\<` and
    /// `\>` are the characters `<` and `>`.
    pub fn oniguruma_mode(&mut self, _yes: bool) -> &mut RegexBuilder {
        self
    }

    pub fn build(&self) -> Result<Regex> {
        Ok(Regex {
            shared: pool::share(&self.pattern)?,
        })
    }
}

/// A compiled pattern. Clones and equal patterns share one program.
#[derive(Clone)]
pub struct Regex {
    shared: Arc<Shared>,
}

impl fmt::Debug for Regex {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.shared.pattern())
    }
}

impl Regex {
    pub fn is_match(&self, text: &str) -> Result<bool> {
        Ok(vm::find(&*self.shared.program()?, text, 0).is_some())
    }

    /// The first match at or after `pos`. Lookbehind, `^` and `\b` see the text
    /// before `pos`.
    pub fn captures_from_pos<'t>(&self, text: &'t str, pos: usize) -> Result<Option<Captures<'t>>> {
        Ok(vm::find(&*self.shared.program()?, text, pos).map(|slots| Captures { text, slots }))
    }
}

/// The groups of a match. Group 0 is the whole match.
pub struct Captures<'t> {
    text: &'t str,
    slots: Vec<u32>,
}

impl<'t> Captures<'t> {
    /// How many groups the pattern has, whether or not they took part.
    #[allow(clippy::len_without_is_empty)]
    pub fn len(&self) -> usize {
        self.slots.len() / 2
    }

    pub fn get(&self, group: usize) -> Option<Match<'t>> {
        let start = *self.slots.get(group * 2)?;
        let end = *self.slots.get(group * 2 + 1)?;
        (start != NONE && end != NONE).then_some(Match {
            text: self.text,
            start: start as usize,
            end: end as usize,
        })
    }
}

/// One group of a match.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Match<'t> {
    text: &'t str,
    start: usize,
    end: usize,
}

impl<'t> Match<'t> {
    pub fn start(&self) -> usize {
        self.start
    }

    pub fn end(&self) -> usize {
        self.end
    }

    pub fn as_str(&self) -> &'t str {
        &self.text[self.start..self.end]
    }
}
