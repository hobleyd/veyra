//! The rules for shuffle cycles: play every song of a collection once, in
//! random order, before any song plays again.
//!
//! The database remembers which songs have played in the current cycle; this
//! works out what to play next from that.

use std::collections::HashSet;

/// A shuffled order for the rest of a cycle.
#[derive(Debug, Clone, PartialEq)]
pub struct CycleOrder {
    /// Song ids still to play in this cycle, in the order to play them.
    pub order: Vec<String>,
    /// Whether every song had played, so a new cycle has begun (the caller
    /// clears the played set).
    pub new_cycle: bool,
}

/// A small, seedable random source, so orders can be tested.
pub trait Rng {
    /// A number in `0..n` (n > 0).
    fn below(&mut self, n: usize) -> usize;
}

/// Seeded from the system's randomness.
pub struct SystemRng(u64);

impl SystemRng {
    pub fn new() -> Self {
        let mut b = [0u8; 8];
        let _ = getrandom::fill(&mut b);
        SystemRng(u64::from_le_bytes(b) | 1)
    }
}

impl Default for SystemRng {
    fn default() -> Self {
        Self::new()
    }
}

impl Rng for SystemRng {
    fn below(&mut self, n: usize) -> usize {
        // xorshift64*: plenty for shuffling songs.
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        (self.0.wrapping_mul(0x2545F4914F6CDD1D) % n as u64) as usize
    }
}

fn shuffle<T>(items: &mut [T], rng: &mut impl Rng) {
    for i in (1..items.len()).rev() {
        items.swap(i, rng.below(i + 1));
    }
}

/// The rest of the current cycle of `songs`, shuffled.
///
/// - Songs in `played` are left out, unless every song has played, in which
///   case a new cycle starts with all of them.
/// - `start` (a song the user picked) plays first, played or not.
/// - A new cycle never opens with `last`, the song that just ended the
///   previous one, so nothing plays twice in a row.
pub fn order(
    songs: &[String],
    played: &HashSet<String>,
    last: Option<&str>,
    start: Option<&str>,
    rng: &mut impl Rng,
) -> CycleOrder {
    let mut seen = HashSet::new();
    let unique: Vec<&String> = songs.iter().filter(|s| seen.insert(s.as_str())).collect();
    let mut rest: Vec<String> = unique.iter().filter(|s| !played.contains(s.as_str())).map(|s| s.to_string()).collect();
    let new_cycle = rest.is_empty() && !unique.is_empty();
    if new_cycle {
        rest = unique.iter().map(|s| s.to_string()).collect();
    }
    shuffle(&mut rest, rng);
    if let Some(start) = start.filter(|s| seen.contains(s)) {
        rest.retain(|s| s != start);
        rest.insert(0, start.to_string());
    } else if new_cycle && rest.len() > 1 && last.is_some_and(|l| rest[0] == l) {
        let j = 1 + rng.below(rest.len() - 1);
        rest.swap(0, j);
    }
    CycleOrder { order: rest, new_cycle }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fixed(Vec<usize>);
    impl Rng for Fixed {
        fn below(&mut self, n: usize) -> usize {
            if self.0.is_empty() {
                0
            } else {
                self.0.remove(0) % n
            }
        }
    }

    fn ids(n: usize) -> Vec<String> {
        (0..n).map(|i| format!("s{i}")).collect()
    }

    #[test]
    fn plays_only_what_has_not_played() {
        let played: HashSet<String> = ["s0", "s2"].iter().map(|s| s.to_string()).collect();
        let o = order(&ids(4), &played, None, None, &mut SystemRng::new());
        assert!(!o.new_cycle);
        let mut got = o.order.clone();
        got.sort();
        assert_eq!(got, ["s1", "s3"]);
    }

    #[test]
    fn every_song_once_per_cycle_over_many_cycles() {
        // Simulate playing 7 cycles of 50 songs, marking each as it plays.
        let songs = ids(50);
        let mut played = HashSet::new();
        let mut last: Option<String> = None;
        let mut rng = SystemRng::new();
        let mut history: Vec<String> = Vec::new();
        for _ in 0..7 {
            let o = order(&songs, &played, last.as_deref(), None, &mut rng);
            if o.new_cycle {
                played.clear();
            }
            for s in o.order {
                assert!(played.insert(s.clone()), "{s} repeated within a cycle");
                history.push(s.clone());
                last = Some(s);
            }
        }
        assert_eq!(history.len(), 50 * 7);
        for cycle in history.chunks(50) {
            let unique: HashSet<_> = cycle.iter().collect();
            assert_eq!(unique.len(), 50);
        }
        for pair in history.windows(2) {
            assert_ne!(pair[0], pair[1], "back-to-back repeat at a cycle boundary");
        }
    }

    #[test]
    fn half_played_cycle_resumes_after_a_restart() {
        // The database survives the app quitting; the next order carries on.
        let songs = ids(10);
        let mut rng = SystemRng::new();
        let first = order(&songs, &HashSet::new(), None, None, &mut rng);
        let played: HashSet<String> = first.order[..4].iter().cloned().collect();
        let resumed = order(&songs, &played, first.order.get(3).map(String::as_str), None, &mut rng);
        assert!(!resumed.new_cycle);
        assert_eq!(resumed.order.len(), 6);
        assert!(resumed.order.iter().all(|s| !played.contains(s)));
    }

    #[test]
    fn new_cycle_does_not_open_with_the_last_song() {
        let songs = ids(3);
        let played: HashSet<String> = songs.iter().cloned().collect();
        // An rng that would put s1 first: shuffle swaps leave s1 at 0, then
        // the boundary rule must move it.
        for seed in 0..50 {
            let mut rng = Fixed(vec![seed, seed / 3, seed / 7, seed / 11]);
            let o = order(&songs, &played, Some("s1"), None, &mut rng);
            assert!(o.new_cycle);
            assert_ne!(o.order[0], "s1");
            assert_eq!(o.order.len(), 3);
        }
    }

    #[test]
    fn picked_song_plays_first() {
        let played: HashSet<String> = ["s3"].iter().map(|s| s.to_string()).collect();
        let o = order(&ids(5), &played, None, Some("s3"), &mut SystemRng::new());
        assert_eq!(o.order[0], "s3", "even if it already played this cycle");
        assert_eq!(o.order.len(), 5);
        let o = order(&ids(5), &HashSet::new(), None, Some("nope"), &mut SystemRng::new());
        assert_eq!(o.order.len(), 5, "an unknown start is ignored");
    }

    #[test]
    fn duplicates_and_edge_cases() {
        let dup: Vec<String> = ["a", "b", "a"].iter().map(|s| s.to_string()).collect();
        assert_eq!(order(&dup, &HashSet::new(), None, None, &mut SystemRng::new()).order.len(), 2);
        let empty = order(&[], &HashSet::new(), None, None, &mut SystemRng::new());
        assert!(empty.order.is_empty() && !empty.new_cycle);
        let one = vec!["solo".to_string()];
        let played: HashSet<String> = one.iter().cloned().collect();
        let o = order(&one, &played, Some("solo"), None, &mut SystemRng::new());
        assert_eq!(o.order, ["solo"], "a one-song collection can only repeat itself");
    }

    #[test]
    fn played_songs_no_longer_in_the_collection_are_ignored() {
        let played: HashSet<String> = ["gone", "s0"].iter().map(|s| s.to_string()).collect();
        let o = order(&ids(2), &played, None, None, &mut SystemRng::new());
        assert_eq!(o.order, ["s1"]);
    }
}
