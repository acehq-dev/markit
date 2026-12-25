//! Turns a parsed pattern into a [`Program`].

use std::sync::Arc;

use crate::{
    parse::{Assert, Node},
    set::{intern, CharSet},
    Error, Result,
};

/// Counted repeats are written out. No bundled pattern comes near this.
const MAX_CODE: usize = 100_000;
/// Alternatives that start differently are looked up from this many on.
const MIN_SWITCH: usize = 3;

/// `u32` operands are instruction addresses or table indexes.
#[derive(Clone, Copy, Debug)]
pub(crate) enum Insn {
    Char(char),
    /// `len` bytes of `Program::literals`.
    Literal {
        len: u16,
        at: u32,
    },
    Set(u16),
    /// Is the next (or, `behind`, the last) character in the set?
    Peek {
        set: u16,
        behind: bool,
        negative: bool,
    },
    Assert(Assert),
    /// Goes on, and to the target if that fails.
    Split(u32),
    /// Goes to the target, and on if that fails.
    Prefer(u32),
    Jump(u32),
    Switch(u32),
    /// One character class, repeated.
    Repeat(u32),
    /// Stores the position in a slot.
    Save(u16),
    /// Begins a loop whose body can match nothing: stores the position in `slot`
    /// and marks the round in the next slot as the first.
    Enter(u16),
    /// Ends a round of such a loop. One that moved goes back to `top`. One that
    /// did not leaves the loop if it was the first, and fails otherwise.
    Loop {
        slot: u16,
        top: u32,
    },
    Backref {
        fold: bool,
        group: u32,
    },
    /// Steps back this many characters.
    Back(u32),
    /// Runs the code up to the `End` before the target on its own.
    Look {
        negative: bool,
        end: u32,
    },
    Atomic(u32),
    End,
}

/// Which characters can come next, never leaving out one that can.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct First {
    ascii: [u32; 4],
    wide: bool,
    end: bool,
}

impl First {
    const ANY: First = First {
        ascii: [u32::MAX; 4],
        wide: true,
        end: true,
    };
    const NONE: First = First {
        ascii: [0; 4],
        wide: false,
        end: false,
    };

    fn of(set: &CharSet) -> First {
        First {
            ascii: set.ascii(),
            wide: set.any_wide(),
            end: false,
        }
    }

    fn or(mut self, other: First) -> First {
        for (mine, theirs) in self.ascii.iter_mut().zip(other.ascii) {
            *mine |= theirs;
        }
        self.wide |= other.wide;
        self.end |= other.end;
        self
    }

    fn excludes(&self, set: &CharSet) -> bool {
        let shared = self.ascii.iter().zip(set.ascii()).any(|(a, b)| a & b != 0);
        !(shared || self.wide && set.any_wide())
    }

    #[inline]
    pub(crate) fn admits(&self, text: &[u8], at: usize) -> bool {
        match text.get(at) {
            Some(&byte) if byte < 0x80 => {
                self.ascii[usize::from(byte >> 5)] >> (byte & 31) & 1 != 0
            }
            Some(_) => self.wide,
            None => self.end,
        }
    }
}

pub(crate) struct RepeatOp {
    pub(crate) set: Arc<CharSet>,
    pub(crate) min: u32,
    pub(crate) max: u32,
    pub(crate) greedy: bool,
    /// Nothing after the repeat can start with one of its characters, so only
    /// the longest run can match.
    pub(crate) longest: bool,
    pub(crate) next: First,
}

