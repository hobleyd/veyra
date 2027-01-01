//! What to search a photo library for, to find pictures that go with a song:
//! its title, and the things its lyrics mention that a photo could show.

use std::collections::HashMap;

/// "Paint It Black (Mono Version) - 2002 Remaster" is "Paint It Black".
pub fn title(title: &str) -> Option<String> {
    let mut out = String::new();
    let mut depth = 0;
    for c in title.chars() {
        match c {
            '(' | '[' => depth += 1,
            ')' | ']' if depth > 0 => depth -= 1,
            _ if depth == 0 => out.push(c),
            _ => {}
        }
    }
    // " - 2002 Remaster", with spaces round the dash, so "Rock-a-bye" stays.
    for dash in [" - ", " – ", " — "] {
        if let Some(at) = out.find(dash) {
            out.truncate(at);
        }
    }
    let out = out.split_whitespace().collect::<Vec<_>>().join(" ");
    (out.chars().count() >= 2).then_some(out)
}

/// Up to `most` words from the lyrics that a photo could show, in the order
/// they're first sung. A word sung more often comes before one sung once.
pub fn picturable(lyrics: &[String], most: usize) -> Vec<String> {
    let mut first: Vec<String> = Vec::new();
    let mut times: HashMap<String, usize> = HashMap::new();
    for line in lyrics {
        let line = line.to_lowercase();
        for raw in line.split(|c: char| !(c.is_alphabetic() || c == '\'')) {
            let Some(word) = thing(raw.trim_matches('\'')) else { continue };
            if !times.contains_key(&word) {
                first.push(word.clone());
            }
            *times.entry(word).or_default() += 1;
        }
    }
    // The most sung (ties in the song's order), then shown in the song's order.
    let mut chosen = first.clone();
    chosen.sort_by_key(|w| std::cmp::Reverse(times[w]));
    chosen.truncate(most);
    first.retain(|w| chosen.contains(w));
    first
}

/// The word, or its singular, if it's one a photo could show.
fn thing(word: &str) -> Option<String> {
    let known = |w: &str| THINGS.split_whitespace().any(|t| t == w);
    if word.is_empty() {
        return None;
    }
    if known(word) {
        return Some(word.to_string());
    }
    if let Some(stem) = word.strip_suffix("ies") {
        let w = format!("{stem}y");
        if known(&w) {
            return Some(w);
        }
    }
    for suffix in ["es", "s"] {
        if let Some(w) = word.strip_suffix(suffix) {
            if known(w) {
                return Some(w.to_string());
            }
        }
    }
    None
}

// Things with a look: places, weather, nature, animals, vehicles, objects.
// Feelings and actions ("love", "run") find nothing in particular.
const THINGS: &str = "
    sun sunshine sunset sunrise moon moonlight star sky cloud rain storm thunder lightning snow ice wind fog rainbow
    sea ocean beach sand wave shore island river lake stream waterfall water bay harbour harbor coast
    mountain hill valley cliff desert forest wood woods tree leaf flower rose garden field meadow grass
    city town street road highway bridge tower building house home church chapel castle station
    train car truck bus boat ship plane airplane bicycle bike motorcycle
    dog cat horse bird bee butterfly fish cow sheep
    fire candle light lights lamp window door wall mirror clock bell
    night morning evening summer winter autumn spring christmas
    baby child children girl boy man woman mother father family wedding bride
    guitar piano drum dance party crowd stage
    dress hat shoes coat ring diamond gold silver
    wine beer coffee cake food
    park pool stairs roof room bed kitchen table chair
    smile face eyes hands kiss friends
";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tidies_titles() {
        assert_eq!(title("Paint the Town (Mono Version) - 2002 Remaster").as_deref(), Some("Paint the Town"));
        assert_eq!(title("Blue Road [Live]").as_deref(), Some("Blue Road"));
        assert_eq!(title("Rock-a-bye").as_deref(), Some("Rock-a-bye"));
        assert_eq!(title("(Intro)"), None);
    }

    #[test]
    fn picks_things_a_photo_could_show_in_the_order_sung() {
        let lines: Vec<String> = ["I love the sea at night", "Walking down the streets", "The sea, the sea, under skies of gold", "Nothing but a feeling"]
            .map(String::from)
            .to_vec();
        assert_eq!(picturable(&lines, 4), ["sea", "night", "street", "sky"]);
        assert_eq!(picturable(&lines, 1), ["sea"]);
        assert!(picturable(&["Oh yeah, I know, I know".to_string()], 4).is_empty());
    }
}
