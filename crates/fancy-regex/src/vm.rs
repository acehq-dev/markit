//! Runs a [`Program`] over a text by backtracking.

use std::{
    cell::RefCell,
    collections::HashSet,
    hash::{BuildHasherDefault, Hasher},
};

use crate::{
    compile::{Anchor, Insn, Program, RepeatOp},
    parse::Assert,
    set::{folded, is_word},
};

/// A group that took no part.
pub(crate) const NONE: u32 = u32::MAX;

/// Instructions in one attempt before failed states are remembered. Ordinary
/// attempts take tens.
const MEMO_AFTER: u32 = 2_000;
/// Instructions in one search before it gives up and reports no match. Only a
/// backreference or nested lookarounds can get here.
const MAX_STEPS: u32 = 5_000_000;
/// Backtracking frames kept for the next search.
const KEEP_FRAMES: usize = 4096;

/// What to do when the current path fails. The newest frame is tried first.
enum Frame {
    Branch {
        pc: u32,
        pos: u32,
    },
    Slot {
        slot: u16,
        old: u32,
    },
    /// A greedy run that ends at `pos` can give back down to `min`.
    Greedy {
        pc: u32,
        min: u32,
        pos: u32,
    },
    /// A lazy run that ends at `pos` can take `left` more.
    Lazy {
        pc: u32,
        pos: u32,
        left: u32,
    },
}

#[derive(Default)]
struct PairHasher(u64);

impl Hasher for PairHasher {
    fn write(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.write_u64(u64::from(byte));
        }
    }
    fn write_u64(&mut self, value: u64) {
        self.0 = (self.0.rotate_left(5) ^ value).wrapping_mul(0x9e37_79b9_7f4a_7c15);
    }
    fn finish(&self) -> u64 {
        self.0 ^ self.0 >> 32
    }
}

/// Program and text positions already tried in one run.
#[derive(Default)]
struct Tried {
    steps: u32,
    states: HashSet<u64, BuildHasherDefault<PairHasher>>,
}

#[derive(Default)]
struct Scratch {
    frames: Vec<Frame>,
    slots: Vec<u32>,
}

thread_local! {
    static SCRATCH: RefCell<Scratch> = RefCell::default();
}

struct Machine<'a> {
    program: &'a Program,
    text: &'a str,
    bytes: &'a [u8],
    search_start: usize,
    frames: &'a mut Vec<Frame>,
    slots: &'a mut [u32],
    steps: u32,
}

/// The slots of the first match at or after `pos`.
pub(crate) fn find(program: &Program, text: &str, pos: usize) -> Option<Vec<u32>> {
    if text.len() >= NONE as usize || !text.is_char_boundary(pos) {
        return None;
    }
    SCRATCH.with(|scratch| {
        let Scratch { frames, slots } = &mut *scratch.borrow_mut();
        slots.clear();
        slots.resize(program.slots, NONE);
        let found = Machine {
            program,
            text,
            bytes: text.as_bytes(),
            search_start: pos,
            frames,
            slots,
            steps: 0,
        }
        .search(pos);
        frames.clear();
        frames.shrink_to(KEEP_FRAMES);
        let (start, end) = found?;
        let mut groups = slots[..program.groups * 2].to_vec();
        groups[0] = start as u32;
        groups[1] = end as u32;
        Some(groups)
    })
}

/// Bytes of the character that starts with `byte`.
#[inline]
fn char_len(byte: u8) -> usize {
    match byte {
        0..0x80 => 1,
        0x80..0xe0 => 2,
        0xe0..0xf0 => 3,
        _ => 4,
    }
}

