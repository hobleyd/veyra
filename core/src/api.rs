//! What the app can ask of the engine. Every call is `method` + JSON
//! arguments → JSON result, so the Swift side needs only one C function (see
//! `ffi.rs`). Calls block; the app makes them off the main thread.

use crate::db::{Db, LocalSong};
use crate::error::{Error, Result};
use crate::model::Song;
use crate::smart::{self, SmartRule};
use crate::subsonic::{AlbumListQuery, Client, Credentials};
use crate::sync::{self, SyncStatus, Syncer};
use crate::transport::{HttpTransport, Transport};
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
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

fn arg<T: for<'de> Deserialize<'de>>(args: &Value, key: &str) -> Result<T> {
    serde_json::from_value(args.get(key).cloned().unwrap_or(Value::Null))
        .map_err(|_| Error::new(format!("missing or bad argument `{key}`")))
}

fn opt<T: for<'de> Deserialize<'de>>(args: &Value, key: &str) -> Option<T> {
    args.get(key).cloned().and_then(|v| serde_json::from_value(v).ok())
}

impl Core {
    pub fn open(data_dir: impl Into<PathBuf>) -> Result<Core> {
        Self::with_transport(data_dir, Arc::new(HttpTransport::new()))
    }

    pub fn with_transport(data_dir: impl Into<PathBuf>, transport: Arc<dyn Transport>) -> Result<Core> {
        let data_dir = data_dir.into();
        std::fs::create_dir_all(data_dir.join("music"))?;
        std::fs::create_dir_all(data_dir.join("covers"))?;
        let db = Db::open(&data_dir.join("veyra.db"))?;
        let core = Core {
            data_dir,
            db: Arc::new(Mutex::new(db)),
            client: RwLock::new(None),
            transport,
            status: Arc::new(Mutex::new(SyncStatus { phase: "idle".into(), ..Default::default() })),
            cancel: Arc::new(AtomicBool::new(false)),
            rerun: Arc::new(AtomicBool::new(false)),
        };
        Ok(core)
    }

    fn client(&self) -> Result<Client> {
        self.client
            .read()
            .unwrap()
            .clone()
            .ok_or_else(|| Error::new("Add your AirSonic server in Settings first."))
    }

    fn max_bitrate(&self) -> u32 {
        self.db.lock().unwrap().setting("max_bitrate").ok().flatten().and_then(|v| v.parse().ok()).unwrap_or(0)
    }

    fn abs(&self, rel: &Option<String>) -> Option<String> {
        rel.as_ref().map(|r| self.data_dir.join(r).to_string_lossy().into_owned())
    }

    fn cover_path(&self, id: &Option<String>) -> Option<String> {
        let id = id.as_ref()?;
        let rel = self.db.lock().unwrap().cover(id).ok().flatten();
        self.abs(&rel)
    }

    /// A song for the app: where to play it from (the file if it has been
    /// downloaded, otherwise a stream URL) and its cover.
    fn song_out(&self, s: &Song, local: Option<&LocalSong>) -> Value {
        let mut v = serde_json::to_value(s).unwrap_or(Value::Null);
        let local_file = match local {
            Some(l) => l.local_file.clone(),
            None => self.db.lock().unwrap().song(&s.id).ok().flatten().and_then(|l| l.local_file),
        };
        let client = self.client.read().unwrap().clone();
        if let Value::Object(m) = &mut v {
            m.insert("localPath".into(), json!(self.abs(&local_file)));
            if let Some(c) = &client {
                let (format, rate) = sync::stream_request(s, self.max_bitrate());
                m.insert("streamUrl".into(), json!(c.stream_url(&s.id, format, rate)));
                if let Some(art) = &s.cover_art {
                    m.insert("coverUrl".into(), json!(c.cover_url(art, 600)));
                }
            }
            m.insert("coverPath".into(), json!(self.cover_path(&s.cover_art)));
        }
        v
    }

    fn songs_out(&self, songs: &[Song]) -> Value {
        Value::Array(songs.iter().map(|s| self.song_out(s, None)).collect())
    }

    fn local_out(&self, songs: &[LocalSong]) -> Value {
        Value::Array(songs.iter().map(|s| self.song_out(&s.song, Some(s))).collect())
    }

