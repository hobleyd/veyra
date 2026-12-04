//! Client for the Subsonic REST API that AirSonic speaks (1.15.0 on
//! airsonic.sharpblue.com.au). Uses token authentication: the password itself
//! never goes over the wire, only md5(password + salt).

use crate::error::{Error, Result};
use crate::model::{Album, Artist, Genre, Playlist, Song};
use crate::transport::Transport;
use md5::{Digest, Md5};
use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
use serde::Deserialize;
use serde_json::Value;
use std::sync::Arc;

const API_VERSION: &str = "1.15.0";
const CLIENT: &str = "veyra";
/// Most a Subsonic list call returns per page.
pub const PAGE: u32 = 500;

const QUERY: &AsciiSet = &NON_ALPHANUMERIC.remove(b'-').remove(b'_').remove(b'.').remove(b'~');

fn enc(s: &str) -> String {
    utf8_percent_encode(s, QUERY).to_string()
}

#[derive(Clone)]
pub struct Credentials {
    /// e.g. `https://airsonic.sharpblue.com.au`, with or without a trailing
    /// slash or path prefix.
    pub url: String,
    pub username: String,
    pub password: String,
}

#[derive(Clone)]
pub struct Client {
    creds: Credentials,
    transport: Arc<dyn Transport>,
    /// Fixed per client so the URLs handed to the player (stream, cover art)
    /// stay the same between calls and AVPlayer/URLCache can reuse them.
    salt: String,
    token: String,
}

/// Which `getAlbumList2` list.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub enum AlbumListType {
    Random,
    Newest,
    Highest,
    Frequent,
    Recent,
    AlphabeticalByName,
    AlphabeticalByArtist,
    Starred,
    ByYear,
    ByGenre,
}

impl AlbumListType {
    fn as_str(self) -> &'static str {
        match self {
            AlbumListType::Random => "random",
            AlbumListType::Newest => "newest",
            AlbumListType::Highest => "highest",
            AlbumListType::Frequent => "frequent",
            AlbumListType::Recent => "recent",
            AlbumListType::AlphabeticalByName => "alphabeticalByName",
            AlbumListType::AlphabeticalByArtist => "alphabeticalByArtist",
            AlbumListType::Starred => "starred",
            AlbumListType::ByYear => "byYear",
            AlbumListType::ByGenre => "byGenre",
        }
    }
}

#[derive(Debug, Default, Clone)]
pub struct AlbumListQuery {
    pub list: Option<AlbumListType>,
    pub size: u32,
    pub offset: u32,
    pub from_year: Option<i64>,
    pub to_year: Option<i64>,
    pub genre: Option<String>,
}

#[derive(Debug, Default, Clone, serde::Serialize, PartialEq)]
pub struct SearchResult {
    pub artists: Vec<Artist>,
    pub albums: Vec<Album>,
    pub songs: Vec<Song>,
}

/// An `ArtistWithAlbums`/`AlbumWithSongs`/`PlaylistWithSongs` reply.
#[derive(Debug, Clone, serde::Serialize, PartialEq)]
pub struct Detail<T, C> {
    #[serde(flatten)]
    pub item: T,
    pub children: Vec<C>,
}

/// A random salt for token authentication.
pub fn new_salt() -> String {
    let mut bytes = [0u8; 12];
    // getrandom only fails on exotic platforms; any salt still works.
    let _ = getrandom::fill(&mut bytes);
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Pulls the error out of a Subsonic reply body, if it is one.
pub fn error_in_body(body: &str) -> Option<Error> {
    if let Ok(v) = serde_json::from_str::<Value>(body) {
        let r = v.get("subsonic-response")?;
        if r.get("status")?.as_str()? == "ok" {
            return None;
        }
        let e = r.get("error")?;
        return Some(Error::subsonic(
            e.get("code").and_then(Value::as_i64).unwrap_or(0),
            e.get("message").and_then(Value::as_str).unwrap_or("the server refused").to_string(),
        ));
    }
    // XML, from calls where f=json was ignored.
    let start = body.find("<error")?;
    let tag = &body[start..body[start..].find('>').map(|i| start + i)?];
    let attr = |name: &str| {
        let key = format!("{name}=\"");
        let i = tag.find(&key)? + key.len();
        Some(tag[i..i + tag[i..].find('"')?].to_string())
    };
    Some(Error::subsonic(
        attr("code").and_then(|c| c.parse().ok()).unwrap_or(0),
        attr("message").unwrap_or_else(|| "the server refused".into()),
    ))
}

fn friendly(e: Error) -> Error {
    match e.code {
        Some(40) => Error::subsonic(40, "Wrong username or password."),
        Some(41) => Error::subsonic(41, "This server doesn't allow token sign-in for this account."),
        Some(50) => Error::subsonic(50, "This account isn't allowed to do that on the server."),
        Some(70) => Error::subsonic(70, "Not found on the server (it may have been removed)."),
        _ => e,
    }
}

fn field<T: serde::de::DeserializeOwned>(v: &Value, key: &str) -> Result<T> {
    serde_json::from_value(v.get(key).cloned().unwrap_or(Value::Null)).map_err(Error::from)
}

/// The list under `key`, which may be missing, a list, or a lone object.
fn children<T: serde::de::DeserializeOwned>(v: &Value, key: &str) -> Result<Vec<T>> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(items)) => {
            items.iter().map(|i| serde_json::from_value(i.clone()).map_err(Error::from)).collect()
        }
        Some(one) => Ok(vec![serde_json::from_value(one.clone())?]),
    }
}

