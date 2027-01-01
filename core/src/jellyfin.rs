//! Photos from a Jellyfin server (jellyfin.org, 10.9 or later).
//!
//! Built so that a stolen or snooped-on TV gives away as little as possible:
//!
//! - Signing in is by Quick Connect: the device shows a code, which someone
//!   approves where they're already signed in. It never sees a password, and
//!   what it gets instead can be taken back on the server at any time.
//! - Only over https, with a certificate that checks out. (Plain http works
//!   to this device itself, for the tests.)
//! - A login belongs to one address. It goes there and nowhere else, always
//!   in a header, so it isn't in any address that might be logged.
//! - What the server sends is checked before it's used: ids are only hex
//!   digits, and a photo has to be a JPEG of a sensible size.

use crate::error::{Error, Result};
use crate::transport::Transport;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use serde::{de::DeserializeOwned, Deserialize, Serialize};

const JSON_LIMIT: u64 = 8 * 1024 * 1024;
const PHOTO_LIMIT: u64 = 16 * 1024 * 1024;
/// The longest side to ask for, in pixels.
const PHOTO_SIZE: u32 = 1920;

/// A code that's waiting to be approved.
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Waiting {
    url: String,
    device: String,
    device_id: String,
    secret: String,
}

/// What the app keeps, as a secret. (No `Debug`, so it can't end up in a log.)
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Login {
    pub url: String,
    /// The account's name, to show.
    pub user: String,
    device: String,
    device_id: String,
    token: String,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Album {
    pub id: String,
    pub name: String,
}

/// `photos.example.com/` → `https://photos.example.com`. Refuses anything
/// that would send the login in the clear.
fn tidy(address: &str) -> Result<String> {
    let address = address.trim();
    let bad = || Error::new("That isn't a server's address. It should look like https://jellyfin.example.com.");
    let (scheme, rest) = address.split_once("://").unwrap_or(("https", address));
    let rest = rest.trim_end_matches('/');
    if rest.is_empty() || rest.contains(|c: char| c.is_whitespace() || c.is_control() || "@?#\\%".contains(c)) {
        return Err(bad());
    }
    let url = format!("{}://{rest}", scheme.to_ascii_lowercase());
    let parsed: ureq::http::Uri = url.parse().map_err(|_| bad())?;
    let host = parsed.host().ok_or_else(bad)?;
    match parsed.scheme_str() {
        Some("https") => Ok(url),
        Some("http") if ["127.0.0.1", "localhost", "[::1]"].contains(&host) => Ok(url),
        Some("http") => Err(Error::new(
            "Veyra only signs in to Jellyfin over https. With http, anyone on the network could copy the login and see your photos.",
        )),
        _ => Err(bad()),
    }
}

/// Ids go into addresses, so they're held to what Jellyfin's look like.
fn is_id(id: &str) -> bool {
    (1..=36).contains(&id.len()) && id.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

fn checked(id: &str) -> Result<&str> {
    if is_id(id) { Ok(id) } else { Err(Error::new("That isn't a Jellyfin id.")) }
}

fn encoded(s: &str) -> String {
    utf8_percent_encode(s, NON_ALPHANUMERIC).to_string()
}

fn authorization(device: &str, device_id: &str, token: Option<&str>) -> String {
    let mut header = format!(
        r#"MediaBrowser Client="Veyra", Device="{}", DeviceId="{}", Version="{}""#,
        encoded(device), encoded(device_id), env!("CARGO_PKG_VERSION"),
    );
    if let Some(token) = token {
        header += &format!(r#", Token="{}""#, encoded(token));
    }
    header
}

/// The body of a 2xx, or what to tell the user. Code 401 means the login no
/// longer works.
fn answer(status: u16, body: Vec<u8>) -> Result<Vec<u8>> {
    match status {
        200..=299 => Ok(body),
        300..=399 => Err(Error::new("The server sent Veyra to another address. Enter the address Jellyfin itself is at.")),
        401 => Err(Error { code: Some(401), message: "Jellyfin has signed Veyra out. Sign in again.".into() }),
        403 => Err(Error::new("Jellyfin doesn't let this account do that.")),
        _ => Err(Error::new(format!("Jellyfin answered HTTP {status}."))),
    }
}

fn parse<T: DeserializeOwned>(body: &[u8]) -> Result<T> {
    serde_json::from_slice(body).map_err(|_| Error::new("That doesn't look like a Jellyfin server."))
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct QuickConnect {
    #[serde(default)]
    authenticated: bool,
    secret: String,
    code: String,
}

/// Asks for a Quick Connect code. `device` is what Jellyfin's list of devices
/// will call this one.
pub fn start(http: &dyn Transport, address: &str, device: &str) -> Result<(String, Waiting)> {
    let url = tidy(address)?;
    let mut random = [0u8; 16];
    getrandom::fill(&mut random).map_err(|e| Error::new(format!("no random numbers: {e}")))?;
    // New each time, so signing in again doesn't inherit anything.
    let device_id: String = random.iter().map(|b| format!("{b:02x}")).collect();
    let (status, body) = http.signed(&format!("{url}/QuickConnect/Initiate"), &authorization(device, &device_id, None), Some(""), JSON_LIMIT)?;
    if status == 401 {
        return Err(Error::new("Quick Connect is turned off on that server. Turn it on in Jellyfin under Dashboard → General."));
    }
    let q: QuickConnect = parse(&answer(status, body)?)?;
    Ok((q.code, Waiting { url, device: device.into(), device_id, secret: q.secret }))
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct SignedIn {
    access_token: String,
    user: User,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct User {
    name: String,
    policy: Option<Policy>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Policy {
    is_administrator: bool,
}

impl Waiting {
    /// The login, once the code has been approved.
    pub fn check(&self, http: &dyn Transport, allow_admin: bool) -> Result<Option<Login>> {
        // (It came back from the app, so it's checked again.)
        let url = tidy(&self.url)?;
        let auth = authorization(&self.device, &self.device_id, None);
        let (status, body) = http.signed(&format!("{url}/QuickConnect/Connect?secret={}", encoded(&self.secret)), &auth, None, JSON_LIMIT)?;
        if status == 404 {
            return Err(Error { code: Some(404), message: "The code ran out before it was approved. Try again.".into() });
        }
        if !parse::<QuickConnect>(&answer(status, body)?)?.authenticated {
            return Ok(None);
        }
        let secret = serde_json::json!({ "Secret": self.secret }).to_string();
        let (status, body) = http.signed(&format!("{url}/Users/AuthenticateWithQuickConnect"), &auth, Some(&secret), JSON_LIMIT)?;
        let s: SignedIn = parse(&answer(status, body)?)?;
        let login = Login {
            url,
            user: s.user.name,
            device: self.device.clone(),
            device_id: self.device_id.clone(),
            token: s.access_token,
        };
        // (If the server doesn't say, assume so.)
        if !allow_admin && s.user.policy.is_none_or(|p| p.is_administrator) {
            let undone = login.sign_out(http).is_ok();
            let mut message = format!(
                "“{}” is an administrator, and a TV shouldn't hold a login that can change your server. Approve the code from an ordinary Jellyfin user that can only see your photos.",
                login.user
            );
            if !undone {
                message += " The login couldn't be taken back: remove Veyra in Jellyfin under Dashboard → Devices.";
            }
            return Err(Error::new(message));
        }
        Ok(Some(login))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Items {
    items: Vec<Item>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Item {
    id: String,
    name: Option<String>,
    collection_type: Option<String>,
}

impl Login {
    fn ask(&self, http: &dyn Transport, path: &str, post: Option<&str>, limit: u64) -> Result<Vec<u8>> {
        let url = tidy(&self.url)?;
        let auth = authorization(&self.device, &self.device_id, Some(&self.token));
        let (status, body) = http.signed(&format!("{url}/{path}"), &auth, post, limit)?;
        answer(status, body)
    }

    fn items(&self, http: &dyn Transport, path: &str) -> Result<Vec<Item>> {
        let mut items = parse::<Items>(&self.ask(http, path, None, JSON_LIMIT)?)?.items;
        items.retain(|i| is_id(&i.id));
        Ok(items)
    }

    /// The photo libraries, then the albums (folders) in them by name.
    pub fn albums(&self, http: &dyn Transport) -> Result<Vec<Album>> {
        let album = |i: Item| Album { name: i.name.unwrap_or_else(|| "Untitled".into()), id: i.id };
        let mut all: Vec<Album> = self
            .items(http, "UserViews")?
            .into_iter()
            .filter(|i| matches!(i.collection_type.as_deref(), Some("homevideos" | "photos")))
            .map(album)
            .collect();
        let inside = self.items(http, "Items?recursive=true&includeItemTypes=PhotoAlbum&sortBy=SortName&enableImages=false&enableUserData=false&limit=1000")?;
        all.extend(inside.into_iter().map(album));
        Ok(all)
    }

    /// Ids of photos picked at random: from a library or album, or all, and
    /// if `year` is given, only those taken that year.
    pub fn random(&self, http: &dyn Transport, count: u32, album: Option<&str>, year: Option<u16>) -> Result<Vec<String>> {
        let within = album.map(|a| checked(a).map(|a| format!("&parentId={a}"))).transpose()?.unwrap_or_default();
        let taken = year.map(|y| format!("&years={y}")).unwrap_or_default();
        let path = format!(
            "Items?recursive=true&includeItemTypes=Photo&sortBy=Random&limit={}&enableImages=false&enableUserData=false&enableTotalRecordCount=false{within}{taken}",
            count.clamp(1, 200)
        );
        Ok(self.items(http, &path)?.into_iter().map(|i| i.id).collect())
    }

    /// A photo as a JPEG at screen size.
    pub fn photo(&self, http: &dyn Transport, id: &str) -> Result<Vec<u8>> {
        let path = format!(
            "Items/{}/Images/Primary?maxWidth={PHOTO_SIZE}&maxHeight={PHOTO_SIZE}&quality=85&format=Jpg",
            checked(id)?
        );
        let photo = self.ask(http, &path, None, PHOTO_LIMIT)?;
        // Nothing unusual is handed to the device's picture decoders.
        if photo.starts_with(&[0xFF, 0xD8, 0xFF]) { Ok(photo) } else { Err(Error::new("Jellyfin sent something other than a JPEG.")) }
    }

    /// Makes the login useless, here and to anyone who has a copy.
    pub fn sign_out(&self, http: &dyn Transport) -> Result<()> {
        self.ask(http, "Sessions/Logout", Some(""), JSON_LIMIT).map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transport::HttpTransport;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    /// A server on this computer that answers by path, and keeps the requests
    /// (first line and login, and what was posted).
    struct Server {
        url: String,
        seen: Arc<Mutex<Vec<String>>>,
    }

    fn server(answer: impl Fn(&str) -> (u16, Vec<u8>) + Send + 'static) -> Server {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let log = seen.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let mut stream = stream.unwrap();
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let (mut first, mut auth, mut length) = (String::new(), String::new(), 0);
                reader.read_line(&mut first).unwrap();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    let Some((name, value)) = line.trim().split_once(": ") else { break };
                    match name.to_ascii_lowercase().as_str() {
                        "authorization" => auth = value.into(),
                        "content-length" => length = value.parse().unwrap(),
                        _ => {}
                    }
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let path = first.split(' ').nth(1).unwrap();
                log.lock().unwrap().push(format!("{} | {auth} | {}", first.trim(), String::from_utf8_lossy(&body)));
                let (status, body) = answer(path);
                let to = if status == 302 { "location: /elsewhere\r\n" } else { "" };
                let _ = write!(stream, "HTTP/1.1 {status} X\r\n{to}content-length: {}\r\nconnection: close\r\n\r\n", body.len());
                let _ = stream.write_all(&body);
            }
        });
        Server { url, seen }
    }

    impl Server {
        fn login(&self) -> Login {
            Login { url: self.url.clone(), user: "tv".into(), device: "TV".into(), device_id: "d1".into(), token: "t0ken".into() }
        }
        fn seen(&self) -> Vec<String> {
            self.seen.lock().unwrap().clone()
        }
    }

    const ID: &str = "0123456789abcdef0123456789abcdef";

    fn quick_connect(admin: &'static str) -> Server {
        server(move |path| match path.split('?').next().unwrap() {
            "/QuickConnect/Initiate" => (200, br#"{"Authenticated":false,"Secret":"s3c","Code":"123456"}"#.to_vec()),
            "/QuickConnect/Connect" => (200, br#"{"Authenticated":true,"Secret":"s3c","Code":"123456"}"#.to_vec()),
            "/Users/AuthenticateWithQuickConnect" => (200, format!(r#"{{"AccessToken":"t0ken","User":{{"Name":"tv"{admin}}}}}"#).into_bytes()),
            "/Sessions/Logout" => (204, vec![]),
            _ => (404, vec![]),
        })
    }

    #[test]
    fn only_signs_in_over_https() {
        assert_eq!(tidy(" photos.example.com/ ").unwrap(), "https://photos.example.com");
        assert_eq!(tidy("HTTPS://example.com/jellyfin").unwrap(), "https://example.com/jellyfin");
        assert!(tidy("http://192.168.1.10:8096").unwrap_err().message.contains("https"));
        for bad in ["", "https://", "ftp://example.com", "http://localhost@evil.example", "http://127.0.0.1.evil.example",
                    "https://u:p@example.com", "example.com?x=1", "example.com#x", "exa mple.com", "http://localhost\\@evil.example"] {
            assert!(tidy(bad).is_err(), "{bad}");
        }
        // And a saved login that has been tampered with.
        let login = Login { url: "http://example.com".into(), ..quick_connect("").login() };
        assert!(login.albums(&HttpTransport::new()).unwrap_err().message.contains("https"));
    }

    #[test]
    fn signs_in_with_a_code() {
        let s = quick_connect(r#","Policy":{"IsAdministrator":false}"#);
        let http = HttpTransport::new();
        let (code, waiting) = start(&http, &s.url, "Lounge \"TV\"").unwrap();
        assert_eq!(code, "123456");
        let login = waiting.check(&http, false).unwrap().unwrap();
        assert_eq!((login.user.as_str(), login.token.as_str()), ("tv", "t0ken"));
        let seen = s.seen();
        assert!(seen[0].starts_with("POST /QuickConnect/Initiate") && seen[0].contains(r#"Device="Lounge%20%22TV%22""#), "{seen:?}");
        assert!(seen[2].ends_with(r#"{"Secret":"s3c"}"#), "{seen:?}");
        // Another sign-in is another device to the server.
        let (_, again) = start(&http, &s.url, "TV").unwrap();
        assert_ne!(again.device_id, login.device_id);
    }

    #[test]
    fn a_tv_gives_back_an_administrators_login() {
        for policy in [r#","Policy":{"IsAdministrator":true}"#, ""] {
            let s = quick_connect(policy);
            let http = HttpTransport::new();
            let (_, waiting) = start(&http, &s.url, "TV").unwrap();
            let Err(e) = waiting.check(&http, false) else { panic!("signed in") };
            assert!(e.message.contains("administrator"), "{e}");
            assert!(s.seen().last().unwrap().starts_with("POST /Sessions/Logout"));
            assert!(waiting.check(&http, true).unwrap().is_some());
        }
    }

    #[test]
    fn waits_for_approval_and_notices_it_ran_out() {
        let http = HttpTransport::new();
        let s = server(|path| match path {
            "/QuickConnect/Initiate" => (200, br#"{"Secret":"s","Code":"1"}"#.to_vec()),
            p if p.ends_with("=late") => (404, vec![]),
            _ => (200, br#"{"Authenticated":false,"Secret":"s","Code":"1"}"#.to_vec()),
        });
        let (_, waiting) = start(&http, &s.url, "TV").unwrap();
        assert!(waiting.check(&http, false).unwrap().is_none());
        let late = Waiting { secret: "late".into(), ..waiting };
        assert_eq!(late.check(&http, false).err().unwrap().code, Some(404));
    }

    #[test]
    fn lists_photo_libraries_and_picks_photos() {
        let s = server(|path| match path {
            "/UserViews" => (200, format!(r#"{{"Items":[{{"Id":"{ID}","Name":"Family","CollectionType":"homevideos"}},{{"Id":"ff","Name":"Films","CollectionType":"movies"}}]}}"#).into_bytes()),
            p if p.contains("PhotoAlbum") => (200, br#"{"Items":[{"Id":"aa","Name":"Beach"},{"Id":"../../x","Name":"Odd"}]}"#.to_vec()),
            p if p.contains("=Photo&") => (200, br#"{"Items":[{"Id":"b1"},{"Id":"b2?x"}]}"#.to_vec()),
            p if p.starts_with("/Items/b1/") => (200, vec![0xFF, 0xD8, 0xFF, 0xE0]),
            _ => (200, b"<svg/>".to_vec()),
        });
        let (http, login) = (HttpTransport::new(), s.login());
        let names: Vec<String> = login.albums(&http).unwrap().into_iter().map(|a| a.name).collect();
        assert_eq!(names, ["Family", "Beach"]);
        assert_eq!(login.random(&http, 50, Some(ID), None).unwrap(), ["b1"]);
        assert!(login.random(&http, 50, Some("x&userId=1"), None).is_err());
        assert_eq!(login.random(&http, 50, None, Some(1968)).unwrap(), ["b1"]);
        assert_eq!(login.photo(&http, "b1").unwrap().len(), 4);
        assert!(login.photo(&http, "b2").unwrap_err().message.contains("JPEG"));
        assert!(login.photo(&http, "../System/Info").is_err());
        let seen = s.seen();
        assert!(seen.iter().any(|r| r.contains("&years=1968")), "{seen:?}");
        assert!(seen.iter().all(|r| r.contains(r#"Token="t0ken""#) && !r.split(" | ").next().unwrap().contains("t0ken")), "{seen:?}");
    }

    #[test]
    fn the_login_goes_nowhere_else() {
        let s = server(|path| if path == "/elsewhere" { (200, br#"{"Items":[]}"#.to_vec()) } else { (302, vec![]) });
        assert!(s.login().albums(&HttpTransport::new()).unwrap_err().message.contains("another address"));
        assert_eq!(s.seen().len(), 1);
    }

    #[test]
    fn says_when_the_login_no_longer_works_and_keeps_it_out_of_errors() {
        let s = server(|_| (401, vec![]));
        let http = HttpTransport::new();
        assert_eq!(s.login().random(&http, 1, None, None).unwrap_err().code, Some(401));
        assert!(start(&http, &s.url, "TV").err().unwrap().message.contains("Quick Connect"));
        let gone = Login { url: "http://127.0.0.1:1".into(), ..s.login() };
        assert!(!gone.albums(&http).unwrap_err().message.contains("t0ken"));
    }

    #[test]
    fn a_huge_answer_is_cut_off() {
        let s = server(|_| (200, vec![b' '; JSON_LIMIT as usize + 1]));
        assert!(s.login().random(&HttpTransport::new(), 1, None, None).is_err());
    }
}