impl<'a> Machine<'a> {
    fn search(&mut self, mut start: usize) -> Option<(usize, usize)> {
        let len = self.bytes.len();
        let mut tried = Tried::default();
        loop {
            match self.program.anchor {
                Anchor::Free => {
                    while !self.program.first.admits(self.bytes, start) {
                        start += char_len(*self.bytes.get(start)?);
                    }
                }
                Anchor::Text if start > 0 => return None,
                Anchor::Search if start > self.search_start => return None,
                Anchor::Line if start > 0 => {
                    while self.bytes[start - 1] != b'\n' {
                        start += char_len(*self.bytes.get(start)?);
                    }
                }
                _ => {}
            }
            if let Some(end) = self.run(0, start, &mut tried) {
                return Some((start, end));
            }
            if self.steps >= MAX_STEPS || start >= len {
                return None;
            }
            if let Some(set) = &self.program.lead_run {
                while let Some(next) = step(self.text, self.bytes, start, set) {
                    start = next;
                }
            }
            start += char_len(*self.bytes.get(start)?);
        }
    }

    fn save(&mut self, slot: u16, pos: usize) {
        let old = std::mem::replace(&mut self.slots[usize::from(slot)], pos as u32);
        self.frames.push(Frame::Slot { slot, old });
    }

    /// Drops the choices left since `base`, but not the way back to old groups.
    fn commit(&mut self, base: usize) {
        let mut kept = base;
        for at in base..self.frames.len() {
            if matches!(self.frames[at], Frame::Slot { .. }) {
                self.frames.swap(kept, at);
                kept += 1;
            }
        }
        self.frames.truncate(kept);
    }

    fn undo(&mut self, base: usize) {
        while self.frames.len() > base {
            if let Some(Frame::Slot { slot, old }) = self.frames.pop() {
                self.slots[usize::from(slot)] = old;
            }
        }
    }

    /// Follows the newest choice since `base`.
    fn backtrack(&mut self, base: usize) -> Option<(usize, usize)> {
        while self.frames.len() > base {
            match self.frames.pop()? {
                Frame::Branch { pc, pos } => return Some((pc as usize, pos as usize)),
                Frame::Slot { slot, old } => self.slots[usize::from(slot)] = old,
                Frame::Greedy { pc, min, pos } => {
                    let op = self.repeat(pc as usize);
                    let mut at = pos as usize;
                    while at > min as usize {
                        at -= 1;
                        while !self.text.is_char_boundary(at) {
                            at -= 1;
                        }
                        if op.next.admits(self.bytes, at) {
                            if at > min as usize {
                                self.frames.push(Frame::Greedy {
                                    pc,
                                    min,
                                    pos: at as u32,
                                });
                            }
                            return Some((pc as usize + 1, at));
                        }
                    }
                }
                Frame::Lazy { pc, pos, left } => {
                    let op = self.repeat(pc as usize);
                    let (mut at, mut left) = (pos as usize, left);
                    while left > 0 {
                        let Some(next) = step(self.text, self.bytes, at, &op.set) else {
                            break;
                        };
                        at = next;
                        left -= 1;
                        if op.next.admits(self.bytes, at) {
                            self.frames.push(Frame::Lazy {
                                pc,
                                pos: at as u32,
                                left,
                            });
                            return Some((pc as usize + 1, at));
                        }
                    }
                }
            }
        }
        None
    }

