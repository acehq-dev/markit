//! Compiled programs, shared between equal patterns and held to a budget.

use std::{
    collections::{hash_map::RandomState, HashMap},
    hash::BuildHasher,
    ops::Deref,
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc, LazyLock, Mutex, MutexGuard, PoisonError, Weak,
    },
};

use crate::{
    compile::{compile, Program},
    parse::parse,
    Result,
};

/// Heap bytes of programs kept between searches. A program is rebuilt in
/// microseconds, so this only has to hold the languages of the moment.
const BUDGET: usize = 2 * 1024 * 1024;

/// One pattern, however many grammar rules use it.
pub(crate) struct Shared {
    pattern: Box<str>,
    hash: u64,
    /// Empty once the pool has dropped the program.
    program: Mutex<Weak<Held>>,
}

/// A program in the pool. It keeps its pattern known: a rule with a
/// backreference builds its pattern again for each search, and finds it here.
pub(crate) struct Held {
    program: Program,
    used: AtomicU32,
    _pattern: Arc<Shared>,
}

impl Deref for Held {
    type Target = Program;
    fn deref(&self) -> &Program {
        &self.program
    }
}

#[derive(Default)]
struct Pool {
    hasher: RandomState,
    /// Patterns in use, by hash.
    patterns: HashMap<u64, Vec<Weak<Shared>>>,
    programs: Vec<Arc<Held>>,
    bytes: usize,
}

static POOL: LazyLock<Mutex<Pool>> = LazyLock::new(Mutex::default);
/// Counts searches, to tell which programs were not needed lately.
static CLOCK: AtomicU32 = AtomicU32::new(0);

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // Nothing is left half changed when a holder panics.
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The shared form of `pattern`, compiled now so that errors show here.
pub(crate) fn share(pattern: &str) -> Result<Arc<Shared>> {
    let hash = {
        let pool = lock(&POOL);
        let hash = pool.hasher.hash_one(pattern);
        if let Some(found) = pool.find(hash, pattern) {
            return Ok(found);
        }
        hash
    };
    let shared = Arc::new(Shared {
        pattern: pattern.into(),
        hash,
        program: Mutex::default(),
    });
    shared.build()?;
    let mut pool = lock(&POOL);
    if let Some(found) = pool.find(hash, pattern) {
        drop(pool);
        return Ok(found);
    }
    pool.patterns
        .entry(hash)
        .or_default()
        .push(Arc::downgrade(&shared));
    Ok(shared)
}

impl Pool {
    fn find(&self, hash: u64, pattern: &str) -> Option<Arc<Shared>> {
        self.patterns
            .get(&hash)?
            .iter()
            .filter_map(Weak::upgrade)
            .find(|shared| *shared.pattern == *pattern)
    }

    /// Takes the longest unused half out once the budget is spent.
    fn trim(&mut self) -> Vec<Arc<Held>> {
        if self.bytes <= BUDGET {
            return Vec::new();
        }
        let now = CLOCK.load(Ordering::Relaxed);
        self.programs
            .sort_by_key(|held| now.wrapping_sub(held.used.load(Ordering::Relaxed)));
        let mut kept = 0;
        let mut bytes = 0;
        for held in &self.programs {
            bytes += held.bytes();
            if bytes > BUDGET / 2 {
                break;
            }
            kept += 1;
        }
        let dropped = self.programs.split_off(kept);
        self.bytes = self.programs.iter().map(|held| held.bytes()).sum();
        dropped
    }
}

impl Shared {
    pub(crate) fn pattern(&self) -> &str {
        &self.pattern
    }

    /// The program, rebuilt if the pool dropped it.
    pub(crate) fn program(self: &Arc<Shared>) -> Result<Arc<Held>> {
        let held = lock(&self.program).upgrade();
        match held {
            Some(held) => {
                let now = CLOCK.fetch_add(1, Ordering::Relaxed);
                held.used.store(now, Ordering::Relaxed);
                Ok(held)
            }
            None => self.build(),
        }
    }

    fn build(self: &Arc<Shared>) -> Result<Arc<Held>> {
        let (node, groups) = parse(&self.pattern)?;
        let held = Arc::new(Held {
            program: compile(node, groups)?,
            used: AtomicU32::new(CLOCK.fetch_add(1, Ordering::Relaxed)),
            _pattern: self.clone(),
        });
        *lock(&self.program) = Arc::downgrade(&held);
        let dropped = {
            let mut pool = lock(&POOL);
            pool.bytes += held.bytes();
            pool.programs.push(held.clone());
            pool.trim()
        };
        // Dropping a program can drop its pattern, which takes the lock again.
        drop(dropped);
        Ok(held)
    }
}

impl Drop for Shared {
    fn drop(&mut self) {
        let mut pool = lock(&POOL);
        if let Some(same) = pool.patterns.get_mut(&self.hash) {
            same.retain(|shared| shared.strong_count() > 0);
            if same.is_empty() {
                pool.patterns.remove(&self.hash);
            }
        }
    }
}
