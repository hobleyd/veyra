//! Smart lists: "80s", "Rock", "Rock from the 70s", "Recently added". A rule
//! is turned into songs on the server each time the phone syncs, so new music
//! that matches turns up by itself.
//!
//! A rule that matches more songs than its limit takes a sample. The sample
//! is chosen by hashing each id, not at random, so the same songs stay in it
//! from one sync to the next (and aren't downloaded again); new music only
//! displaces the songs it hashes ahead of.

use crate::error::{Error, Result};
use crate::model::Song;
use crate::subsonic::{AlbumListQuery, AlbumListType, Client, PAGE};
use serde::{Deserialize, Serialize};

/// No smart list reads more pages than this from one list (100k songs or
/// albums), however big the library.
const MAX_PAGES: u32 = 200;

fn default_limit() -> u32 {
    500
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SmartRule {
    /// Songs tagged with any of these genres (exact, as the server lists them).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub genres: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_year: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to_year: Option<i64>,
    /// One of the server's album lists (newest, frequent, recent, starred,
    /// highest, random), taken in its own order.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub list: Option<AlbumListType>,
    /// Most songs it will hold.
    #[serde(default = "default_limit")]
    pub limit: u32,
}

impl Default for SmartRule {
    fn default() -> Self {
        SmartRule { genres: Vec::new(), from_year: None, to_year: None, list: None, limit: default_limit() }
    }
}

impl SmartRule {
    fn years(&self) -> Option<(i64, i64)> {
        match (self.from_year, self.to_year) {
            (None, None) => None,
            (f, t) => {
                let (a, b) = (f.unwrap_or(0), t.unwrap_or(9999));
                Some((a.min(b), a.max(b)))
            }
        }
    }

    fn year_ok(&self, year: Option<i64>) -> bool {
        match (self.years(), year) {
            (None, _) => true,
            (Some((a, b)), Some(y)) => (a..=b).contains(&y),
            (Some(_), None) => false,
        }
    }

    fn genre_ok(&self, genre: Option<&str>) -> bool {
        self.genres.is_empty() || genre.is_some_and(|g| self.genres.iter().any(|want| genre_has(g, want)))
    }

    /// A short description such as "Rock, Pop · 1980–1989 · up to 500 songs".
    pub fn describe(&self) -> String {
        let mut parts = Vec::new();
        if let Some(l) = self.list {
            parts.push(
                match l {
                    AlbumListType::Newest => "Recently added",
                    AlbumListType::Frequent => "Most played",
                    AlbumListType::Recent => "Recently played",
                    AlbumListType::Starred => "Starred",
                    AlbumListType::Highest => "Top rated",
                    AlbumListType::Random => "Random",
                    _ => "Albums",
                }
                .to_string(),
            );
        }
        if !self.genres.is_empty() {
            parts.push(self.genres.join(", "));
        }
        if let Some((a, b)) = self.years() {
            parts.push(if a == b {
                a.to_string()
            } else if b == 9999 {
                format!("{a} onwards")
            } else if a == 0 {
                format!("up to {b}")
            } else {
                format!("{a}–{b}")
            });
        }
        parts.push(format!("up to {} songs", self.limit));
        parts.join(" · ")
    }
}

/// Whether a genre tag includes `want`. Tags often hold several genres
/// ("Classic Rock; Rock; Pop", "Rock/Pop"), and AirSonic lists each such tag
/// as a genre of its own, so "Rock" has to match inside them too.
pub fn genre_has(tag: &str, want: &str) -> bool {
    let want = want.trim();
    tag.trim().eq_ignore_ascii_case(want)
        || tag.split([';', '/', ',', '|']).any(|part| part.trim().eq_ignore_ascii_case(want))
}

/// An album's songs, or none if it has gone from the server since it was
/// listed, so one vanished album doesn't empty (and delete) a whole list.
fn album_songs(client: &Client, id: &str) -> Result<Vec<Song>> {
    match client.album(id) {
        Ok(a) => Ok(a.children),
        Err(e) if e.code == Some(70) => Ok(Vec::new()),
        Err(e) => Err(e),
    }
}

/// FNV-1a, so the sample is the same on every phone and every version.
fn rank(id: &str) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in id.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

fn sort_for_listing(songs: &mut [Song]) {
    songs.sort_by(|a, b| {
        let key = |s: &Song| {
            (
                s.artist.clone().unwrap_or_default().to_lowercase(),
                s.year.unwrap_or(0),
                s.album.clone().unwrap_or_default().to_lowercase(),
                s.disc_number.unwrap_or(1),
                s.track.unwrap_or(0),
            )
        };
        key(a).cmp(&key(b))
    });
}

/// Looks the rule up on the server and returns its songs.
pub fn resolve(client: &Client, rule: &SmartRule) -> Result<Vec<Song>> {
    let limit = rule.limit.max(1) as usize;

    if rule.list == Some(AlbumListType::Starred) {
        // Starred songs on their own, then the songs of starred albums.
        let (songs, albums) = client.starred()?;
        let mut seen = std::collections::HashSet::new();
        let mut out: Vec<Song> = Vec::new();
        let keep = |s: &Song| rule.year_ok(s.year) && rule.genre_ok(s.genre.as_deref());
        for s in songs.into_iter().filter(|s| keep(s)) {
            if seen.insert(s.id.clone()) {
                out.push(s);
            }
        }
        for a in albums {
            if out.len() >= limit {
                break;
            }
            for s in album_songs(client, &a.id)?.into_iter().filter(|s| keep(s)) {
                if seen.insert(s.id.clone()) {
                    out.push(s);
                }
            }
        }
        out.truncate(limit);
        return Ok(out);
    }

    if let Some(list) = rule.list {
        // The list's own order matters ("Recently added" newest first), so
        // walk it and stop at the limit.
        let mut out = Vec::new();
        let mut seen = std::collections::HashSet::new();
        'pages: for page in 0..MAX_PAGES {
            let albums = client.album_list(&AlbumListQuery {
                list: Some(list),
                size: PAGE.min(100),
                offset: page * PAGE.min(100),
                ..Default::default()
            })?;
            if albums.is_empty() {
                break;
            }
            let last = albums.len() < PAGE.min(100) as usize;
            for a in albums {
                if !rule.year_ok(a.year) && a.year.is_some() {
                    continue;
                }
                for s in album_songs(client, &a.id)? {
                    if rule.year_ok(s.year.or(a.year)) && rule.genre_ok(s.genre.as_deref().or(a.genre.as_deref()))
                        && seen.insert(s.id.clone())
                    {
                        out.push(s);
                        if out.len() >= limit {
                            break 'pages;
                        }
                    }
                }
            }
            // "random" never runs out; one page is plenty.
            if last || list == AlbumListType::Random {
                break;
            }
        }
        return Ok(out);
    }

    if !rule.genres.is_empty() {
        // Every server genre that includes a wanted one: "Rock" also reads
        // the songs tagged "Classic Rock; Rock; Pop" and "Rock/Pop".
        let server: Vec<String> = client.genres().map(|g| g.into_iter().map(|g| g.value).collect()).unwrap_or_default();
        let mut tags: Vec<String> = Vec::new();
        for want in &rule.genres {
            if !tags.iter().any(|t| t.eq_ignore_ascii_case(want)) {
                tags.push(want.clone());
            }
            for tag in &server {
                if genre_has(tag, want) && !tags.iter().any(|t| t.eq_ignore_ascii_case(tag)) {
                    tags.push(tag.clone());
                }
            }
        }
        let mut all = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for genre in &tags {
            for page in 0..MAX_PAGES {
                let songs = client.songs_by_genre(genre, PAGE, page * PAGE)?;
                let n = songs.len();
                all.extend(songs.into_iter().filter(|s| rule.year_ok(s.year) && seen.insert(s.id.clone())));
                if n < PAGE as usize {
                    break;
                }
            }
        }
        all.sort_by_key(|s| rank(&s.id));
        all.truncate(limit);
        sort_for_listing(&mut all);
        return Ok(all);
    }

    if let Some((from, to)) = rule.years() {
        let mut albums = Vec::new();
        for page in 0..MAX_PAGES {
            let batch = client.album_list(&AlbumListQuery {
                list: Some(AlbumListType::ByYear),
                size: PAGE,
                offset: page * PAGE,
                from_year: Some(from),
                to_year: Some(to),
                genre: None,
            })?;
            let n = batch.len();
            albums.extend(batch);
            if n < PAGE as usize {
                break;
            }
        }
        albums.sort_by_key(|a| rank(&a.id));
        albums.dedup_by(|a, b| a.id == b.id);
        let mut out = Vec::new();
        for a in albums {
            if out.len() >= limit {
                break;
            }
            let songs = album_songs(client, &a.id)?;
            out.extend(songs.into_iter().filter(|s| rule.year_ok(s.year.or(a.year))));
        }
        out.truncate(limit);
        sort_for_listing(&mut out);
        return Ok(out);
    }

    Err(Error::new("A smart list needs a genre, a range of years or a list to draw from."))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::subsonic::Credentials;
    use crate::testing::{ok, FakeServer};
    use std::sync::Arc;

    fn client(s: &Arc<FakeServer>) -> Client {
        Client::with_salt(
            Credentials { url: "https://m.example".into(), username: "u".into(), password: "p".into() },
            s.clone(),
            "salt".into(),
        )
    }

    fn songs_json(ids: std::ops::Range<u32>, year: i64, genre: &str) -> String {
        ids.map(|i| format!(r#"{{"id":"s{i}","title":"T{i}","year":{year},"genre":"{genre}","artist":"A","album":"B"}}"#))
            .collect::<Vec<_>>()
            .join(",")
    }

    #[test]
    fn decade_samples_albums_stably_and_respects_limit() {
        let s = FakeServer::new();
        let albums: Vec<String> = (0..30).map(|i| format!(r#"{{"id":"al{i}","name":"Album {i}","year":1984}}"#)).collect();
        s.reply_when(
            "getAlbumList2",
            &["type=byYear", "fromYear=1980", "toYear=1989"],
            &ok(&format!(r#""albumList2":{{"album":[{}]}}"#, albums.join(","))),
        );
        for i in 0..30 {
            s.reply_when(
                "getAlbum",
                &[&format!("id=al{i}")],
                &ok(&format!(
                    r#""album":{{"id":"al{i}","name":"Album {i}","year":1984,"song":[{}]}}"#,
                    songs_json(i * 10..i * 10 + 10, 1984, "Rock")
                )),
            );
        }
        let rule = SmartRule { from_year: Some(1980), to_year: Some(1989), limit: 25, ..Default::default() };
        let first = resolve(&client(&s), &rule).unwrap();
        assert_eq!(first.len(), 25);
        // Only as many albums as needed are opened.
        assert_eq!(s.count("getAlbum"), 3);
        let again = resolve(&client(&s), &rule).unwrap();
        assert_eq!(first, again);
    }

    #[test]
    fn genres_union_filter_years_and_page() {
        let s = FakeServer::new();
        s.reply_when(
            "getSongsByGenre",
            &["genre=Rock", "offset=0"],
            &ok(&format!(r#""songsByGenre":{{"song":[{}]}}"#, songs_json(0..500, 1975, "Rock"))),
        );
        s.reply_when(
            "getSongsByGenre",
            &["genre=Rock", "offset=500"],
            &ok(&format!(r#""songsByGenre":{{"song":[{}]}}"#, songs_json(500..510, 1985, "Rock"))),
        );
        s.reply_when(
            "getSongsByGenre",
            &["genre=Hard%20Rock", "offset=0"],
            &ok(&format!(r#""songsByGenre":{{"song":[{},{}]}}"#, songs_json(1000..1003, 1982, "Hard Rock"), songs_json(505..506, 1985, "Rock"))),
        );
        let rule = SmartRule {
            genres: vec!["Rock".into(), "Hard Rock".into()],
            from_year: Some(1980),
            to_year: Some(1989),
            limit: 100,
            ..Default::default()
        };
        let got = resolve(&client(&s), &rule).unwrap();
        // 10 from the second Rock page + 3 Hard Rock; s505 only once.
        assert_eq!(got.len(), 13);
        assert_eq!(s.count("getSongsByGenre"), 3);
    }

    #[test]
    fn genre_matches_inside_combined_tags() {
        assert!(genre_has("Classic Rock; Rock; Pop", "rock"));
        assert!(genre_has("Rock/Pop", "Pop"));
        assert!(!genre_has("Punk Rock", "Rock"));
        assert!(!genre_has("Alternative Rock", "Rock"));

        let s = FakeServer::new();
        s.reply("getGenres", &ok(r#""genres":{"genre":[{"value":"Rock"},{"value":"Classic Rock; Rock; Pop"},{"value":"Punk Rock"}]}"#));
        s.reply_when("getSongsByGenre", &["genre=Rock"], &ok(&format!(r#""songsByGenre":{{"song":[{}]}}"#, songs_json(0..2, 1980, "Rock"))));
        s.reply_when(
            "getSongsByGenre",
            &["genre=Classic%20Rock%3B%20Rock%3B%20Pop"],
            &ok(&format!(r#""songsByGenre":{{"song":[{}]}}"#, songs_json(10..13, 1975, "Classic Rock; Rock; Pop"))),
        );
        let rule = SmartRule { genres: vec!["Rock".into()], ..Default::default() };
        assert_eq!(resolve(&client(&s), &rule).unwrap().len(), 5);
        assert_eq!(s.count("getSongsByGenre"), 2); // not "Punk Rock"
    }

    #[test]
    fn newest_keeps_list_order() {
        let s = FakeServer::new();
        s.reply_when(
            "getAlbumList2",
            &["type=newest", "offset=0"],
            &ok(r#""albumList2":{"album":[{"id":"n2","name":"Newer"},{"id":"n1","name":"New"}]}"#),
        );
        s.reply_when("getAlbum", &["id=n2"], &ok(&format!(r#""album":{{"id":"n2","song":[{}]}}"#, songs_json(0..2, 2026, "Pop"))));
        s.reply_when("getAlbum", &["id=n1"], &ok(&format!(r#""album":{{"id":"n1","song":[{}]}}"#, songs_json(2..4, 2026, "Pop"))));
        let rule = SmartRule { list: Some(AlbumListType::Newest), limit: 3, ..Default::default() };
        let got: Vec<String> = resolve(&client(&s), &rule).unwrap().into_iter().map(|s| s.id).collect();
        assert_eq!(got, ["s0", "s1", "s2"]);
    }

    #[test]
    fn vanished_album_is_skipped_not_fatal() {
        let s = FakeServer::new();
        s.reply_when(
            "getAlbumList2",
            &["type=byYear"],
            &ok(r#""albumList2":{"album":[{"id":"gone","name":"Gone","year":1985},{"id":"here","name":"Here","year":1985}]}"#),
        );
        s.reply_when("getAlbum", &["id=gone"], r#"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"not found"}}}"#);
        s.reply_when("getAlbum", &["id=here"], &ok(&format!(r#""album":{{"id":"here","song":[{}]}}"#, songs_json(0..2, 1985, "Pop"))));
        let rule = SmartRule { from_year: Some(1980), to_year: Some(1989), ..Default::default() };
        assert_eq!(resolve(&client(&s), &rule).unwrap().len(), 2);
    }

    #[test]
    fn starred_takes_songs_and_albums() {
        let s = FakeServer::new();
        s.reply(
            "getStarred2",
            &ok(&format!(r#""starred2":{{"song":[{}],"album":[{{"id":"al9","name":"Fave"}}]}}"#, songs_json(0..2, 1990, "Pop"))),
        );
        s.reply_when("getAlbum", &["id=al9"], &ok(&format!(r#""album":{{"id":"al9","song":[{}]}}"#, songs_json(1..4, 1990, "Pop"))));
        let rule = SmartRule { list: Some(AlbumListType::Starred), ..Default::default() };
        let got: Vec<String> = resolve(&client(&s), &rule).unwrap().into_iter().map(|s| s.id).collect();
        assert_eq!(got, ["s0", "s1", "s2", "s3"]);
    }

    #[test]
    fn empty_rule_is_refused() {
        let s = FakeServer::new();
        assert!(resolve(&client(&s), &SmartRule::default()).is_err());
    }

    #[test]
    fn describes_itself() {
        let r = SmartRule { genres: vec!["Rock".into()], from_year: Some(1980), to_year: Some(1989), ..Default::default() };
        assert_eq!(r.describe(), "Rock · 1980–1989 · up to 500 songs");
        let r: SmartRule = serde_json::from_str(r#"{"list":"newest","limit":300}"#).unwrap();
        assert_eq!(r.describe(), "Recently added · up to 300 songs");
    }
}
