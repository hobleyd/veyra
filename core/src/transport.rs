//! HTTP, behind a trait so the client, smart lists and sync can be tested
//! without a server.

use crate::error::{Error, Result};
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

pub trait Transport: Send + Sync {
    /// The whole body of a GET.
    fn get(&self, url: &str) -> Result<Vec<u8>>;

    /// Streams a GET into `dest`, calling `progress` with the bytes written so
    /// far, and stopping with [`Error::cancelled`] once `cancel` is set.
    /// Returns the response's Content-Type, if it sent one.
    fn download(
        &self,
        url: &str,
        dest: &Path,
        cancel: &AtomicBool,
        progress: &mut dyn FnMut(u64),
    ) -> Result<Option<String>>;

    /// A request that carries a login in a header: `(name, value)`, such as
    /// `Authorization` or Immich's `x-api-key`. It never follows a redirect,
    /// which could take the login somewhere else, and answers with the HTTP
    /// status whatever it is. Fails on a body of more than `limit` bytes.
    /// `post` is the JSON to send; `None` makes it a GET.
    fn signed(&self, url: &str, login: (&str, &str), post: Option<&str>, limit: u64) -> Result<(u16, Vec<u8>)>;
}

pub struct HttpTransport {
    agent: ureq::Agent,
    signed: ureq::Agent,
}

impl HttpTransport {
    pub fn new() -> Self {
        let config = ureq::Agent::config_builder()
            .timeout_connect(Some(Duration::from_secs(15)))
            .timeout_recv_response(Some(Duration::from_secs(90)))
            // A transfer that stalls for a minute gives up instead of hanging
            // the sync, however long a big file takes in total.
            .timeout_per_read(Some(Duration::from_secs(60)))
            .user_agent(concat!("Veyra/", env!("CARGO_PKG_VERSION")))
            .build();
        // Certificates are checked against the list built into the app
        // (ureq's default), not the device's own, which on a TV may be years
        // old or have had something added to it.
        let signed = ureq::Agent::config_builder()
            .timeout_connect(Some(Duration::from_secs(10)))
            .timeout_global(Some(Duration::from_secs(45)))
            .max_redirects(0)
            .http_status_as_error(false)
            .user_agent(concat!("Veyra/", env!("CARGO_PKG_VERSION")))
            .build();
        HttpTransport { agent: config.into(), signed: signed.into() }
    }
}

impl Default for HttpTransport {
    fn default() -> Self {
        Self::new()
    }
}

fn http_error(e: ureq::Error) -> Error {
    match e {
        ureq::Error::StatusCode(code) => Error::new(format!("the server answered HTTP {code}")),
        other => Error::new(format!("couldn't reach the server: {other}")),
    }
}

impl Transport for HttpTransport {
    fn get(&self, url: &str) -> Result<Vec<u8>> {
        let mut resp = self.agent.get(url).call().map_err(http_error)?;
        resp.body_mut()
            .with_config()
            .limit(512 * 1024 * 1024)
            .read_to_vec()
            .map_err(http_error)
    }

    fn download(
        &self,
        url: &str,
        dest: &Path,
        cancel: &AtomicBool,
        progress: &mut dyn FnMut(u64),
    ) -> Result<Option<String>> {
        let mut resp = self.agent.get(url).call().map_err(http_error)?;
        let content_type = resp
            .headers()
            .get("content-type")
            .and_then(|v| v.to_str().ok())
            .map(|s| s.split(';').next().unwrap_or(s).trim().to_ascii_lowercase());
        // Subsonic reports errors on binary calls as a 200 with an XML or JSON
        // body instead of the file.
        if let Some(ct) = &content_type {
            if ct.contains("xml") || ct.contains("json") {
                let body = resp.body_mut().read_to_string().unwrap_or_default();
                return Err(crate::subsonic::error_in_body(&body)
                    .unwrap_or_else(|| Error::new("the server sent an error instead of the file")));
            }
        }
        let mut reader = resp.body_mut().with_config().limit(u64::MAX).reader();
        let mut file = File::create(dest)?;
        let mut buf = vec![0u8; 256 * 1024];
        let mut written = 0u64;
        loop {
            if cancel.load(Ordering::Relaxed) {
                return Err(Error::cancelled());
            }
            let n = reader.read(&mut buf).map_err(|e| Error::new(format!("download interrupted: {e}")))?;
            if n == 0 {
                break;
            }
            file.write_all(&buf[..n])?;
            written += n as u64;
            progress(written);
        }
        file.sync_all()?;
        Ok(content_type)
    }

    fn signed(&self, url: &str, (name, value): (&str, &str), post: Option<&str>, limit: u64) -> Result<(u16, Vec<u8>)> {
        let mut resp = match post {
            Some(json) => self
                .signed
                .post(url)
                .header(name, value)
                .header("content-type", "application/json")
                .send(json),
            None => self.signed.get(url).header(name, value).call(),
        }
        .map_err(http_error)?;
        let body = resp.body_mut().with_config().limit(limit).read_to_vec().map_err(http_error)?;
        Ok((resp.status().as_u16(), body))
    }
}

/// `photos.example.com/` → `https://photos.example.com`, for a server that's
/// to be sent a login: refuses anything that would send it in the clear.
/// (Plain http works to this device itself, for the tests.) `service` names
/// the server in what's said.
pub fn secure_address(address: &str, service: &str) -> Result<String> {
    let address = address.trim();
    let example = service.to_ascii_lowercase();
    let bad = || Error::new(format!("That isn't a server's address. It should look like https://{example}.example.com."));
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
        Some("http") => Err(Error::new(format!(
            "Veyra only connects to {service} over https. With http, anyone on the network could copy the login and see your photos."
        ))),
        _ => Err(bad()),
    }
}