/// Alternatives chosen by their first character.
pub(crate) struct Switch {
    pub(crate) ascii: [u32; 4],
    /// One for each ASCII character present, in order.
    pub(crate) targets: Box<[u32]>,
    pub(crate) wide: Option<u32>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Anchor {
    Free,
    Text,
    Line,
    Search,
}

pub(crate) struct Program {
    pub(crate) code: Box<[Insn]>,
    pub(crate) literals: Box<[u8]>,
    pub(crate) sets: Box<[Arc<CharSet>]>,
    pub(crate) repeats: Box<[RepeatOp]>,
    pub(crate) switches: Box<[Switch]>,
    pub(crate) groups: usize,
    /// Two for each group, then two for each loop whose body can match nothing.
    pub(crate) slots: usize,
    pub(crate) first: First,
    pub(crate) anchor: Anchor,
    /// The pattern starts with an unlimited run of this class, so a failed start
    /// rules out every later start in the same run.
    pub(crate) lead_run: Option<Arc<CharSet>>,
    /// A failed state cannot succeed later: there are no backreferences.
    pub(crate) memo: bool,
}

impl Program {
    /// Heap bytes, without the shared classes.
    pub(crate) fn bytes(&self) -> usize {
        size_of::<Self>()
            + size_of_val(&*self.code)
            + self.literals.len()
            + size_of_val(&*self.sets)
            + size_of_val(&*self.repeats)
            + self
                .switches
                .iter()
                .map(|switch| size_of::<Switch>() + size_of_val(&*switch.targets))
                .sum::<usize>()
    }
}

pub(crate) fn compile(node: Node, groups: usize) -> Result<Program> {
    let node = simplify(node);
    let mut emitter = Emitter {
        slots: groups * 2,
        groups,
        backrefs: false,
        ..Emitter::default()
    };
    emitter.emit(&node, First::ANY)?;
    emitter.push(Insn::End)?;
    let memo = !emitter.backrefs;
    Ok(Program {
        code: emitter.code.into(),
        literals: emitter.literals.into(),
        sets: emitter.sets.into(),
        repeats: emitter.repeats.into(),
        switches: emitter.switches.into(),
        groups,
        slots: emitter.slots,
        first: first(&node, First::ANY),
        anchor: anchor(&node),
        lead_run: lead_run(&node).filter(|_| memo),
        memo,
    })
}

fn concat(parts: Vec<Node>) -> Node {
    let mut flat = Vec::with_capacity(parts.len());
    for part in parts {
        match part {
            Node::Empty => {}
            Node::Concat(inner) => flat.extend(inner),
            part => flat.push(part),
        }
    }
    match flat.len() {
        0 => Node::Empty,
        1 => flat.remove(0),
        _ => Node::Concat(flat),
    }
}

/// Rewrites alternatives so that one look at the next character picks between
/// them. Matches and their order stay the same.
fn simplify(node: Node) -> Node {
    let inside = |node: Box<Node>| Box::new(simplify(*node));
    match node {
        Node::Concat(parts) => concat(parts.into_iter().map(simplify).collect()),
        Node::Alt(branches) => alternatives(branches.into_iter().map(simplify).collect()),
        Node::Group(index, body) => Node::Group(index, inside(body)),
        Node::Atomic(body) => Node::Atomic(inside(body)),
        Node::Repeat {
            body,
            min,
            max,
            greedy,
        } => Node::Repeat {
            body: inside(body),
            min,
            max,
            greedy,
        },
        Node::Look {
            body,
            behind,
            negative,
        } => Node::Look {
            body: match *body {
                // Each alternative steps back by its own width, so they stay apart.
                Node::Alt(branches) if behind => {
                    Box::new(Node::Alt(branches.into_iter().map(simplify).collect()))
                }
                body => Box::new(simplify(body)),
            },
            behind,
            negative,
        },
        node => node,
    }
}

/// The class of a node that is always one character.
fn single(node: &Node) -> Option<Arc<CharSet>> {
    match node {
        Node::Char(c) => Some(intern(CharSet::from_ranges([(*c, *c)]))),
        Node::Set(set) => Some(set.clone()),
        _ => None,
    }
}

/// The first character of a branch, if it is always there.
fn lead(node: &Node) -> Option<Arc<CharSet>> {
    match node {
        Node::Concat(parts) => single(parts.first()?),
        node => single(node),
    }
}

fn split_lead(node: Node) -> (Node, Node) {
    match node {
        Node::Concat(mut parts) => {
            let head = parts.remove(0);
            (head, concat(parts))
        }
        node => (node, Node::Empty),
    }
}

struct Case {
    set: Arc<CharSet>,
    head: Node,
    tails: Vec<Node>,
}

fn alternatives(branches: Vec<Node>) -> Node {
    let mut flat = Vec::with_capacity(branches.len());
    for branch in branches {
        match branch {
            Node::Alt(inner) => flat.extend(inner),
            branch => flat.push(branch),
        }
    }
    let mut out: Vec<Node> = Vec::new();
    // Neighbours whose first characters are equal or have nothing in common can
    // be sorted by them: at most one group can match, whatever the order.
    let mut cases: Vec<Case> = Vec::new();
    for branch in flat {
        let Some(set) = lead(&branch) else {
            finish_cases(&mut cases, &mut out);
            out.push(branch);
            continue;
        };
        let known = cases.iter().position(|case| Arc::ptr_eq(&case.set, &set));
        if known.is_none() && !cases.iter().all(|case| case.set.disjoint(&set)) {
            finish_cases(&mut cases, &mut out);
        }
        let (head, tail) = split_lead(branch);
        match known {
            Some(at) => cases[at].tails.push(tail),
            None => cases.push(Case {
                set,
                head,
                tails: vec![tail],
            }),
        }
    }
    finish_cases(&mut cases, &mut out);
    match out.len() {
        1 => out.remove(0),
        _ => Node::Alt(out),
    }
}

fn finish_cases(cases: &mut Vec<Case>, out: &mut Vec<Node>) {
    let mut chars: Vec<Arc<CharSet>> = Vec::new();
    let mut rest = Vec::new();
    for mut case in cases.drain(..) {
        // `a` and then `a|ab`: once the empty tail matches, the others only
        // matter when backtracking, so only a lone empty tail is a character.
        if matches!(case.tails[..], [Node::Empty]) {
            chars.push(case.set);
            continue;
        }
        let tail = match case.tails.len() {
            1 => case.tails.remove(0),
            _ => alternatives(case.tails),
        };
        rest.push(concat(vec![case.head, tail]));
    }
    match &chars[..] {
        [] => {}
        [one] => rest.push(Node::Set(one.clone())),
        many => {
            let ranges = many.iter().flat_map(|set| set.ranges());
            rest.push(Node::Set(intern(CharSet::from_ranges(ranges))));
        }
    }
    out.append(&mut rest);
}

/// Characters `node` can start with when `next` follows it.
fn first(node: &Node, next: First) -> First {
    match node {
        Node::Empty | Node::Backref { .. } => match node {
            Node::Empty => next,
            _ => First::ANY,
        },
        Node::Char(c) => First::of(&CharSet::from_ranges([(*c, *c)])),
        Node::Set(set) => First::of(set),
        Node::Assert(Assert::EndText) => First {
            end: true,
            ..First::NONE
        },
        Node::Assert(Assert::EndLine) => First {
            end: true,
            ..First::of(&CharSet::from_ranges([('\n', '\n')]))
        },
        Node::Assert(_) => next,
        Node::Group(_, body) | Node::Atomic(body) => first(body, next),
        Node::Concat(parts) => parts
            .iter()
            .rev()
            .fold(next, |next, part| first(part, next)),
        Node::Alt(branches) => branches
            .iter()
            .fold(First::NONE, |all, branch| all.or(first(branch, next))),
        Node::Repeat { body, min, max, .. } => {
            if *max == Some(0) {
                return next;
            }
            let start = first(body, next);
            if *min == 0 {
                start.or(next)
            } else {
                start
            }
        }
        Node::Look {
            body,
            behind: false,
            negative: false,
        } => first(body, First::ANY),
        Node::Look { .. } => next,
    }
}

fn anchor(node: &Node) -> Anchor {
    match node {
        Node::Assert(Assert::StartText) => Anchor::Text,
        Node::Assert(Assert::StartLine) => Anchor::Line,
        Node::Assert(Assert::SearchStart) => Anchor::Search,
        Node::Group(_, body) | Node::Atomic(body) => anchor(body),
        Node::Concat(parts) => parts.first().map_or(Anchor::Free, anchor),
        Node::Alt(branches) => {
            let mut kinds = branches.iter().map(anchor);
            let kind = kinds.next().unwrap_or(Anchor::Free);
            if kinds.all(|other| other == kind) {
                kind
            } else {
                Anchor::Free
            }
        }
        _ => Anchor::Free,
    }
}

fn lead_run(node: &Node) -> Option<Arc<CharSet>> {
    match node {
        Node::Repeat {
            body, max: None, ..
        } => single(body),
        Node::Group(_, body) => lead_run(body),
        Node::Concat(parts) => lead_run(parts.first()?),
        _ => None,
    }
}

fn nullable(node: &Node) -> bool {
    match node {
        Node::Char(_) | Node::Set(_) => false,
        Node::Empty | Node::Assert(_) | Node::Look { .. } | Node::Backref { .. } => true,
        Node::Group(_, body) | Node::Atomic(body) => nullable(body),
        Node::Concat(parts) => parts.iter().all(nullable),
        Node::Alt(branches) => branches.iter().any(nullable),
        Node::Repeat { body, min, .. } => *min == 0 || nullable(body),
    }
}

/// Characters a node always takes, if that is one number.
fn width(node: &Node) -> Option<u32> {
    match node {
        Node::Char(_) | Node::Set(_) => Some(1),
        Node::Empty | Node::Assert(_) | Node::Look { .. } => Some(0),
        Node::Backref { .. } => None,
        Node::Group(_, body) | Node::Atomic(body) => width(body),
        Node::Concat(parts) => parts
            .iter()
            .try_fold(0u32, |sum, part| sum.checked_add(width(part)?)),
        Node::Alt(branches) => {
            let mut widths = branches.iter().map(width);
            let one = widths.next()??;
            widths.all(|other| other == Some(one)).then_some(one)
        }
        Node::Repeat { body, min, max, .. } => {
            let each = width(body)?;
            if each == 0 {
                return Some(0);
            }
            (*max == Some(*min))
                .then_some(())
                .and_then(|()| each.checked_mul(*min))
        }
    }
}

#[derive(Default)]
struct Emitter {
    code: Vec<Insn>,
    literals: Vec<u8>,
    sets: Vec<Arc<CharSet>>,
    repeats: Vec<RepeatOp>,
    switches: Vec<Switch>,
    slots: usize,
    groups: usize,
    backrefs: bool,
}

fn too_large<E>(_: E) -> Error {
    unsupported("pattern is too large")
}

fn unsupported(reason: &'static str) -> Error {
    Error { at: 0, reason }
}

impl Emitter {
    fn here(&self) -> u32 {
        // `push` keeps the code far below `u32::MAX`.
        self.code.len() as u32
    }