    /// Adds `coverUrl` (and `coverPath` if downloaded) to anything with a
    /// `coverArt`, and `synced` (the item id) where it is set to sync.
    fn decorate(&self, mut v: Value, kind: Option<&str>) -> Value {
        let client = self.client.read().unwrap().clone();
        let fix = |o: &mut serde_json::Map<String, Value>| {
            if let Some(art) = o.get("coverArt").and_then(Value::as_str).map(str::to_string) {
                if let Some(c) = &client {
                    o.insert("coverUrl".into(), json!(c.cover_url(&art, 600)));
                }
                o.insert("coverPath".into(), json!(self.cover_path(&Some(art))));
            }
            if let (Some(kind), Some(id)) = (kind, o.get("id").and_then(Value::as_str)) {
                let synced = self.db.lock().unwrap().item_id(kind, id).ok().flatten();
                o.insert("synced".into(), json!(synced));
            }
        };
        match &mut v {
            Value::Array(items) => items.iter_mut().for_each(|i| {
                if let Value::Object(o) = i {
                    fix(o)
                }
            }),
            Value::Object(o) => fix(o),
            _ => {}
        }
        v
    }

    pub fn call(&self, method: &str, args: &Value) -> Result<Value> {
        match method {
            // ---- server ----------------------------------------------------
            "configure" => {
                let creds = Credentials {
                    url: arg::<String>(args, "url")?.trim().to_string(),
                    username: arg::<String>(args, "username")?.trim().to_string(),
                    password: arg(args, "password")?,
                };
                if creds.url.is_empty() || creds.username.is_empty() {
                    *self.client.write().unwrap() = None;
                    return Ok(json!(null));
                }
                let db = self.db.lock().unwrap();
                db.set_setting("url", &creds.url)?;
                db.set_setting("username", &creds.username)?;
                // Kept from one launch to the next so stream and cover URLs
                // stay the same and the image cache keeps working.
                let salt = match db.setting("salt")? {
                    Some(s) => s,
                    None => {
                        let s = crate::subsonic::new_salt();
                        db.set_setting("salt", &s)?;
                        s
                    }
                };
                *self.client.write().unwrap() = Some(Client::with_salt(creds, self.transport.clone(), salt));
                Ok(json!(null))
            }
            "ping" => Ok(json!({ "version": self.client()?.ping()? })),
            "settings" => {
                let db = self.db.lock().unwrap();
                Ok(json!({
                    "url": db.setting("url")?,
                    "username": db.setting("username")?,
                    "maxBitrate": self.max_bitrate_locked(&db),
                    "configured": self.client.read().unwrap().is_some(),
                }))
            }
            "set_max_bitrate" => {
                let rate: u32 = arg(args, "maxBitrate")?;
                self.db.lock().unwrap().set_setting("max_bitrate", &rate.to_string())?;
                Ok(json!(null))
            }

            // ---- browsing the server ---------------------------------------
            "artists" => Ok(self.decorate(serde_json::to_value(self.client()?.artists()?)?, Some("artist"))),
            "artist" => {
                let d = self.client()?.artist(&arg::<String>(args, "id")?)?;
                Ok(json!({
                    "artist": self.decorate(serde_json::to_value(&d.item)?, Some("artist")),
                    "albums": self.decorate(serde_json::to_value(&d.children)?, Some("album")),
                }))
            }
            "album" => {
                let d = self.client()?.album(&arg::<String>(args, "id")?)?;
                Ok(json!({
                    "album": self.decorate(serde_json::to_value(&d.item)?, Some("album")),
                    "songs": self.songs_out(&d.children),
                }))
            }
            "album_list" => {
                let q = AlbumListQuery {
                    list: Some(arg(args, "type")?),
                    size: opt(args, "size").unwrap_or(60),
                    offset: opt(args, "offset").unwrap_or(0),
                    from_year: opt(args, "fromYear"),
                    to_year: opt(args, "toYear"),
                    genre: opt(args, "genre"),
                };
                Ok(self.decorate(serde_json::to_value(self.client()?.album_list(&q)?)?, Some("album")))
            }
            "playlists" => Ok(self.decorate(serde_json::to_value(self.client()?.playlists()?)?, Some("playlist"))),
            "playlist" => {
                let d = self.client()?.playlist(&arg::<String>(args, "id")?)?;
                Ok(json!({
                    "playlist": self.decorate(serde_json::to_value(&d.item)?, Some("playlist")),
                    "songs": self.songs_out(&d.children),
                }))
            }
            "genres" => Ok(serde_json::to_value(self.client()?.genres()?)?),
            "search" => {
                let r = self.client()?.search(&arg::<String>(args, "query")?)?;
                Ok(json!({
                    "artists": self.decorate(serde_json::to_value(&r.artists)?, Some("artist")),
                    "albums": self.decorate(serde_json::to_value(&r.albums)?, Some("album")),
                    "songs": self.songs_out(&r.songs),
                }))
            }

            // ---- smart lists -----------------------------------------------
            "smart_lists" => {
                let lists = self.db.lock().unwrap().smart_lists()?;
                let out: Vec<Value> = lists
                    .iter()
                    .map(|l| {
                        let synced = self.db.lock().unwrap().item_id("smart", &l.id.to_string()).ok().flatten();
                        json!({
                            "id": l.id, "name": l.name, "rule": l.rule, "preset": l.preset,
                            "description": l.rule.describe(), "synced": synced,
                        })
                    })
                    .collect();
                Ok(Value::Array(out))
            }
            "smart_preview" => {
                let rule: SmartRule = arg(args, "rule")?;
                let songs = smart::resolve(&self.client()?, &rule)?;
                let rate = self.max_bitrate();
                let bytes: i64 = songs.iter().map(|s| s.estimated_bytes(rate)).sum();
                Ok(json!({ "count": songs.len(), "bytes": bytes, "songs": self.songs_out(&songs) }))
            }
            "smart_save" => {
                let rule: SmartRule = arg(args, "rule")?;
                let name: String = arg(args, "name")?;
                let id = self.db.lock().unwrap().save_smart_list(opt(args, "id"), name.trim(), &rule)?;
                Ok(json!(id))
            }
            "smart_delete" => {
                self.db.lock().unwrap().delete_smart_list(arg(args, "id")?)?;
                self.clean_if_idle()?;
                Ok(json!(null))
            }

            // ---- what syncs ------------------------------------------------
            "sync_items" => {
                let items = self.db.lock().unwrap().items(opt::<String>(args, "kind").as_deref())?;
                Ok(self.decorate(serde_json::to_value(items)?, None))
            }
            "sync_add" => {
                let kind: String = arg(args, "kind")?;
                if !["album", "artist", "playlist", "smart"].contains(&kind.as_str()) {
                    return Err(Error::new(format!("can't sync a {kind}")));
                }
                let id = self.db.lock().unwrap().add_item(
                    &kind,
                    &arg::<String>(args, "ref")?,
                    &arg::<String>(args, "name")?,
                    opt::<String>(args, "subtitle").as_deref(),
                    opt::<String>(args, "coverArt").as_deref(),
                )?;
                Ok(json!(id))
            }
            "sync_remove" => {
                self.db.lock().unwrap().remove_item(arg(args, "id")?)?;
                self.clean_if_idle()?;
                Ok(json!(null))
            }
            "sync_start" => {
                self.start_sync()?;
                Ok(json!(null))
            }
            "sync_cancel" => {
                self.cancel.store(true, Ordering::Relaxed);
                Ok(json!(null))
            }
            "sync_status" => Ok(serde_json::to_value(self.status.lock().unwrap().clone())?),

            // ---- the phone's library ---------------------------------------
            "lib_items" => {
                let kind: String = arg(args, "kind")?;
                let items = self.db.lock().unwrap().items(Some(&kind))?;
                Ok(self.decorate(serde_json::to_value(items)?, None))
            }
            "lib_item_songs" => {
                let songs = self.db.lock().unwrap().item_songs(arg(args, "id")?, opt(args, "all").unwrap_or(false))?;
                Ok(self.local_out(&songs))
            }
            "lib_albums" => {
                let albums = self.db.lock().unwrap().albums(opt::<String>(args, "artistId").as_deref())?;
                Ok(self.decorate(serde_json::to_value(albums)?, None))
            }
            "lib_album_songs" => {
                let songs = self.db.lock().unwrap().album_songs(&arg::<String>(args, "id")?)?;
                Ok(self.local_out(&songs))
            }
            "lib_artists" => {
                let artists = self.db.lock().unwrap().artists()?;
                Ok(self.decorate(serde_json::to_value(artists)?, None))
            }
            "lib_artist_songs" => {
                let songs = self.db.lock().unwrap().artist_songs(&arg::<String>(args, "id")?)?;
                Ok(self.local_out(&songs))
            }
            "lib_songs" => {
                let songs = self.db.lock().unwrap().downloaded_songs()?;
                Ok(self.local_out(&songs))
            }
            "storage" => {
                let (songs, bytes, pending) = self.db.lock().unwrap().storage()?;
                Ok(json!({ "songs": songs, "bytes": bytes, "pending": pending }))
            }
            "remove_all_downloads" => {
                if self.status.lock().unwrap().running {
                    return Err(Error::new("Stop the sync first."));
                }
                {
                    let db = self.db.lock().unwrap();
                    db.conn.execute("delete from items", [])?;
                }
                sync::clean(&self.db, &self.data_dir)?;
                Ok(json!(null))
            }

            // ---- playback ----------------------------------------------------
            "scrobble" => {
                let id: String = arg(args, "id")?;
                let time: i64 = arg(args, "time")?;
                let sent = self.client().and_then(|c| c.scrobble(&id, time));
                if sent.is_err() {
                    self.db.lock().unwrap().queue_scrobble(&id, time)?;
                }
                Ok(json!(sent.is_ok()))
            }

            other => Err(Error::new(format!("unknown method {other}"))),
        }
    }