impl Client {
    pub fn new(creds: Credentials, transport: Arc<dyn Transport>) -> Self {
        Self::with_salt(creds, transport, new_salt())
    }

    pub fn with_salt(creds: Credentials, transport: Arc<dyn Transport>, salt: String) -> Self {
        let token = format!("{:x}", Md5::digest(format!("{}{}", creds.password, salt).as_bytes()));
        Client { creds, transport, salt, token }
    }

    pub fn base(&self) -> &str {
        self.creds.url.trim_end_matches('/')
    }

    /// Full URL for `method` with authentication and `params`.
    pub fn url(&self, method: &str, params: &[(&str, String)]) -> String {
        let mut url = format!(
            "{}/rest/{}?u={}&t={}&s={}&v={}&c={}&f=json",
            self.base(),
            method,
            enc(&self.creds.username),
            self.token,
            self.salt,
            API_VERSION,
            CLIENT
        );
        for (k, v) in params {
            url.push('&');
            url.push_str(k);
            url.push('=');
            url.push_str(&enc(v));
        }
        url
    }

    /// Calls `method` and returns the inside of `subsonic-response`.
    fn call(&self, method: &str, params: &[(&str, String)]) -> Result<Value> {
        let body = self.transport.get(&self.url(method, params))?;
        let text = String::from_utf8_lossy(&body);
        let v: Value = serde_json::from_str(&text).map_err(|_| {
            Error::new("The server didn't answer like a Subsonic server. Check the address in Settings.")
        })?;
        let r = v
            .get("subsonic-response")
            .cloned()
            .ok_or_else(|| Error::new("The server didn't answer like a Subsonic server."))?;
        if r.get("status").and_then(Value::as_str) != Some("ok") {
            return Err(friendly(error_in_body(&text).unwrap_or_else(|| Error::new("the server refused"))));
        }
        Ok(r)
    }

    /// Returns the server's API version.
    pub fn ping(&self) -> Result<String> {
        let r = self.call("ping", &[])?;
        Ok(r.get("version").and_then(Value::as_str).unwrap_or("?").to_string())
    }

    pub fn artists(&self) -> Result<Vec<Artist>> {
        let r = self.call("getArtists", &[])?;
        let indexes = r.get("artists").cloned().unwrap_or(Value::Null);
        let mut out = Vec::new();
        for index in children::<Value>(&indexes, "index")? {
            out.extend(children::<Artist>(&index, "artist")?);
        }
        Ok(out)
    }

    pub fn artist(&self, id: &str) -> Result<Detail<Artist, Album>> {
        let r = self.call("getArtist", &[("id", id.into())])?;
        let a = r.get("artist").cloned().unwrap_or(Value::Null);
        Ok(Detail { item: field(&r, "artist")?, children: children(&a, "album")? })
    }

    pub fn album(&self, id: &str) -> Result<Detail<Album, Song>> {
        let r = self.call("getAlbum", &[("id", id.into())])?;
        let a = r.get("album").cloned().unwrap_or(Value::Null);
        let songs: Vec<Song> = children(&a, "song")?;
        Ok(Detail { item: field(&r, "album")?, children: songs.into_iter().filter(Song::is_audio).collect() })
    }