    /// Adds an instruction and returns its address, to be patched later.
    fn push(&mut self, insn: Insn) -> Result<usize> {
        if self.code.len() >= MAX_CODE {
            return Err(too_large(()));
        }
        self.code.push(insn);
        Ok(self.code.len() - 1)
    }

    fn set(&mut self, set: &Arc<CharSet>) -> Result<u16> {
        let known = self.sets.iter().position(|other| Arc::ptr_eq(other, set));
        let at = known.unwrap_or_else(|| {
            self.sets.push(set.clone());
            self.sets.len() - 1
        });
        u16::try_from(at).map_err(too_large)
    }

    fn slot(&mut self) -> Result<u16> {
        self.slots += 1;
        u16::try_from(self.slots - 1).map_err(too_large)
    }

    fn emit(&mut self, node: &Node, next: First) -> Result<()> {
        match node {
            Node::Empty => {}
            Node::Char(c) => drop(self.push(Insn::Char(*c))?),
            Node::Set(set) => {
                let set = self.set(set)?;
                self.push(Insn::Set(set))?;
            }
            Node::Assert(assert) => drop(self.push(Insn::Assert(*assert))?),
            Node::Group(index, body) => {
                let slot = u16::try_from(index * 2).map_err(too_large)?;
                self.push(Insn::Save(slot))?;
                self.emit(body, next)?;
                self.push(Insn::Save(slot + 1))?;
            }
            Node::Concat(parts) => self.concat(parts, next)?,
            Node::Alt(branches) => self.alternatives(branches, next)?,
            Node::Repeat {
                body,
                min,
                max,
                greedy,
            } => self.repeat(body, *min, *max, *greedy, next)?,
            Node::Look {
                body,
                behind,
                negative,
            } => self.look(body, *behind, *negative)?,
            Node::Atomic(body) => {
                let start = self.push(Insn::Atomic(0))?;
                self.emit(body, First::ANY)?;
                self.push(Insn::End)?;
                self.code[start] = Insn::Atomic(self.here());
            }
            Node::Backref { group, fold } => {
                if *group == 0 || *group >= self.groups {
                    return Err(unsupported("backreference to a group that is not there"));
                }
                self.backrefs = true;
                self.push(Insn::Backref {
                    fold: *fold,
                    group: *group as u32,
                })?;
            }
        }
        Ok(())
    }