    fn max_bitrate_locked(&self, db: &Db) -> u32 {
        db.setting("max_bitrate").ok().flatten().and_then(|v| v.parse().ok()).unwrap_or(0)
    }

    /// Deletes files nothing wants straight away, unless a sync is running
    /// (it cleans up itself when it finishes, and might be mid-file).
    fn clean_if_idle(&self) -> Result<()> {
        // Holding the status lock keeps a sync from starting (and writing its
        // first .part file) while the folders are swept.
        let status = self.status.lock().unwrap();
        if !status.running {
            sync::clean(&self.db, &self.data_dir)?;
        }
        Ok(())
    }

    fn start_sync(&self) -> Result<()> {
        let client = self.client()?;
        {
            let mut s = self.status.lock().unwrap();
            if s.running {
                self.rerun.store(true, Ordering::Relaxed);
                return Ok(());
            }
            s.running = true;
        }
        self.cancel.store(false, Ordering::Relaxed);
        self.rerun.store(false, Ordering::Relaxed);
        let syncer = Syncer {
            db: self.db.clone(),
            client,
            data_dir: self.data_dir.clone(),
            status: self.status.clone(),
            cancel: self.cancel.clone(),
            max_bitrate: self.max_bitrate(),
        };
        let status = self.status.clone();
        let rerun = self.rerun.clone();
        std::thread::Builder::new()
            .name("veyra-sync".into())
            .spawn(move || {
                let mut outcome = syncer.run();
                // Something was added while it ran: go round again for it.
                while outcome.as_ref().is_ok() && rerun.swap(false, Ordering::Relaxed) {
                    outcome = syncer.run();
                }
                // A stopped or failed sync still deletes what was unsynced
                // while it ran, so Library and CarPlay don't keep showing it.
                let _ = sync::clean(&syncer.db, &syncer.data_dir);
                sync::finish(&status, outcome);
            })
            .map_err(|e| Error::new(format!("couldn't start the sync: {e}")))?;
        Ok(())
    }

