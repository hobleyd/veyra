//! What the app can ask of the engine. Every call is `method` + JSON
//! arguments → JSON result, so the Swift side needs only one C function (see
//! `ffi.rs`). Calls block; the app makes them off the main thread.
//!
//! Methods are grouped by area, each in its own module with a `handle`
//! function that answers the methods it owns and passes on the rest:
//!
//! - `server`: the server and account, and browsing it
//! - `smart`: smart lists
//! - `syncing`: what is set to sync, and running a sync
//! - `library`: what's on the phone
//! - `playback`: plays, shuffle cycles, loudness and waveforms
//! - `lyrics`: finding and saving lyrics
//! - `photos`: the slideshow's photos from a Jellyfin server
//! - `cast`: what a Chromecast needs to play a song

mod cast;
mod library;
mod lyrics;
mod photos;
mod playback;
mod present;
mod server;
mod smart;
mod syncing;
#[cfg(test)]
mod tests;

use crate::db::Db;
use crate::error::{Error, Result};
use crate::subsonic::Client;
use crate::sync::SyncStatus;
use crate::transport::{HttpTransport, Transport};
use serde::Deserialize;
use serde_json::Value;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex, RwLock};

pub struct Core {
    data_dir: PathBuf,
    db: Arc<Mutex<Db>>,
    client: RwLock<Option<Client>>,
    transport: Arc<dyn Transport>,
    status: Arc<Mutex<SyncStatus>>,
    cancel: Arc<AtomicBool>,
    /// Set when a sync is asked for while one is running, so it goes round
    /// again and picks up what was added meanwhile.
    rerun: Arc<AtomicBool>,
}

/// A required argument.
fn arg<T: for<'de> Deserialize<'de>>(args: &Value, key: &str) -> Result<T> {
    serde_json::from_value(args.get(key).cloned().unwrap_or(Value::Null))
        .map_err(|_| Error::new(format!("missing or bad argument `{key}`")))
}

/// An optional argument.
fn opt<T: for<'de> Deserialize<'de>>(args: &Value, key: &str) -> Option<T> {
    args.get(key).cloned().and_then(|v| serde_json::from_value(v).ok())
}

/// Each area's handler: `None` if the method isn't one of its own.
type Handler = fn(&Core, &str, &Value) -> Option<Result<Value>>;
const HANDLERS: &[Handler] = &[server::handle, smart::handle, syncing::handle, library::handle, playback::handle, lyrics::handle, photos::handle, cast::handle];

impl Core {
    pub fn open(data_dir: impl Into<PathBuf>) -> Result<Core> {
        Self::with_transport(data_dir, Arc::new(HttpTransport::new()))
    }

    pub fn with_transport(data_dir: impl Into<PathBuf>, transport: Arc<dyn Transport>) -> Result<Core> {
        let data_dir = data_dir.into();
        std::fs::create_dir_all(data_dir.join("music"))?;
        std::fs::create_dir_all(data_dir.join("covers"))?;
        let db = Db::open(&data_dir.join("veyra.db"))?;
        Ok(Core {
            data_dir,
            db: Arc::new(Mutex::new(db)),
            client: RwLock::new(None),
            transport,
            status: Arc::new(Mutex::new(SyncStatus { phase: "idle".into(), ..Default::default() })),
            cancel: Arc::new(AtomicBool::new(false)),
            rerun: Arc::new(AtomicBool::new(false)),
        })
    }

    pub fn call(&self, method: &str, args: &Value) -> Result<Value> {
        HANDLERS
            .iter()
            .find_map(|handle| handle(self, method, args))
            .unwrap_or_else(|| Err(Error::new(format!("unknown method {method}"))))
    }

    fn client(&self) -> Result<Client> {
        self.client
            .read()
            .unwrap()
            .clone()
            .ok_or_else(|| Error::new("Add your AirSonic server in Settings first."))
    }

    fn db(&self) -> std::sync::MutexGuard<'_, Db> {
        self.db.lock().unwrap()
    }

    fn max_bitrate(&self) -> u32 {
        self.db().max_bitrate()
    }
}