    fn concat(&mut self, parts: &[Node], next: First) -> Result<()> {
        // What follows each part, worked out from the end.
        let mut after = vec![next; parts.len()];
        for at in (1..parts.len()).rev() {
            after[at - 1] = first(&parts[at], after[at]);
        }
        let mut at = 0;
        while at < parts.len() {
            let chars = parts[at..]
                .iter()
                .take_while(|part| matches!(part, Node::Char(_)))
                .count();
            if chars > 1 {
                let start = self.literals.len();
                for part in &parts[at..at + chars] {
                    if let Node::Char(c) = part {
                        self.literals
                            .extend_from_slice(c.encode_utf8(&mut [0; 4]).as_bytes());
                    }
                }
                self.push(Insn::Literal {
                    len: u16::try_from(self.literals.len() - start).map_err(too_large)?,
                    at: u32::try_from(start).map_err(too_large)?,
                })?;
                at += chars;
            } else {
                self.emit(&parts[at], after[at])?;
                at += 1;
            }
        }
        Ok(())
    }

    fn alternatives(&mut self, branches: &[Node], next: First) -> Result<()> {
        if let Some(leads) = disjoint_leads(branches) {
            return self.switch(branches, &leads, next);
        }
        let mut exits = Vec::new();
        for (at, branch) in branches.iter().enumerate() {
            if at + 1 == branches.len() {
                self.emit(branch, next)?;
                break;
            }
            let split = self.push(Insn::Split(0))?;
            self.emit(branch, next)?;
            exits.push(self.push(Insn::Jump(0))?);
            self.code[split] = Insn::Split(self.here());
        }
        for exit in exits {
            self.code[exit] = Insn::Jump(self.here());
        }
        Ok(())
    }

