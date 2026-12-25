//! Reads the Oniguruma syntax that grammars are written in.

use std::sync::Arc;

use crate::{
    set::{class, folded, intern, CharSet},
    Error, Result,
};

/// Groups nested deeper than this are refused, since they are read recursively.
const MAX_DEPTH: usize = 100;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Assert {
    StartText,
    EndText,
    StartLine,
    EndLine,
    Word,
    NotWord,
    /// `\G`: where the search began.
    SearchStart,
}

#[derive(Clone)]
pub(crate) enum Node {
    Empty,
    Char(char),
    Set(Arc<CharSet>),
    Assert(Assert),
    Group(usize, Box<Node>),
    Concat(Vec<Node>),
    Alt(Vec<Node>),
    Repeat {
        body: Box<Node>,
        min: u32,
        /// `None` is unlimited.
        max: Option<u32>,
        greedy: bool,
    },
    Look {
        body: Box<Node>,
        behind: bool,
        negative: bool,
    },
    Atomic(Box<Node>),
    Backref {
        group: usize,
        fold: bool,
    },
}

#[derive(Clone, Copy, Default)]
struct Flags {
    fold: bool,
    multi_line: bool,
    dot_newline: bool,
    spaced: bool,
    lazy: bool,
}

struct Parser<'a> {
    text: &'a str,
    at: usize,
    flags: Flags,
    groups: usize,
}

/// The pattern and its number of groups, counting the whole match.
pub(crate) fn parse(text: &str) -> Result<(Node, usize)> {
    let mut parser = Parser {
        text,
        at: 0,
        flags: Flags::default(),
        groups: 1,
    };
    let node = parser.alternatives(0)?;
    if parser.at < text.len() {
        return Err(parser.error("unmatched closing parenthesis"));
    }
    Ok((node, parser.groups))
}

fn any(newline: bool) -> Node {
    let set = if newline {
        CharSet::from_ranges([('\0', char::MAX)])
    } else {
        CharSet::from_ranges([('\0', '\t'), ('\x0b', char::MAX)])
    };
    Node::Set(intern(set))
}