    /// Waits for a running sync to finish (tests only).
    #[cfg(test)]
    pub fn wait_for_sync(&self) {
        while self.status.lock().unwrap().running {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{ok, FakeServer, TempDir};

    fn core() -> (Arc<FakeServer>, Core, TempDir) {
        let s = FakeServer::new();
        let dir = TempDir::new();
        let core = Core::with_transport(&dir.0, s.clone()).unwrap();
        core.call("configure", &json!({"url": "https://m.example", "username": "u", "password": "p"})).unwrap();
        (s, core, dir)
    }

    #[test]
    fn needs_a_server_first() {
        let dir = TempDir::new();
        let core = Core::with_transport(&dir.0, FakeServer::new()).unwrap();
        let e = core.call("artists", &json!({})).unwrap_err();
        assert!(e.message.contains("Settings"));
    }

    #[test]
    fn end_to_end_sync_then_library() {
        let (s, core, dir) = core();
        s.reply("ping", &ok(""));
        s.reply(
            "getPlaylists",
            &ok(r#""playlists":{"playlist":[{"id":"p1","name":"Car","songCount":2,"coverArt":"pl-p1"}]}"#),
        );
        s.reply(
            "getPlaylist",
            &ok(r#""playlist":{"id":"p1","name":"Car","entry":[
                {"id":"s1","title":"Atomic","artist":"Blondie","artistId":"ar1","album":"Eat to the Beat","albumId":"al1","suffix":"mp3","coverArt":"al1"},
                {"id":"s2","title":"Heart of Glass","artist":"Blondie","artistId":"ar1","album":"Parallel Lines","albumId":"al2","suffix":"mp3"}
            ]}"#),
        );
        s.file("stream", &["id=s1"], b"ID3a", "audio/mpeg");
        s.file("stream", &["id=s2"], b"ID3b", "audio/mpeg");
        s.file("getCoverArt", &[], b"IMG", "image/jpeg");

        let lists = core.call("playlists", &json!({})).unwrap();
        assert_eq!(lists[0]["synced"], Value::Null);
        assert!(lists[0]["coverUrl"].as_str().unwrap().contains("getCoverArt"));

        let id = core.call("sync_add", &json!({"kind":"playlist","ref":"p1","name":"Car","coverArt":"pl-p1"})).unwrap();
        assert_eq!(core.call("playlists", &json!({})).unwrap()[0]["synced"], id);

        core.call("sync_start", &json!({})).unwrap();
        core.wait_for_sync();
        let status = core.call("sync_status", &json!({})).unwrap();
        assert_eq!(status["result"], "Downloaded 2 songs", "{status}");

        let pl = core.call("lib_items", &json!({"kind":"playlist"})).unwrap();
        assert_eq!(pl[0]["downloaded"], 2);
        assert!(pl[0]["coverPath"].as_str().unwrap().ends_with("covers/pl-p1.img"));
        let songs = core.call("lib_item_songs", &json!({"id": id})).unwrap();
        let path = songs[0]["localPath"].as_str().unwrap();
        assert!(path.starts_with(dir.0.to_str().unwrap()) && path.ends_with("music/s1.mp3"));
        assert_eq!(core.call("lib_artists", &json!({})).unwrap()[0]["songCount"], 2);
        assert_eq!(core.call("lib_albums", &json!({})).unwrap().as_array().unwrap().len(), 2);
        assert_eq!(core.call("storage", &json!({})).unwrap()["songs"], 2);

        core.call("sync_remove", &json!({"id": id})).unwrap();
        assert_eq!(core.call("storage", &json!({})).unwrap()["songs"], 0);
        assert!(!std::path::Path::new(path).exists());
    }

    #[test]
    fn scrobbles_queue_when_offline_and_flush_on_sync() {
        let (s, core, _dir) = core();
        let sent = core.call("scrobble", &json!({"id":"s1","time":1000})).unwrap();
        assert_eq!(sent, json!(false));
        s.reply("ping", &ok(""));
        s.reply("scrobble", &ok(""));
        core.call("sync_start", &json!({})).unwrap();
        core.wait_for_sync();
        assert_eq!(s.count("scrobble"), 2);
        assert!(core.db.lock().unwrap().scrobbles().unwrap().is_empty());
    }

    #[test]
    fn smart_lists_save_and_delete() {
        let (_s, core, _dir) = core();
        let id = core
            .call("smart_save", &json!({"name":"Rock","rule":{"genres":["Rock"],"limit":200}}))
            .unwrap();
        let lists = core.call("smart_lists", &json!({})).unwrap();
        let rock = lists.as_array().unwrap().iter().find(|l| l["id"] == id).unwrap();
        assert_eq!(rock["description"], "Rock · up to 200 songs");
        core.call("sync_add", &json!({"kind":"smart","ref": id.to_string(),"name":"Rock"})).unwrap();
        core.call("smart_delete", &json!({"id": id})).unwrap();
        assert!(core.call("sync_items", &json!({})).unwrap().as_array().unwrap().is_empty());
    }
}