    fn switch(&mut self, branches: &[Node], leads: &[Arc<CharSet>], next: First) -> Result<()> {
        let start = self.push(Insn::End)?;
        let mut exits = Vec::new();
        let mut starts = Vec::new();
        for branch in branches {
            starts.push(self.here());
            self.emit(branch, next)?;
            exits.push(self.push(Insn::Jump(0))?);
        }
        // Past ASCII there is no table: the few such branches are tried in turn.
        let wide: Vec<u32> = (starts.iter().zip(leads))
            .filter(|(_, set)| set.any_wide())
            .map(|(&at, _)| at)
            .collect();
        let wide_start = match wide[..] {
            [] => None,
            [one] => Some(one),
            [ref most @ .., last] => {
                let at = self.here();
                for &branch in most {
                    self.push(Insn::Prefer(branch))?;
                }
                self.push(Insn::Jump(last))?;
                Some(at)
            }
        };
        let mut ascii = [0u32; 4];
        let mut targets = Vec::new();
        for byte in 0..0x80u8 {
            if let Some(at) = leads.iter().position(|set| set.has_ascii(byte)) {
                ascii[usize::from(byte >> 5)] |= 1 << (byte & 31);
                targets.push(starts[at]);
            }
        }
        self.code[start] = Insn::Switch(u32::try_from(self.switches.len()).map_err(too_large)?);
        self.switches.push(Switch {
            ascii,
            targets: targets.into(),
            wide: wide_start,
        });
        for exit in exits {
            self.code[exit] = Insn::Jump(self.here());
        }
        Ok(())
    }

