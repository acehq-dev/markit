//! One test, so that nothing else allocates while it counts.

use std::{
    alloc::{GlobalAlloc, Layout, System},
    sync::atomic::{AtomicUsize, Ordering},
};

use fancy_regex::{Regex, RegexBuilder};

struct Counting;
static LIVE: AtomicUsize = AtomicUsize::new(0);

// SAFETY: every call goes to the system allocator unchanged.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        LIVE.fetch_add(layout.size(), Ordering::Relaxed);
        unsafe { System.alloc(layout) }
    }
    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        LIVE.fetch_sub(layout.size(), Ordering::Relaxed);
        unsafe { System.dealloc(pointer, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Counting = Counting;

const MB: usize = 1024 * 1024;

fn grown(work: impl FnOnce()) -> usize {
    let before = LIVE.load(Ordering::Relaxed);
    work();
    LIVE.load(Ordering::Relaxed).saturating_sub(before)
}

#[test]
fn programs_stay_small_shared_and_within_their_budget() {
    let build = |pattern: &str| RegexBuilder::new(pattern).build().unwrap();
    let rule = |index: usize| {
        format!(
            r"(?<![_$\p{{L}}\p{{N}}])word{index}\s+([_$\p{{L}}][_$\p{{L}}\p{{N}}]*)\s*(?=[({{])"
        )
    };
    let mut rules: Vec<Regex> = Vec::new();

    // As many rules as a large grammar has, with the classes that make byte
    // automata large: 85 MB in the published crate.
    let first = grown(|| rules.extend((0..400).map(|index| build(&rule(index)))));
    assert!(first < MB, "400 rules hold {first} bytes");

    // A second grammar with the same rules costs its handles.
    let second = grown(|| rules.extend((0..400).map(|index| build(&rule(index)))));
    assert!(second < MB / 20, "the same rules again hold {second} bytes");

    // Far more programs than the budget holds. The patterns themselves stay.
    let many = grown(|| rules.extend((400..20_000).map(|index| build(&rule(index)))));
    assert!(many < 9 * MB, "20,000 rules hold {many} bytes");

    // The first ones were dropped, and still answer.
    let text = "  word7 name (";
    let found = rules[7].captures_from_pos(text, 0).unwrap().unwrap();
    assert_eq!(found.get(1).unwrap().as_str(), "name");
    assert!(!rules[8].is_match(text).unwrap());
}