impl Parser<'_> {
    fn error(&self, reason: &'static str) -> Error {
        Error {
            at: self.at,
            reason,
        }
    }

    fn rest(&self) -> &str {
        &self.text[self.at..]
    }

    fn peek(&self) -> Option<char> {
        self.rest().chars().next()
    }

    fn next(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.at += c.len_utf8();
        Some(c)
    }

    fn eat(&mut self, prefix: &str) -> bool {
        let found = self.rest().starts_with(prefix);
        if found {
            self.at += prefix.len();
        }
        found
    }

    /// Skips `(?#...)` anywhere, and spaces and `#` comments under `x`.
    fn skip_ignored(&mut self) -> Result<()> {
        loop {
            if self.eat("(?#") {
                loop {
                    match self.next() {
                        Some(')') => break,
                        Some('\\') => drop(self.next()),
                        Some(_) => {}
                        None => return Err(self.error("unclosed comment")),
                    }
                }
                continue;
            }
            if !self.flags.spaced {
                return Ok(());
            }
            match self.peek() {
                Some(' ' | '\r' | '\n' | '\t') => self.at += 1,
                Some('#') => match self.rest().find('\n') {
                    Some(end) => self.at += end + 1,
                    None => self.at = self.text.len(),
                },
                _ => return Ok(()),
            }
        }
    }

    fn alternatives(&mut self, depth: usize) -> Result<Node> {
        let first = self.sequence(depth)?;
        let mut all = vec![first];
        while self.eat("|") {
            all.push(self.sequence(depth)?);
        }
        Ok(match all.len() {
            1 => all.remove(0),
            _ => Node::Alt(all),
        })
    }

    /// Stops at `|`, `)` or the end.
    fn sequence(&mut self, depth: usize) -> Result<Node> {
        let mut parts = Vec::new();
        loop {
            self.skip_ignored()?;
            if matches!(self.peek(), None | Some('|' | ')')) {
                break;
            }
            let atom = self.atom(depth)?;
            match self.repeated(atom)? {
                Node::Empty => {}
                node => parts.push(node),
            }
        }
        Ok(match parts.len() {
            0 => Node::Empty,
            1 => parts.remove(0),
            _ => Node::Concat(parts),
        })
    }

    fn number(&mut self) -> Option<u32> {
        let len = self.rest().bytes().take_while(u8::is_ascii_digit).count();
        let value = self.rest()[..len].parse().ok()?;
        self.at += len;
        Some(value)
    }

    /// `{n}`, `{n,}`, `{,m}`, `{n,m}` or `{,}`; anything else leaves `{` a character.
    fn counts(&mut self) -> Result<Option<(u32, Option<u32>)>> {
        let start = self.at;
        self.at += 1;
        self.skip_ignored()?;
        let min = self.number();
        self.skip_ignored()?;
        let counts = if self.eat(",") {
            self.skip_ignored()?;
            let max = self.number();
            self.skip_ignored()?;
            Some((min.unwrap_or(0), max))
        } else {
            min.map(|min| (min, Some(min)))
        };
        if counts.is_some() && self.eat("}") {
            return Ok(counts);
        }
        self.at = start;
        Ok(None)
    }

    fn repeated(&mut self, atom: Node) -> Result<Node> {
        self.skip_ignored()?;
        let (min, max) = match self.peek() {
            Some('?') => (0, Some(1)),
            Some('*') => (0, None),
            Some('+') => (1, None),
            Some('{') => match self.counts()? {
                Some(counts) => {
                    self.at -= 1;
                    counts
                }
                None => return Ok(atom),
            },
            _ => return Ok(atom),
        };
        if matches!(atom, Node::Empty | Node::Assert(_) | Node::Look { .. }) {
            return Err(self.error("nothing to repeat"));
        }
        self.at += 1;
        self.skip_ignored()?;
        let lazy = self.eat("?");
        let node = Node::Repeat {
            body: Box::new(atom),
            min,
            max,
            greedy: lazy == self.flags.lazy,
        };
        Ok(if self.eat("+") {
            Node::Atomic(Box::new(node))
        } else {
            node
        })
    }

    fn atom(&mut self, depth: usize) -> Result<Node> {
        let start = self.at;
        let Some(c) = self.next() else {
            return Ok(Node::Empty);
        };
        Ok(match c {
            '.' => any(self.flags.dot_newline),
            '^' if self.flags.multi_line => Node::Assert(Assert::StartLine),
            '^' => Node::Assert(Assert::StartText),
            '$' if self.flags.multi_line => Node::Assert(Assert::EndLine),
            '$' => Node::Assert(Assert::EndText),
            '(' => return self.group(depth + 1),
            '[' => return self.class(),
            '\\' => return self.escape(),
            '*' | '+' | '?' => {
                self.at = start;
                return Err(self.error("nothing to repeat"));
            }
            c => self.literal(c),
        })
    }

    fn literal(&self, c: char) -> Node {
        if self.flags.fold {
            let set = folded(c);
            let mut ranges = set.ranges();
            if ranges.next() != Some((c, c)) || ranges.next().is_some() {
                drop(ranges);
                return Node::Set(intern(set));
            }
        }
        Node::Char(c)
    }

    fn group(&mut self, depth: usize) -> Result<Node> {
        if depth >= MAX_DEPTH {
            return Err(self.error("groups are nested too deeply"));
        }
        self.skip_ignored()?;
        let look = |behind, negative| {
            move |body| Node::Look {
                body: Box::new(body),
                behind,
                negative,
            }
        };
        if self.eat("?=") {
            return self.group_body(depth).map(look(false, false));
        }
        if self.eat("?!") {
            return self.group_body(depth).map(look(false, true));
        }
        if self.eat("?<=") {
            return self.group_body(depth).map(look(true, false));
        }
        if self.eat("?<!") {
            return self.group_body(depth).map(look(true, true));
        }
        if self.eat("?>") {
            return self
                .group_body(depth)
                .map(|body| Node::Atomic(Box::new(body)));
        }
        if self.eat("?") {
            return self.flags(depth);
        }
        let index = self.groups;
        self.groups += 1;
        Ok(Node::Group(index, Box::new(self.group_body(depth)?)))
    }

    fn group_body(&mut self, depth: usize) -> Result<Node> {
        let body = self.alternatives(depth)?;
        if self.eat(")") {
            Ok(body)
        } else {
            Err(self.error("missing closing parenthesis"))
        }
    }

    /// `(?i)` holds until the `(?...:` group around it ends, not merely to the
    /// end of a plain group, as in the engine the grammars were made for.
    fn flags(&mut self, depth: usize) -> Result<Node> {
        let before = self.flags;
        let mut on = true;
        loop {
            self.skip_ignored()?;
            match self.next() {
                Some('i') => self.flags.fold = on,
                Some('m') => self.flags.multi_line = on,
                Some('s') => self.flags.dot_newline = on,
                Some('x') => self.flags.spaced = on,
                Some('U') => self.flags.lazy = on,
                Some('u') if on => {}
                Some('-') if on => on = false,
                Some(')') => return Ok(Node::Empty),
                Some(':') => {
                    let body = self.group_body(depth)?;
                    self.flags = before;
                    return Ok(body);
                }
                _ => return Err(self.error("unsupported group")),
            }
        }
    }

    /// A character by number, after `\x`, `\u` or `\U`: `digits` of them, or any
    /// number up to eight in braces.
    fn hex(&mut self, digits: usize) -> Result<char> {
        let rest = self.rest().as_bytes();
        let plain = rest
            .get(..digits)
            .is_some_and(|hex| hex.iter().all(u8::is_ascii_hexdigit));
        let (from, len, end) = if plain {
            (0, digits, digits)
        } else if rest.first() == Some(&b'{') {
            let len = rest[1..]
                .iter()
                .take_while(|byte| byte.is_ascii_hexdigit())
                .count();
            if len == 0 || len > 8 || rest.get(len + 1) != Some(&b'}') {
                return Err(self.error("invalid character number"));
            }
            (1, len, len + 2)
        } else {
            return Err(self.error("invalid character number"));
        };
        let c = u32::from_str_radix(&self.rest()[from..from + len], 16)
            .ok()
            .and_then(char::from_u32)
            .ok_or_else(|| self.error("not a character"))?;
        self.at += end;
        Ok(c)
    }

    /// Escapes that stand for one character in and outside classes.
    fn escaped_char(&mut self, c: char) -> Result<char> {
        Ok(match c {
            'a' => '\x07',
            'e' => '\x1b',
            'f' => '\x0c',
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'v' => '\x0b',
            'x' => self.hex(2)?,
            'u' => self.hex(4)?,
            'U' => self.hex(8)?,
            c if c.is_ascii_alphanumeric() => return Err(self.error("unknown escape")),
            c => c,
        })
    }

    /// Escapes that stand for a class, as the `regex` crate writes them.
    fn escaped_class(&mut self, c: char, start: usize) -> Result<Option<&str>> {
        Ok(match c {
            'd' | 'D' | 's' | 'S' | 'w' | 'W' => Some(&self.text[start..self.at]),
            'h' => Some("[0-9A-Fa-f]"),
            'H' => Some("[^0-9A-Fa-f]"),
            'p' | 'P' => {
                if self.next() == Some('{') {
                    match self.rest().find('}') {
                        Some(end) => self.at += end + 1,
                        None => return Err(self.error("unclosed class name")),
                    }
                }
                Some(&self.text[start..self.at])
            }
            _ => None,
        })
    }

    fn escape(&mut self) -> Result<Node> {
        let start = self.at - 1;
        let Some(c) = self.peek() else {
            return Err(self.error("pattern ends in a backslash"));
        };
        if c.is_ascii_digit() {
            let group = self
                .number()
                .ok_or_else(|| self.error("invalid backreference"))?;
            return Ok(Node::Backref {
                group: group as usize,
                fold: self.flags.fold,
            });
        }
        self.at += c.len_utf8();
        let fold = self.flags.fold;
        if let Some(text) = self.escaped_class(c, start)? {
            return class(text, fold)
                .map(Node::Set)
                .ok_or_else(|| self.error("unknown class"));
        }
        Ok(match c {
            'A' => Node::Assert(Assert::StartText),
            'z' => Node::Assert(Assert::EndText),
            // Before any newlines that end the text.
            'Z' => Node::Look {
                body: Box::new(Node::Concat(vec![
                    Node::Repeat {
                        body: Box::new(Node::Char('\n')),
                        min: 0,
                        max: None,
                        greedy: true,
                    },
                    Node::Assert(Assert::EndText),
                ])),
                behind: false,
                negative: false,
            },
            'b' => Node::Assert(Assert::Word),
            'B' => Node::Assert(Assert::NotWord),
            'G' => Node::Assert(Assert::SearchStart),
            'O' => any(true),
            'x' | 'u' | 'U' => {
                let c = self.escaped_char(c)?;
                self.literal(c)
            }
            // Punctuation and control characters have no case; `\é` keeps its own.
            c => Node::Char(self.escaped_char(c)?),
        })
    }

    /// A bracketed class is handed on as text, with the escapes the `regex` crate
    /// does not know spelled out.
    fn class(&mut self) -> Result<Node> {
        let mut text = String::from("[");
        if self.eat("^") {
            text.push('^');
        }
        if self.eat("]") {
            text.push(']');
        }
        let mut depth = 1;
        while depth > 0 {
            let start = self.at;
            let Some(c) = self.next() else {
                return Err(self.error("unclosed class"));
            };
            match c {
                '\\' => {
                    let Some(c) = self.next() else {
                        return Err(self.error("pattern ends in a backslash"));
                    };
                    if let Some(named) = self.escaped_class(c, start)? {
                        text.push_str(named);
                    } else {
                        let c = if c == 'b' {
                            '\x08'
                        } else {
                            self.escaped_char(c)?
                        };
                        text.push_str(&regex_syntax::escape(c.encode_utf8(&mut [0; 4])));
                    }
                }
                c => {
                    depth += i32::from(c == '[') - i32::from(c == ']');
                    text.push(c);
                }
            }
        }
        class(&text, self.flags.fold)
            .map(Node::Set)
            .ok_or_else(|| self.error("invalid class"))
    }
}
