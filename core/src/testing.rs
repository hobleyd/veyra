//! A scripted stand-in for an AirSonic server, for tests.

use crate::error::{Error, Result};
use crate::transport::Transport;
use std::path::Path;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};

struct Reply {
    method: String,
    /// Every `key=value` here must be in the query for the reply to match.
    params: Vec<String>,
    body: Vec<u8>,
    content_type: Option<String>,
}

#[derive(Default)]
pub struct FakeServer {
    replies: Mutex<Vec<Reply>>,
    pub requests: Mutex<Vec<String>>,
    /// A download whose URL contains this is "stopped by the user" part way.
    cancel_on: Mutex<Option<String>>,
    offline: AtomicBool,
}

/// `ping` for AirSonic's `/rest/ping`, `lrclib/get` for LRCLIB's `/api/get`.
fn method_of(url: &str) -> String {
    let path = url.split('?').next().unwrap_or("");
    match path.split_once("lrclib.net/api/") {
        Some((_, method)) => format!("lrclib/{method}"),
        None => path.split("/rest/").nth(1).unwrap_or("").to_string(),
    }
}

impl FakeServer {
    pub fn new() -> Arc<Self> {
        Arc::new(FakeServer::default())
    }

    /// Answers `method` with `body`, whatever the parameters.
    pub fn reply(&self, method: &str, body: &str) {
        self.reply_when(method, &[], body);
    }

    /// Answers `method` with `body` only when the query has every one of
    /// `params` (`"id=al-1"`). Later replies win over earlier ones.
    pub fn reply_when(&self, method: &str, params: &[&str], body: &str) {
        self.replies.lock().unwrap().push(Reply {
            method: method.into(),
            params: params.iter().map(|s| s.to_string()).collect(),
            body: body.as_bytes().to_vec(),
            content_type: None,
        });
    }

    /// Serves a file for `method` (stream, getCoverArt) when the query has
    /// `params`.
    pub fn file(&self, method: &str, params: &[&str], bytes: &[u8], content_type: &str) {
        self.replies.lock().unwrap().push(Reply {
            method: method.into(),
            params: params.iter().map(|s| s.to_string()).collect(),
            body: bytes.to_vec(),
            content_type: Some(content_type.into()),
        });
    }

    /// Makes the download whose URL contains `fragment` stop the sync, as if
    /// Stop had been tapped while it was coming in.
    pub fn cancel_during(&self, fragment: &str) {
        *self.cancel_on.lock().unwrap() = Some(fragment.to_string());
    }

    /// Makes every `get` fail as if there were no network.
    pub fn set_offline(&self, offline: bool) {
        self.offline.store(offline, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn count(&self, method: &str) -> usize {
        self.requests.lock().unwrap().iter().filter(|u| method_of(u) == method).count()
    }

    fn find(&self, url: &str) -> Option<(Vec<u8>, Option<String>)> {
        self.requests.lock().unwrap().push(url.to_string());
        let method = method_of(url);
        let query: Vec<&str> = url.split('?').nth(1).unwrap_or("").split('&').collect();
        let replies = self.replies.lock().unwrap();
        replies
            .iter()
            .rev()
            .find(|r| r.method == method && r.params.iter().all(|p| query.contains(&p.as_str())))
            .map(|r| (r.body.clone(), r.content_type.clone()))
    }
}

impl Transport for FakeServer {
    fn get(&self, url: &str) -> Result<Vec<u8>> {
        if self.offline.load(std::sync::atomic::Ordering::Relaxed) {
            return Err(Error::new("couldn't reach the server: offline"));
        }
        self.find(url).map(|(b, _)| b).ok_or_else(|| {
            if url.contains("lrclib.net") {
                Error::new("the server answered HTTP 404")
            } else {
                Error::new(format!("no fake reply for {url}"))
            }
        })
    }

    fn download(
        &self,
        url: &str,
        dest: &Path,
        cancel: &AtomicBool,
        progress: &mut dyn FnMut(u64),
    ) -> Result<Option<String>> {
        if self.cancel_on.lock().unwrap().as_ref().is_some_and(|f| url.contains(f.as_str())) {
            cancel.store(true, std::sync::atomic::Ordering::Relaxed);
            return Err(Error::cancelled());
        }
        let (body, ct) = self.find(url).ok_or_else(|| Error::new("the server answered HTTP 404"))?;
        std::fs::write(dest, &body)?;
        progress(body.len() as u64);
        Ok(ct)
    }

    fn signed(&self, url: &str, _: &str, _: Option<&str>, _: u64) -> Result<(u16, Vec<u8>)> {
        Err(Error::new(format!("no fake reply for {url}")))
    }
}

/// `{"subsonic-response":{"status":"ok", <inner>}}`
pub fn ok(inner: &str) -> String {
    if inner.is_empty() {
        r#"{"subsonic-response":{"status":"ok","version":"1.15.0"}}"#.to_string()
    } else {
        format!(r#"{{"subsonic-response":{{"status":"ok","version":"1.15.0",{inner}}}}}"#)
    }
}

/// A scratch directory removed when dropped.
pub struct TempDir(pub std::path::PathBuf);

impl TempDir {
    pub fn new() -> Self {
        let mut b = [0u8; 8];
        let _ = getrandom::fill(&mut b);
        let name: String = b.iter().map(|x| format!("{x:02x}")).collect();
        let p = std::env::temp_dir().join(format!("veyra-test-{name}"));
        std::fs::create_dir_all(&p).unwrap();
        TempDir(p)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}