    pub fn album_list(&self, q: &AlbumListQuery) -> Result<Vec<Album>> {
        let list = q.list.unwrap_or(AlbumListType::AlphabeticalByName);
        let mut params = vec![
            ("type", list.as_str().to_string()),
            ("size", q.size.clamp(1, PAGE).to_string()),
            ("offset", q.offset.to_string()),
        ];
        if list == AlbumListType::ByYear {
            params.push(("fromYear", q.from_year.unwrap_or(0).to_string()));
            params.push(("toYear", q.to_year.unwrap_or(9999).to_string()));
        }
        if list == AlbumListType::ByGenre {
            params.push(("genre", q.genre.clone().unwrap_or_default()));
        }
        let r = self.call("getAlbumList2", &params)?;
        children(&r.get("albumList2").cloned().unwrap_or(Value::Null), "album")
    }

    pub fn playlists(&self) -> Result<Vec<Playlist>> {
        let r = self.call("getPlaylists", &[])?;
        children(&r.get("playlists").cloned().unwrap_or(Value::Null), "playlist")
    }

    pub fn playlist(&self, id: &str) -> Result<Detail<Playlist, Song>> {
        let r = self.call("getPlaylist", &[("id", id.into())])?;
        let p = r.get("playlist").cloned().unwrap_or(Value::Null);
        let songs: Vec<Song> = children(&p, "entry")?;
        Ok(Detail { item: field(&r, "playlist")?, children: songs.into_iter().filter(Song::is_audio).collect() })
    }

    /// Starred songs and albums (`getStarred2`).
    pub fn starred(&self) -> Result<(Vec<Song>, Vec<Album>)> {
        let r = self.call("getStarred2", &[])?;
        let s = r.get("starred2").cloned().unwrap_or(Value::Null);
        let songs: Vec<Song> = children(&s, "song")?;
        Ok((songs.into_iter().filter(Song::is_audio).collect(), children(&s, "album")?))
    }

    pub fn genres(&self) -> Result<Vec<Genre>> {
        let r = self.call("getGenres", &[])?;
        let mut g: Vec<Genre> = children(&r.get("genres").cloned().unwrap_or(Value::Null), "genre")?;
        g.retain(|g| !g.value.trim().is_empty());
        g.sort_by_key(|g| g.value.to_lowercase());
        Ok(g)
    }

    pub fn songs_by_genre(&self, genre: &str, count: u32, offset: u32) -> Result<Vec<Song>> {
        let r = self.call(
            "getSongsByGenre",
            &[("genre", genre.into()), ("count", count.clamp(1, PAGE).to_string()), ("offset", offset.to_string())],
        )?;
        let songs: Vec<Song> = children(&r.get("songsByGenre").cloned().unwrap_or(Value::Null), "song")?;
        Ok(songs.into_iter().filter(Song::is_audio).collect())
    }

    pub fn search(&self, query: &str) -> Result<SearchResult> {
        let r = self.call(
            "search3",
            &[
                ("query", query.into()),
                ("artistCount", "20".into()),
                ("albumCount", "40".into()),
                ("songCount", "60".into()),
            ],
        )?;
        let s = r.get("searchResult3").cloned().unwrap_or(Value::Null);
        let songs: Vec<Song> = children(&s, "song")?;
        Ok(SearchResult {
            artists: children(&s, "artist")?,
            albums: children(&s, "album")?,
            songs: songs.into_iter().filter(Song::is_audio).collect(),
        })
    }

    /// Tells the server a song was played (submission) so play counts and
    /// "Most played" stay right. `time` is milliseconds since 1970.
    pub fn scrobble(&self, id: &str, time_ms: i64) -> Result<()> {
        self.call("scrobble", &[("id", id.into()), ("time", time_ms.to_string()), ("submission", "true".into())])?;
        Ok(())
    }

    /// URL that streams a song. `format` "raw" asks for the original file;
    /// `max_bitrate` 0 means no limit.
    pub fn stream_url(&self, id: &str, format: Option<&str>, max_bitrate: u32) -> String {
        let mut p = vec![("id", id.to_string())];
        if let Some(f) = format {
            p.push(("format", f.to_string()));
        }
        if max_bitrate > 0 {
            p.push(("maxBitRate", max_bitrate.to_string()));
        }
        self.url("stream", &p)
    }