    fn repeat(
        &mut self,
        body: &Node,
        min: u32,
        max: Option<u32>,
        greedy: bool,
        next: First,
    ) -> Result<()> {
        if let Some(set) = single(body) {
            if (min, max) == (1, Some(1)) {
                return self.emit(body, next);
            }
            let at = u32::try_from(self.repeats.len()).map_err(too_large)?;
            self.repeats.push(RepeatOp {
                longest: next.excludes(&set),
                set,
                min,
                max: max.unwrap_or(u32::MAX),
                greedy,
                next,
            });
            self.push(Insn::Repeat(at))?;
            return Ok(());
        }
        let again = first(body, First::ANY).or(next);
        let choice = |exit| {
            if greedy {
                Insn::Split(exit)
            } else {
                Insn::Prefer(exit)
            }
        };
        // `x+` jumps back into its one copy of `x`.
        let plus = max.is_none() && min > 0;
        for _ in 0..min - u32::from(plus) {
            self.emit(body, again)?;
        }
        if max.is_none() && nullable(body) {
            let skip = if plus {
                None
            } else {
                Some(self.push(choice(0))?)
            };
            let slot = self.slot()?;
            self.slot()?;
            self.push(Insn::Enter(slot))?;
            let inside = self.here() + 2;
            self.push(Insn::Jump(inside))?;
            let top = self.push(choice(0))?;
            self.emit(body, again)?;
            self.push(Insn::Loop {
                slot,
                top: top as u32,
            })?;
            for choose in skip.into_iter().chain([top]) {
                self.code[choose] = choice(self.here());
            }
            return Ok(());
        }
        if plus {
            let top = self.here();
            self.emit(body, again)?;
            self.push(if greedy {
                Insn::Prefer(top)
            } else {
                Insn::Split(top)
            })?;
            return Ok(());
        }
        let Some(max) = max else {
            let top = self.push(choice(0))?;
            self.emit(body, again)?;
            self.push(Insn::Jump(top as u32))?;
            self.code[top] = choice(self.here());
            return Ok(());
        };
        let mut splits = Vec::new();
        for _ in min..max {
            splits.push(self.push(choice(0))?);
            self.emit(body, again)?;
        }
        for split in splits {
            self.code[split] = choice(self.here());
        }
        Ok(())
    }

    fn look(&mut self, body: &Node, behind: bool, negative: bool) -> Result<()> {
        if let Some(set) = single(body) {
            let set = self.set(&set)?;
            self.push(Insn::Peek {
                set,
                behind,
                negative,
            })?;
            return Ok(());
        }
        let start = self.push(Insn::End)?;
        if behind {
            self.behind(body)?;
        } else {
            self.emit(body, First::ANY)?;
        }
        self.push(Insn::End)?;
        self.code[start] = Insn::Look {
            negative,
            end: self.here(),
        };
        Ok(())
    }

    /// Steps back by the width of the body. Alternatives may differ in width.
    fn behind(&mut self, body: &Node) -> Result<()> {
        if let Some(width) = width(body) {
            if width > 0 {
                self.push(Insn::Back(width))?;
            }
            return self.emit(body, First::ANY);
        }
        let Node::Alt(branches) = body else {
            return Err(unsupported("lookbehind has no fixed width"));
        };
        let mut exits = Vec::new();
        for branch in branches {
            let split = self.push(Insn::Split(0))?;
            self.behind(branch)?;
            exits.push(self.push(Insn::Jump(0))?);
            self.code[split] = Insn::Split(self.here());
        }
        // No branch matched: nothing is in the empty class.
        let none = self.set(&intern(CharSet::from_ranges([])))?;
        self.push(Insn::Set(none))?;
        for exit in exits {
            self.code[exit] = Insn::Jump(self.here());
        }
        Ok(())
    }
}

fn disjoint_leads(branches: &[Node]) -> Option<Vec<Arc<CharSet>>> {
    if branches.len() < MIN_SWITCH {
        return None;
    }
    let leads: Vec<_> = branches.iter().map(lead).collect::<Option<_>>()?;
    let disjoint = leads
        .iter()
        .enumerate()
        .all(|(at, set)| leads[..at].iter().all(|other| other.disjoint(set)));
    disjoint.then_some(leads)
}