    fn repeat(&self, pc: usize) -> &'a RepeatOp {
        match self.program.code[pc] {
            Insn::Repeat(at) => &self.program.repeats[at as usize],
            _ => unreachable!("run frames point at repeats"),
        }
    }

    /// Runs one class repeat from `pos`. `None` fails.
    fn run_repeat(&mut self, pc: usize, pos: usize) -> Option<usize> {
        let program = self.program;
        let Insn::Repeat(index) = program.code[pc] else {
            return None;
        };
        let op = &program.repeats[index as usize];
        let mut at = pos;
        for _ in 0..op.min {
            at = step(self.text, self.bytes, at, &op.set)?;
        }
        let left = op.max - op.min;
        if !op.greedy {
            if left > 0 {
                self.frames.push(Frame::Lazy {
                    pc: pc as u32,
                    pos: at as u32,
                    left,
                });
            }
            return Some(at);
        }
        let min = at;
        for _ in 0..left {
            match step(self.text, self.bytes, at, &op.set) {
                Some(next) => at = next,
                None => break,
            }
        }
        if at > min && !op.longest {
            self.frames.push(Frame::Greedy {
                pc: pc as u32,
                min: min as u32,
                pos: at as u32,
            });
        }
        Some(at)
    }

    /// Runs from `pc` to its `End` and returns where the match ends. On success
    /// the frames of untaken choices are left for the caller; on failure every
    /// slot is as it was.
    fn run(&mut self, mut pc: usize, mut pos: usize, tried: &mut Tried) -> Option<usize> {
        let base = self.frames.len();
        let program = self.program;
        loop {
            self.steps += 1;
            tried.steps += 1;
            if self.steps >= MAX_STEPS {
                self.undo(base);
                return None;
            }
            let insn = program.code[pc];
            let repeated = tried.steps > MEMO_AFTER
                && program.memo
                && matches!(
                    insn,
                    Insn::Split(_)
                        | Insn::Prefer(_)
                        | Insn::Repeat(_)
                        | Insn::Switch(_)
                        | Insn::Look { .. }
                        | Insn::Atomic(_)
                )
                && !tried.states.insert((pc as u64) << 32 | pos as u64);
            let next = if repeated {
                None
            } else {
                match insn {
                    Insn::End => return Some(pos),
                    Insn::Char(c) if c.is_ascii() => {
                        (self.bytes.get(pos) == Some(&(c as u8))).then_some((pc + 1, pos + 1))
                    }
                    Insn::Char(c) => self
                        .char_at(pos)
                        .filter(|&found| found == c)
                        .map(|c| (pc + 1, pos + c.len_utf8())),
                    Insn::Literal { len, at } => {
                        let (len, at) = (usize::from(len), at as usize);
                        self.bytes[pos..]
                            .starts_with(&program.literals[at..at + len])
                            .then_some((pc + 1, pos + len))
                    }
                    Insn::Set(set) => {
                        step(self.text, self.bytes, pos, &program.sets[usize::from(set)])
                            .map(|pos| (pc + 1, pos))
                    }
                    Insn::Peek {
                        set,
                        behind,
                        negative,
                    } => {
                        let c = if behind {
                            self.char_before(pos)
                        } else {
                            self.char_at(pos)
                        };
                        let set = &program.sets[usize::from(set)];
                        (c.is_some_and(|c| set.contains(c)) != negative).then_some((pc + 1, pos))
                    }
                    Insn::Assert(assert) => self.holds(assert, pos).then_some((pc + 1, pos)),
                    Insn::Split(other) => {
                        self.frames.push(Frame::Branch {
                            pc: other,
                            pos: pos as u32,
                        });
                        Some((pc + 1, pos))
                    }
                    Insn::Prefer(first) => {
                        self.frames.push(Frame::Branch {
                            pc: pc as u32 + 1,
                            pos: pos as u32,
                        });
                        Some((first as usize, pos))
                    }
                    Insn::Jump(to) => Some((to as usize, pos)),
                    Insn::Switch(index) => {
                        let switch = &program.switches[index as usize];
                        match self.bytes.get(pos) {
                            Some(&byte) if byte < 0x80 => {
                                let (word, bit) = (usize::from(byte >> 5), byte & 31);
                                (switch.ascii[word] >> bit & 1 != 0).then(|| {
                                    let before = switch.ascii[..word]
                                        .iter()
                                        .map(|word| word.count_ones())
                                        .sum::<u32>()
                                        + (switch.ascii[word] & ((1 << bit) - 1)).count_ones();
                                    (switch.targets[before as usize] as usize, pos)
                                })
                            }
                            Some(_) => switch.wide.map(|at| (at as usize, pos)),
                            None => None,
                        }
                    }
                    Insn::Repeat(_) => self.run_repeat(pc, pos).map(|pos| (pc + 1, pos)),
                    Insn::Save(slot) => {
                        self.save(slot, pos);
                        Some((pc + 1, pos))
                    }
                    Insn::Enter(slot) => {
                        self.save(slot, pos);
                        self.save(slot + 1, 0);
                        Some((pc + 1, pos))
                    }
                    Insn::Loop { slot, top } => {
                        if self.slots[usize::from(slot)] != pos as u32 {
                            self.save(slot, pos);
                            self.save(slot + 1, 1);
                            Some((top as usize, pos))
                        } else {
                            let first = self.slots[usize::from(slot) + 1] == 0;
                            first.then_some((pc + 1, pos))
                        }
                    }
                    Insn::Backref { fold, group } => self
                        .backref(group as usize, fold, pos)
                        .map(|pos| (pc + 1, pos)),
                    Insn::Back(count) => {
                        let mut at = Some(pos);
                        for _ in 0..count {
                            at = at.and_then(|at| Some(at - self.char_before(at)?.len_utf8()));
                        }
                        at.map(|at| (pc + 1, at))
                    }
                    Insn::Look { negative, end } => {
                        let inner = self.frames.len();
                        let found = self.run(pc + 1, pos, &mut Tried::default()).is_some();
                        if negative {
                            self.undo(inner);
                        } else {
                            self.commit(inner);
                        }
                        (found != negative).then_some((end as usize, pos))
                    }
                    Insn::Atomic(end) => {
                        let inner = self.frames.len();
                        let found = self.run(pc + 1, pos, &mut Tried::default());
                        self.commit(inner);
                        found.map(|pos| (end as usize, pos))
                    }
                }
            };
            (pc, pos) = match next {
                Some(next) => next,
                None => self.backtrack(base)?,
            };
        }
    }

    fn char_at(&self, pos: usize) -> Option<char> {
        match *self.bytes.get(pos)? {
            byte if byte < 0x80 => Some(char::from(byte)),
            _ => self.text[pos..].chars().next(),
        }
    }

    fn char_before(&self, pos: usize) -> Option<char> {
        match *self.bytes.get(pos.checked_sub(1)?)? {
            byte if byte < 0x80 => Some(char::from(byte)),
            _ => self.text[..pos].chars().next_back(),
        }
    }

    fn holds(&self, assert: Assert, pos: usize) -> bool {
        let at_word_edge =
            || self.char_before(pos).is_some_and(is_word) != self.char_at(pos).is_some_and(is_word);
        match assert {
            Assert::StartText => pos == 0,
            Assert::EndText => pos == self.bytes.len(),
            Assert::StartLine => pos == 0 || self.bytes[pos - 1] == b'\n',
            Assert::EndLine => self.bytes.get(pos).is_none_or(|&byte| byte == b'\n'),
            Assert::Word => at_word_edge(),
            Assert::NotWord => !at_word_edge(),
            Assert::SearchStart => pos == self.search_start,
        }
    }

    /// The end of a repeat of what `group` holds.
    fn backref(&self, group: usize, fold: bool, pos: usize) -> Option<usize> {
        let (start, end) = (self.slots[group * 2], self.slots[group * 2 + 1]);
        // A group that is being repeated can have its new start and its old end.
        if start == NONE || end == NONE || start > end {
            return None;
        }
        let held = &self.text[start as usize..end as usize];
        let end = pos + held.len();
        let found = self.text.get(pos..end)?;
        let same = found == held
            || fold
                && found.chars().count() == held.chars().count()
                && found
                    .chars()
                    .zip(held.chars())
                    .all(|(a, b)| a == b || folded(a).contains(b));
        same.then_some(end)
    }
}

/// The position after the character at `pos`, if `set` has it.
#[inline]
fn step(text: &str, bytes: &[u8], pos: usize, set: &crate::set::CharSet) -> Option<usize> {
    let byte = *bytes.get(pos)?;
    if byte < 0x80 {
        return set.has_ascii(byte).then_some(pos + 1);
    }
    let c = text[pos..].chars().next()?;
    set.has_wide(u32::from(c)).then_some(pos + c.len_utf8())
}