    pub fn cover_url(&self, id: &str, size: u32) -> String {
        self.url("getCoverArt", &[("id", id.into()), ("size", size.to_string())])
    }

    pub fn transport(&self) -> &Arc<dyn Transport> {
        &self.transport
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::FakeServer;

    fn client(server: &Arc<FakeServer>) -> Client {
        Client::with_salt(
            Credentials { url: "https://music.example/".into(), username: "dave h".into(), password: "sesame".into() },
            server.clone(),
            "c19b2d".into(),
        )
    }

    #[test]
    fn token_is_md5_of_password_and_salt() {
        let c = client(&FakeServer::new());
        // md5("sesamec19b2d")
        assert_eq!(c.token, format!("{:x}", Md5::digest(b"sesamec19b2d")));
        let url = c.url("ping", &[("query", "AC/DC & co".into())]);
        assert!(url.starts_with("https://music.example/rest/ping?u=dave%20h&t="));
        assert!(url.contains("&s=c19b2d&v=1.15.0&c=veyra&f=json"));
        assert!(url.ends_with("&query=AC%2FDC%20%26%20co"));
        assert!(!url.contains("sesame"));
    }

    #[test]
    fn reports_wrong_password() {
        let s = FakeServer::new();
        s.reply(
            "ping",
            r#"{"subsonic-response":{"status":"failed","version":"1.15.0","error":{"code":40,"message":"Wrong username or password"}}}"#,
        );
        let e = client(&s).ping().unwrap_err();
        assert_eq!(e.code, Some(40));
        assert_eq!(e.message, "Wrong username or password.");
    }

    #[test]
    fn non_subsonic_reply_is_explained() {
        let s = FakeServer::new();
        s.reply("ping", "<html>Cloudflare says no</html>");
        assert!(client(&s).ping().unwrap_err().message.contains("Subsonic"));
    }

    #[test]
    fn artists_flatten_indexes_and_tolerate_odd_shapes() {
        let s = FakeServer::new();
        s.reply(
            "getArtists",
            r#"{"subsonic-response":{"status":"ok","version":"1.15.0","artists":{"ignoredArticles":"The","index":[
                {"name":"A","artist":[{"id":1,"name":"ABBA","albumCount":"9"},{"id":"ar-2","name":"AC/DC","coverArt":"ar-2"}]},
                {"name":"B","artist":{"id":3,"name":"Blondie"}},
                {"name":"C"}
            ]}}}"#,
        );
        let a = client(&s).artists().unwrap();
        assert_eq!(a.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), ["ABBA", "AC/DC", "Blondie"]);
        assert_eq!(a[0].id, "1");
        assert_eq!(a[0].album_count, Some(9));
        assert_eq!(a[1].cover_art.as_deref(), Some("ar-2"));
    }

    #[test]
    fn empty_library_is_not_an_error() {
        let s = FakeServer::new();
        s.reply("getArtists", r#"{"subsonic-response":{"status":"ok","version":"1.15.0","artists":{}}}"#);
        s.reply("getPlaylists", r#"{"subsonic-response":{"status":"ok","version":"1.15.0","playlists":{}}}"#);
        assert!(client(&s).artists().unwrap().is_empty());
        assert!(client(&s).playlists().unwrap().is_empty());
    }

    #[test]
    fn album_drops_folders_and_videos() {
        let s = FakeServer::new();
        s.reply(
            "getAlbum",
            r#"{"subsonic-response":{"status":"ok","version":"1.15.0","album":{"id":"al-1","name":"Parallel Lines","artist":"Blondie","year":1978,"song":[
                {"id":"s1","title":"Hanging on the Telephone","track":1,"duration":137,"suffix":"flac","size":"18000000"},
                {"id":"d","title":"Scans","isDir":true},
                {"id":"v","title":"Video","isVideo":true}
            ]}}}"#,
        );
        let a = client(&s).album("al-1").unwrap();
        assert_eq!(a.item.name, "Parallel Lines");
        assert_eq!(a.item.year, Some(1978));
        assert_eq!(a.children.len(), 1);
        assert_eq!(a.children[0].size, Some(18_000_000));
    }

    #[test]
    fn xml_error_body_is_understood() {
        let e = error_in_body(r#"<?xml version="1.0"?><subsonic-response status="failed"><error code="70" message="Not found"/></subsonic-response>"#).unwrap();
        assert_eq!(e.code, Some(70));
        assert_eq!(e.message, "Not found");
    }
}
