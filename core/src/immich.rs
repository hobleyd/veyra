//! Photos from an Immich server (immich.app), by its public API, for the
//! slideshow on the iPhone and the TV.
//!
//! The same care as with Jellyfin: the API key goes only over https, only to
//! the address given, always in a header, and never after a redirect. Ids go
//! into addresses, so they're checked first, and a photo has to be a JPEG or
//! WebP before it reaches a picture decoder.
//!
//! The key needs `asset.read` (random photos, smart search), `asset.view`
//! (the photos themselves) and, to pick an album, `album.read`.

use crate::error::{Error, Result};
use crate::song_words;
use crate::transport::Transport;
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use serde_json::{json, Value};

const JSON_LIMIT: u64 = 8 * 1024 * 1024;
const PHOTO_LIMIT: u64 = 16 * 1024 * 1024;
/// How many of the best matches for a song's title, and for each thing its lyrics mention.
const TITLE_MATCHES: usize = 5;
const WORD_MATCHES: usize = 3;
const WORDS: usize = 4;

/// The server and its key, as the app keeps them. (No `Debug`, so the key
/// can't end up in a log.)
#[derive(Clone, Serialize, Deserialize)]
pub struct Immich {
    pub url: String,
    key: String,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Album {
    pub id: String,
    pub name: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AlbumAnswer {
    id: String,
    album_name: String,
}

#[derive(Deserialize)]
struct Asset {
    id: String,
}

#[derive(Deserialize)]
struct Found {
    assets: Items,
}

#[derive(Deserialize)]
struct Items {
    items: Vec<Asset>,
}

/// Immich's ids are UUIDs.
fn is_id(id: &str) -> bool {
    id.len() == 36 && id.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

fn checked(id: &str) -> Result<&str> {
    if is_id(id) { Ok(id) } else { Err(Error::new("That isn't an Immich id.")) }
}

fn parse<T: DeserializeOwned>(body: &[u8]) -> Result<T> {
    serde_json::from_slice(body).map_err(|_| Error::new("Immich sent something Veyra didn't understand."))
}

impl Immich {
    pub fn new(url: &str, key: &str) -> Self {
        Immich { url: url.into(), key: key.into() }
    }

    /// The body of a 2xx, or what to tell the user. Code 401 means the key
    /// doesn't work, or can't do this.
    fn ask(&self, http: &dyn Transport, path: &str, post: Option<&str>, limit: u64) -> Result<Vec<u8>> {
        let url = crate::transport::secure_address(&self.url, "Immich")?;
        if self.key.trim().is_empty() {
            return Err(Error { code: Some(401), message: "Enter an API key from Immich.".into() });
        }
        let (status, body) = http.signed(&format!("{url}/api/{path}"), ("x-api-key", self.key.trim()), post, limit)?;
        match status {
            200..=299 => Ok(body),
            300..=399 => Err(Error::new("The server sent Veyra to another address. Enter the address Immich itself is at.")),
            401 | 403 => Err(Error {
                code: Some(401),
                message: "Immich refused the key. It needs asset.read, asset.view and album.read.".into(),
            }),
            _ => Err(Error::new(format!("Immich answered HTTP {status}."))),
        }
    }

    /// What every search is limited to: images, from one album if it's given.
    fn filters(album: Option<&str>) -> Result<serde_json::Map<String, Value>> {
        let mut f = serde_json::Map::new();
        f.insert("type".into(), json!("IMAGE"));
        if let Some(album) = album {
            f.insert("albumIds".into(), json!([checked(album)?]));
        }
        Ok(f)
    }

    fn ids(assets: Vec<Asset>) -> Vec<String> {
        assets.into_iter().map(|a| a.id).filter(|id| is_id(id)).collect()
    }

    /// The albums, by name.
    pub fn albums(&self, http: &dyn Transport) -> Result<Vec<Album>> {
        let mut all: Vec<Album> = parse::<Vec<AlbumAnswer>>(&self.ask(http, "albums", None, JSON_LIMIT)?)?
            .into_iter()
            .filter(|a| is_id(&a.id))
            .map(|a| Album { id: a.id, name: a.album_name })
            .collect();
        all.sort_by_key(|a| a.name.to_lowercase());
        Ok(all)
    }

    /// Ids of photos picked at random, all taken in `year` if it's given.
    pub fn random(&self, http: &dyn Transport, count: u32, album: Option<&str>, year: Option<u16>) -> Result<Vec<String>> {
        let mut body = Self::filters(album)?;
        body.insert("size".into(), json!(count.clamp(1, 250)));
        if let Some(y) = year {
            body.insert("takenAfter".into(), json!(format!("{y}-01-01T00:00:00.000Z")));
            body.insert("takenBefore".into(), json!(format!("{}-01-01T00:00:00.000Z", y + 1)));
        }
        let answer = self.ask(http, "search/random", Some(&Value::Object(body).to_string()), JSON_LIMIT)?;
        Ok(Self::ids(parse(&answer)?))
    }

    /// The photos most like what `query` describes, best first, by Immich's
    /// smart search (which has to be turned on in Immich, as it is at first).
    pub fn search(&self, http: &dyn Transport, query: &str, count: u32, album: Option<&str>) -> Result<Vec<String>> {
        let mut body = Self::filters(album)?;
        body.insert("query".into(), json!(query));
        body.insert("size".into(), json!(count.clamp(1, 100)));
        let answer = self.ask(http, "search/smart", Some(&Value::Object(body).to_string()), JSON_LIMIT)?;
        Ok(Self::ids(parse::<Found>(&answer)?.assets.items))
    }

    /// Photos to go with a song: the few most like its title, then the few
    /// most like each thing its lyrics mention, leaving out `shown`. Only the
    /// first few of each, as the search always answers, however poor its best
    /// guesses. A search that fails is skipped.
    pub fn matches(&self, http: &dyn Transport, title: &str, lyrics: &[String], album: Option<&str>, shown: &[String]) -> Result<Vec<String>> {
        let searches = song_words::title(title)
            .map(|t| (t, TITLE_MATCHES))
            .into_iter()
            .chain(song_words::picturable(lyrics, WORDS).into_iter().map(|w| (w, WORD_MATCHES)));
        let mut found: Vec<String> = Vec::new();
        let mut failed = None;
        for (query, count) in searches {
            match self.search(http, &query, (count * 2) as u32, album) {
                Ok(ids) => found.extend(ids.into_iter().filter(|id| !shown.contains(id) && !found.contains(id)).take(count).collect::<Vec<_>>()),
                // A key that doesn't work won't for the next search either.
                Err(e) if e.code == Some(401) => return Err(e),
                Err(e) => failed = Some(e),
            }
        }
        match failed {
            Some(e) if found.is_empty() => Err(e),
            _ => Ok(found),
        }
    }

    /// A photo at about 1440 pixels, the right way up.
    pub fn photo(&self, http: &dyn Transport, id: &str) -> Result<Vec<u8>> {
        let photo = self.ask(http, &format!("assets/{}/thumbnail?size=preview", checked(id)?), None, PHOTO_LIMIT)?;
        let jpeg = photo.starts_with(&[0xFF, 0xD8, 0xFF]);
        let webp = photo.len() > 12 && &photo[0..4] == b"RIFF" && &photo[8..12] == b"WEBP";
        if jpeg || webp { Ok(photo) } else { Err(Error::new("Immich sent something other than a JPEG or WebP.")) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{local_server, local_server_by_body};
    use crate::transport::HttpTransport;

    const A: &str = "11111111-1111-1111-1111-111111111111";
    const B: &str = "22222222-2222-2222-2222-222222222222";
    const C: &str = "33333333-3333-3333-3333-333333333333";

    fn id_for(query: &str) -> String {
        // A different, valid id for each thing searched for.
        let n = query.bytes().fold(7u32, |h, b| h.wrapping_mul(31).wrapping_add(b as u32));
        format!("{:08x}-0000-0000-0000-{:012x}", n, n)
    }

    #[test]
    fn only_over_https_and_never_to_another_address() {
        let http = HttpTransport::new();
        let e = Immich::new("http://photos.example.com", "k").random(&http, 1, None, None).unwrap_err();
        assert!(e.message.contains("https"), "{}", e.message);
        let s = local_server(|_| (302, vec![]));
        let e = Immich::new(&s.url, "k").random(&http, 1, None, None).unwrap_err();
        assert!(e.message.contains("another address"), "{}", e.message);
        let s = local_server(|_| (401, vec![]));
        let e = Immich::new(&s.url, "k").albums(&http).unwrap_err();
        assert_eq!(e.code, Some(401));
    }

    #[test]
    fn lists_albums_and_picks_photos() {
        let s = local_server(|path| match path {
            "/api/albums" => (200, format!(r#"[{{"id":"{B}","albumName":"zoo"}},{{"id":"{A}","albumName":"Beach"}},{{"id":"../x","albumName":"Odd"}}]"#).into_bytes()),
            "/api/search/random" => (200, format!(r#"[{{"id":"{A}"}},{{"id":"nope"}}]"#).into_bytes()),
            p if p.starts_with(&format!("/api/assets/{A}/")) => (200, vec![0xFF, 0xD8, 0xFF, 0xE0]),
            p if p.starts_with(&format!("/api/assets/{B}/")) => (200, b"RIFF\0\0\0\0WEBPVP8 ".to_vec()),
            _ => (200, b"<svg/>".to_vec()),
        });
        let (http, immich) = (HttpTransport::new(), Immich::new(&s.url, "s3cret"));
        let names: Vec<String> = immich.albums(&http).unwrap().into_iter().map(|a| a.name).collect();
        assert_eq!(names, ["Beach", "zoo"]);
        assert_eq!(immich.random(&http, 50, Some(A), Some(1968)).unwrap(), [A]);
        assert!(immich.random(&http, 50, Some("x\",\"y"), None).is_err());
        assert_eq!(immich.photo(&http, A).unwrap().len(), 4);
        assert!(immich.photo(&http, B).is_ok());
        assert!(immich.photo(&http, C).unwrap_err().message.contains("JPEG"));
        assert!(immich.photo(&http, "../server/about").is_err());
        let seen = s.seen();
        let random = seen.iter().find(|r| r.starts_with("POST /api/search/random")).unwrap();
        for part in [r#""type":"IMAGE""#, &format!(r#""albumIds":["{A}"]"#), r#""takenAfter":"1968-01-01T"#, r#""takenBefore":"1969-01-01T"#] {
            assert!(random.contains(part), "{random}");
        }
        // The key goes in its header, and nowhere else.
        assert!(seen.iter().all(|r| r.contains("| s3cret |") && !r.split(" | ").next().unwrap().contains("s3cret")), "{seen:?}");
    }

    #[test]
    fn finds_photos_like_the_songs_title_and_lyrics() {
        // Each search answers with ids made from what it asked for, then C.
        let s = local_server_by_body(|path, body| {
            if path != "/api/search/smart" {
                return (404, vec![]);
            }
            let query: Value = serde_json::from_str(body).unwrap();
            let q = query["query"].as_str().unwrap().to_string();
            let a = id_for(&q);
            let b = id_for(&format!("{q}!"));
            (200, format!(r#"{{"albums":{{"items":[]}},"assets":{{"items":[{{"id":"{a}"}},{{"id":"{b}"}},{{"id":"{C}"}}]}}}}"#).into_bytes())
        });
        let (http, immich) = (HttpTransport::new(), Immich::new(&s.url, "k"));
        let lyrics = ["A boat on the river", "Rivers and boats and a red car"].map(String::from);
        let found = immich.matches(&http, "Harbour Lights (2011 Remaster)", &lyrics, None, &[id_for("boat!")]).unwrap();
        let expected = [
            id_for("Harbour Lights"), id_for("Harbour Lights!"), C.to_string(),
            id_for("boat"),
            id_for("river"), id_for("river!"),
            id_for("car"), id_for("car!"),
        ];
        assert_eq!(found, expected);
        let asked: Vec<String> = s.seen().iter().map(|r| r.split(" | ").nth(2).unwrap().to_string()).collect();
        assert!(asked.iter().all(|b| !b.contains("Remaster")), "{asked:?}");
        assert_eq!(asked.len(), 4, "{asked:?}");
    }
}
