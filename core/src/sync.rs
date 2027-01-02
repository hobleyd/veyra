//! Brings the phone in line with what is set to sync: looks every item up on
//! the server again, downloads songs and cover art it doesn't have, and
//! deletes the ones nothing wants any more.
//!
//! Each song is fetched into a `.part` file and renamed only when complete,
//! then recorded, so a sync stopped part way (cancelled, app suspended,
//! network lost) loses at most the song in flight and the next one carries on
//! from there.

use crate::analysis;
use crate::db::{now, server_key, Db, LocalSong};
use crate::error::{Error, Result};
use crate::model::Song;
use crate::relink::{self, Found};
use crate::smart;
use crate::subsonic::Client;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Formats AVPlayer plays as they are. Anything else (ogg, opus, wma, ape…)
/// is asked for as mp3 so the phone can play it.
/// How long a damaged song waits before it's downloaded again to see
/// whether the server's copy has been fixed.
const RECHECK_EVERY: i64 = 24 * 60 * 60;

/// How much more of a new copy has to play to replace a damaged one, so a
/// copy that's the same but measures a hair differently isn't swapped in.
const IMPROVEMENT: f64 = 0.005;

/// A song downloaded to a temporary file.
struct Fetched {
    /// Where it belongs, relative to the data directory.
    rel: String,
    bytes: i64,
    content_type: Option<String>,
}

/// What the phone plays as it is; the server converts the rest.
#[cfg(not(feature = "android"))]
const PLAYABLE: &[&str] = &["mp3", "m4a", "m4b", "mp4", "aac", "alac", "flac", "wav", "aif", "aiff", "caf"];
/// What the Android TV app plays as it is: no Apple formats, but Ogg and Opus.
#[cfg(feature = "android")]
const PLAYABLE: &[&str] = &["mp3", "m4a", "m4b", "mp4", "aac", "flac", "wav", "ogg", "oga", "opus"];

/// Android has no Apple Lossless decoder, and the format shares .m4a with
/// AAC. AAC isn't made above about 400 kbps.
fn is_unplayable_lossless(song: &Song, suffix: &str) -> bool {
    cfg!(feature = "android") && matches!(suffix, "m4a" | "mp4") && song.bit_rate.unwrap_or(0) > 400
}

#[derive(Debug, Clone, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SyncStatus {
    pub running: bool,
    /// idle, checking, downloading, covers, cleaning
    pub phase: String,
    /// What it is working on, for the progress line.
    pub current: Option<String>,
    pub done: u32,
    pub total: u32,
    pub bytes_done: i64,
    pub bytes_total: i64,
    pub failed: u32,
    pub errors: Vec<String>,
    pub finished_at: Option<i64>,
    /// One-line outcome of the last sync, e.g. "Downloaded 42 songs".
    pub result: Option<String>,
}

pub struct Syncer {
    pub db: Arc<Mutex<Db>>,
    pub client: Client,
    pub data_dir: PathBuf,
    pub status: Arc<Mutex<SyncStatus>>,
    pub cancel: Arc<AtomicBool>,
    pub max_bitrate: u32,
}

/// The file name a song is kept under, from its id.
pub fn file_stem(id: &str) -> String {
    id.chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '-' { c.to_string() } else { format!("_{:02x}", c as u32) })
        .collect()
}

/// The extension for what the server actually sent.
pub fn extension(content_type: Option<&str>, requested: Option<&str>, suffix: Option<&str>) -> String {
    let by_type = match content_type.unwrap_or("") {
        "audio/mpeg" | "audio/mp3" | "audio/mpeg3" => Some("mp3"),
        "audio/mp4" | "audio/x-m4a" | "audio/m4a" | "audio/aac" | "audio/x-aac" | "audio/aacp" => Some("m4a"),
        "audio/flac" | "audio/x-flac" => Some("flac"),
        "audio/wav" | "audio/x-wav" | "audio/wave" => Some("wav"),
        "audio/aiff" | "audio/x-aiff" => Some("aiff"),
        "audio/ogg" | "application/ogg" => Some("ogg"),
        "audio/opus" => Some("opus"),
        _ => None,
    };
    by_type
        .or(requested.filter(|r| *r != "raw"))
        .or(suffix)
        .unwrap_or("mp3")
        .to_ascii_lowercase()
}

/// (format, max bitrate) to ask the server for.
pub fn stream_request(song: &Song, max_bitrate: u32) -> (Option<&'static str>, u32) {
    let suffix = song.suffix.as_deref().unwrap_or("").to_ascii_lowercase();
    if !suffix.is_empty() && (!PLAYABLE.contains(&suffix.as_str()) || is_unplayable_lossless(song, &suffix)) {
        return (Some("mp3"), if max_bitrate > 0 { max_bitrate } else { 320 });
    }
    if max_bitrate > 0 {
        (None, max_bitrate)
    } else {
        (Some("raw"), 0)
    }
}

impl Syncer {
    fn set(&self, f: impl FnOnce(&mut SyncStatus)) {
        f(&mut self.status.lock().unwrap());
    }

    fn check_cancel(&self) -> Result<()> {
        if self.cancel.load(Ordering::Relaxed) {
            Err(Error::cancelled())
        } else {
            Ok(())
        }
    }

    /// Runs a whole sync. Errors with single items or songs are counted and
    /// carried on past; only losing the server altogether stops it.
    pub fn run(&self) -> Result<String> {
        self.set(|s| {
            *s = SyncStatus { running: true, phase: "checking".into(), ..Default::default() };
        });
        std::fs::create_dir_all(self.data_dir.join("music"))?;
        std::fs::create_dir_all(self.data_dir.join("covers"))?;

        if let Err(e) = self.client.ping() {
            // Offline: still measure what's already on the phone.
            self.analyze_songs()?;
            return Err(e);
        }
        self.flush_scrobbles();
        self.refresh_items()?;
        self.check_cancel()?;
        self.verify_files()?;
        self.clean()?;
        // Songs fetched by a sync that stopped early are measured first, so
        // they're levelled even if this one stops too.
        self.analyze_songs()?;
        let (fetched, failed) = self.download_songs()?;
        let repaired = self.recheck_damaged()?;
        self.download_covers()?;
        self.analyze_songs()?;
        self.clean()?;

        Ok(outcome(fetched, failed, repaired))
    }

    fn flush_scrobbles(&self) {
        let queued = self.db.lock().unwrap().scrobbles().unwrap_or_default();
        for (id, song, time) in queued {
            if self.client.scrobble(&song, time).is_ok() {
                let _ = self.db.lock().unwrap().delete_scrobble(id);
            }
        }
    }

    /// Looks every item up on the server again. An item that can't be looked
    /// up keeps the songs it had, so being away from the server never deletes
    /// music. Nor does moving to another: items are found there by name.
    fn refresh_items(&self) -> Result<()> {
        let items = self.db.lock().unwrap().items(None)?;
        let total = items.len() as u32;
        for (i, item) in items.iter().enumerate() {
            self.check_cancel()?;
            self.set(|s| {
                s.current = Some(item.name.clone());
                s.done = i as u32;
                s.total = total;
            });
            let server = self.client.base();
            match relink::look_up(&self.client, &self.db, item) {
                Ok(Found::Songs(songs, now_at)) => {
                    let mut db = self.db.lock().unwrap();
                    if let Some(m) = &now_at {
                        if !db.relink_item(item.id, &item.kind, &item.reference, m)? {
                            continue;
                        }
                    }
                    let moved = item.server.as_ref().is_some_and(|s| *s != server_key(server));
                    if moved {
                        db.forget_reused_ids(&songs)?;
                    }
                    db.set_item_songs(item.id, &songs)?;
                    db.set_item_server(item.id, server)?;
                    relink::adopt_files(&db, &self.data_dir, item.id, moved)?;
                }
                // Gone from the server: drop its songs rather than keep
                // syncing something that no longer exists.
                Ok(Found::Gone { moved: false }) => {
                    let db = self.db.lock().unwrap();
                    db.set_item_error(item.id, "Not found on the server (it may have been removed).")?;
                    db.clear_item_songs(item.id)?;
                }
                // Never seen on this server: that's no reason to delete it.
                Ok(Found::Gone { moved: true }) => {
                    let message = "Not found by name on the new server. Its downloads are kept until you remove it.";
                    self.db.lock().unwrap().set_item_error(item.id, message)?;
                    self.set(|s| s.errors.push(format!("{}: {message}", item.name)));
                }
                Err(e) => {
                    self.db.lock().unwrap().set_item_error(item.id, &e.message)?;
                    self.set(|s| s.errors.push(format!("{}: {}", item.name, e.message)));
                }
            }
        }
        Ok(())
    }

    #[cfg(test)]
    pub fn songs_for(&self, kind: &str, reference: &str) -> Result<Vec<Song>> {
        songs_for(&self.client, &self.db, kind, reference)
    }

    /// Forgets files that have gone missing (the user cleared storage, or a
    /// restore left the database without its files).
    fn verify_files(&self) -> Result<()> {
        let files = self.db.lock().unwrap().local_files()?;
        for (id, rel) in files {
            if !self.data_dir.join(&rel).exists() {
                self.db.lock().unwrap().clear_local_file(&id)?;
            }
        }
        Ok(())
    }

    fn download_songs(&self) -> Result<(u32, u32)> {
        let wanted = self.db.lock().unwrap().wanted_songs()?;
        let bytes_total: i64 = wanted.iter().map(|s| s.estimated_bytes(self.max_bitrate)).sum();
        self.set(|s| {
            s.phase = "downloading".into();
            s.done = 0;
            s.total = wanted.len() as u32;
            s.bytes_done = 0;
            s.bytes_total = bytes_total;
        });
        let (mut fetched, mut failed) = (0u32, 0u32);
        let mut finished_bytes = 0i64;
        for song in &wanted {
            self.check_cancel()?;
            self.set(|s| {
                s.current = Some(match &song.artist {
                    Some(a) => format!("{} — {}", song.title, a),
                    None => song.title.clone(),
                })
            });
            match self.download_song(song, finished_bytes) {
                Ok(bytes) => {
                    fetched += 1;
                    finished_bytes += bytes;
                }
                Err(e) if e.is_cancelled() => return Err(e),
                Err(e) => {
                    failed += 1;
                    finished_bytes += song.estimated_bytes(self.max_bitrate);
                    self.set(|s| {
                        s.failed += 1;
                        if s.errors.len() < 20 {
                            s.errors.push(format!("{}: {}", song.title, e.message));
                        }
                    });
                }
            }
            self.set(|s| {
                s.done += 1;
                s.bytes_done = finished_bytes;
            });
        }
        Ok((fetched, failed))
    }

    fn download_song(&self, song: &Song, finished_bytes: i64) -> Result<i64> {
        let part = self.data_dir.join("music").join(format!("{}.part", file_stem(&song.id)));
        let fetched = self.fetch(song, &part, finished_bytes)?;
        std::fs::rename(&part, self.data_dir.join(&fetched.rel))?;
        self.db.lock().unwrap().mark_downloaded(&song.id, &fetched.rel, fetched.bytes, fetched.content_type.as_deref())?;
        // Measured straight away (a fraction of a second), so it's levelled
        // even if the sync stops before the end.
        self.analyze_song(&song.id, &fetched.rel)?;
        Ok(fetched.bytes)
    }

    /// Downloads a song to `dest`, adding its bytes to the progress after
    /// `finished_bytes`. Leaves nothing behind if it fails.
    fn fetch(&self, song: &Song, dest: &Path, finished_bytes: i64) -> Result<Fetched> {
        let (format, bitrate) = stream_request(song, self.max_bitrate);
        let url = self.client.stream_url(&song.id, format, bitrate);
        let status = self.status.clone();
        let result = self.client.transport().download(&url, dest, &self.cancel, &mut |n| {
            status.lock().unwrap().bytes_done = finished_bytes + n as i64;
        });
        let content_type = match result {
            Ok(ct) => ct,
            Err(e) => {
                let _ = std::fs::remove_file(dest);
                return Err(e);
            }
        };
        let bytes = std::fs::metadata(dest)?.len() as i64;
        if bytes == 0 {
            let _ = std::fs::remove_file(dest);
            return Err(Error::new("the server sent an empty file"));
        }
        let ext = extension(content_type.as_deref(), format, song.suffix.as_deref());
        Ok(Fetched { rel: format!("music/{}.{ext}", file_stem(&song.id)), bytes, content_type })
    }

    /// Downloads damaged songs again, in case they've been replaced on the
    /// server, and keeps a new copy only if more of it plays. Returns how
    /// many were replaced. A song that can't be fetched now is tried at the
    /// next sync; one that's still damaged waits [`RECHECK_EVERY`].
    fn recheck_damaged(&self) -> Result<u32> {
        let todo = self.db.lock().unwrap().damaged_to_recheck(RECHECK_EVERY)?;
        if todo.is_empty() {
            return Ok(0);
        }
        let bytes_total: i64 = todo.iter().map(|(s, _)| s.song.estimated_bytes(self.max_bitrate)).sum();
        self.set(|s| {
            s.phase = "rechecking".into();
            s.done = 0;
            s.total = todo.len() as u32;
            s.bytes_done = 0;
            s.bytes_total = bytes_total;
        });
        let mut replaced = 0;
        let mut finished_bytes = 0i64;
        for (local, decoded) in &todo {
            self.check_cancel()?;
            let song = &local.song;
            self.set(|s| s.current = Some(song.title.clone()));
            match self.recheck_song(local, *decoded, finished_bytes) {
                Ok(true) => replaced += 1,
                Ok(false) => {}
                Err(e) if e.is_cancelled() => return Err(e),
                // Offline or the server refused: try again next sync.
                Err(_) => {}
            }
            finished_bytes += song.estimated_bytes(self.max_bitrate);
            self.set(|s| {
                s.done += 1;
                s.bytes_done = finished_bytes;
            });
        }
        Ok(replaced)
    }

    /// Fetches one damaged song again and measures the new copy. Replaces
    /// the old file (and its measurements) only if more of the new one
    /// decodes; either way the song isn't checked again for a while.
    fn recheck_song(&self, local: &LocalSong, decoded: f64, finished_bytes: i64) -> Result<bool> {
        let song = &local.song;
        let part = self.data_dir.join("music").join(format!("{}.part", file_stem(&song.id)));
        let fetched = self.fetch(song, &part, finished_bytes)?;
        // Measured under its real extension, which the decoders go by; any
        // copy left by a sync that stopped here is cleaned up as a stray.
        let ext = fetched.rel.rsplit('.').next().unwrap_or("bin");
        let fresh = self.data_dir.join("music").join(format!("{}.recheck.{ext}", file_stem(&song.id)));
        std::fs::rename(&part, &fresh)?;
        let better = match analysis::analyze(&fresh, &self.cancel) {
            Ok(a) if a.decoded > decoded + IMPROVEMENT => Some(a),
            Ok(_) => None,
            Err(e) if e.is_cancelled() => {
                let _ = std::fs::remove_file(&fresh);
                return Err(e);
            }
            // Decodes even less than the old one (which at least got this far).
            Err(_) => None,
        };
        let Some(a) = better else {
            let _ = std::fs::remove_file(&fresh);
            self.db.lock().unwrap().set_rechecked(&song.id)?;
            return Ok(false);
        };
        std::fs::rename(&fresh, self.data_dir.join(&fetched.rel))?;
        if let Some(old) = local.local_file.as_deref().filter(|old| *old != fetched.rel) {
            let _ = std::fs::remove_file(self.data_dir.join(old));
        }
        let db = self.db.lock().unwrap();
        db.mark_downloaded(&song.id, &fetched.rel, fetched.bytes, fetched.content_type.as_deref())?;
        db.set_analysis(&song.id, &a)?;
        db.set_rechecked(&song.id)?;
        Ok(true)
    }

    /// Measures loudness and the waveform of every downloaded song not yet
    /// measured. A song that can't be decoded is marked and skipped; it plays
    /// at its own level.
    fn analyze_songs(&self) -> Result<()> {
        let todo = self.db.lock().unwrap().songs_to_analyze()?;
        if todo.is_empty() {
            return Ok(());
        }
        self.set(|s| {
            s.phase = "analyzing".into();
            s.done = 0;
            s.total = todo.len() as u32;
            s.current = None;
        });
        for (id, rel) in todo {
            self.check_cancel()?;
            self.analyze_song(&id, &rel)?;
            self.set(|s| s.done += 1);
        }
        Ok(())
    }

    /// Measures one downloaded song. Only a file that can be read but not
    /// decoded is marked damaged; one that can't be opened (locked phone,
    /// missing) is tried again at the next sync.
    fn analyze_song(&self, id: &str, rel: &str) -> Result<()> {
        let path = self.data_dir.join(rel);
        match analysis::analyze(&path, &self.cancel) {
            Ok(a) => self.db.lock().unwrap().set_analysis(id, &a)?,
            Err(e) if e.is_cancelled() => return Err(e),
            Err(_) if std::fs::File::open(&path).is_ok() => self.db.lock().unwrap().set_analysis_failed(id)?,
            Err(_) => {}
        }
        Ok(())
    }

    fn download_covers(&self) -> Result<()> {
        let wanted = self.db.lock().unwrap().wanted_covers()?;
        self.set(|s| {
            s.phase = "covers".into();
            s.current = None;
        });
        let no_progress = &mut |_| {};
        for id in wanted {
            self.check_cancel()?;
            let rel = format!("covers/{}.img", file_stem(&id));
            let dest = self.data_dir.join(&rel);
            // CarPlay shows covers small and the phone at most screen-width.
            let url = self.client.cover_url(&id, 600);
            if self.client.transport().download(&url, &dest, &self.cancel, no_progress).is_ok()
                && std::fs::metadata(&dest).map(|m| m.len() > 0).unwrap_or(false)
            {
                self.db.lock().unwrap().set_cover(&id, &rel)?;
            } else {
                let _ = std::fs::remove_file(&dest);
            }
        }
        Ok(())
    }

    /// Deletes songs and covers nothing wants, and stray files.
    pub fn clean(&self) -> Result<()> {
        self.set(|s| s.phase = "cleaning".into());
        clean(&self.db, &self.data_dir)
    }
}

/// Looks an item's songs up on the server.
pub fn songs_for(client: &Client, db: &Mutex<Db>, kind: &str, reference: &str) -> Result<Vec<Song>> {
    match kind {
        "album" => Ok(client.album(reference)?.children),
        "playlist" => Ok(client.playlist(reference)?.children),
        "artist" => {
            let mut out = Vec::new();
            for album in client.artist(reference)?.children {
                match client.album(&album.id) {
                    Ok(a) => out.extend(a.children),
                    // Removed since the artist was listed: skip just that album.
                    Err(e) if e.code == Some(70) => continue,
                    Err(e) => return Err(e),
                }
            }
            Ok(out)
        }
        "smart" => {
            let id: i64 = reference.parse().map_err(|_| Error::new("bad smart list"))?;
            let list = db
                .lock()
                .unwrap()
                .smart_list(id)?
                .ok_or_else(|| Error::subsonic(70, "That smart list was deleted."))?;
            smart::resolve(client, &list.rule)
        }
        other => Err(Error::new(format!("can't sync a {other}"))),
    }
}

pub fn clean(db: &Mutex<Db>, data_dir: &Path) -> Result<()> {
    let (songs, covers) = {
        let db = db.lock().unwrap();
        (db.remove_orphans()?, db.remove_orphan_covers()?)
    };
    for rel in songs.iter().chain(covers.iter()) {
        let _ = std::fs::remove_file(data_dir.join(rel));
    }
    // Anything left in the folders that the database doesn't know about:
    // .part files from an interrupted song, or files from a lost database.
    let known: std::collections::HashSet<String> = {
        let db = db.lock().unwrap();
        let mut k: std::collections::HashSet<String> = db.local_files()?.into_iter().map(|(_, f)| f).collect();
        k.extend(db.cover_files()?);
        k
    };
    for dir in ["music", "covers"] {
        if let Ok(entries) = std::fs::read_dir(data_dir.join(dir)) {
            for e in entries.flatten() {
                let rel = format!("{dir}/{}", e.file_name().to_string_lossy());
                if !known.contains(&rel) {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
    }
    Ok(())
}

/// The one-line result of a sync, e.g. "Downloaded 3 songs, replaced 1
/// song that the server has fixed".
fn outcome(fetched: u32, failed: u32, repaired: u32) -> String {
    let songs = |n: u32| format!("{n} song{}", if n == 1 { "" } else { "s" });
    let mut parts = Vec::new();
    match (fetched, failed) {
        (0, 0) => {}
        // "Downloaded 2, 1 couldn't be fetched"
        (n, f) if f > 0 => parts.push(format!("downloaded {n}, {f} couldn't be fetched")),
        (n, _) => parts.push(format!("downloaded {}", songs(n))),
    }
    if repaired > 0 {
        parts.push(format!("replaced {} that the server has fixed", songs(repaired)));
    }
    if parts.is_empty() {
        return "Everything is up to date".to_string();
    }
    let line = parts.join(", ");
    line[..1].to_uppercase() + &line[1..]
}

pub fn finish(status: &Mutex<SyncStatus>, outcome: Result<String>) {
    let mut s = status.lock().unwrap();
    s.running = false;
    s.phase = "idle".into();
    s.current = None;
    s.finished_at = Some(now());
    s.result = Some(match outcome {
        Ok(msg) => msg,
        Err(e) if e.is_cancelled() => "Stopped".into(),
        Err(e) => format!("Sync failed: {}", e.message),
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::subsonic::Credentials;
    use crate::testing::{ok, FakeServer, TempDir};

    fn setup() -> (Arc<FakeServer>, Syncer, TempDir) {
        let s = FakeServer::new();
        let dir = TempDir::new();
        s.reply("ping", &ok(""));
        s.reply(
            "getAlbum",
            &ok(r#""album":{"id":"al1","name":"Parallel Lines","coverArt":"al1","song":[
                {"id":"s1","title":"One","suffix":"mp3","size":3,"coverArt":"al1"},
                {"id":"s2","title":"Two","suffix":"ogg","size":3,"coverArt":"al1"},
                {"id":"s3","title":"Three","suffix":"flac","size":3,"coverArt":"al1"}
            ]}"#),
        );
        s.file("stream", &["id=s1", "format=raw"], b"ID3", "audio/mpeg");
        s.file("stream", &["id=s2", "format=mp3"], b"MP3", "audio/mpeg");
        s.file("getCoverArt", &["id=al1"], b"JPEG", "image/jpeg");
        let client = Client::with_salt(
            Credentials { url: "https://m.example".into(), username: "u".into(), password: "p".into() },
            s.clone(),
            "salt".into(),
        );
        let syncer = Syncer {
            db: Arc::new(Mutex::new(Db::memory().unwrap())),
            client,
            data_dir: dir.0.clone(),
            status: Arc::new(Mutex::new(SyncStatus::default())),
            cancel: Arc::new(AtomicBool::new(false)),
            max_bitrate: 0,
        };
        (s, syncer, dir)
    }

    #[test]
    fn syncs_transcodes_unplayable_and_cleans_up() {
        let (s, syncer, dir) = setup();
        let item = syncer.db.lock().unwrap().add_item("album", "al1", "Parallel Lines", None, Some("al1")).unwrap();
        std::fs::create_dir_all(dir.0.join("music")).unwrap();
        std::fs::write(dir.0.join("music/stale.part"), b"x").unwrap();

        let msg = syncer.run().unwrap();
        // s3 has no fake file, so it fails and is reported, not fatal.
        assert_eq!(msg, "Downloaded 2, 1 couldn't be fetched");
        assert!(dir.0.join("music/s1.mp3").exists());
        // The ogg came back as mp3 and is named for what arrived.
        assert!(dir.0.join("music/s2.mp3").exists());
        assert!(!dir.0.join("music/stale.part").exists());
        assert!(dir.0.join("covers/al1.img").exists());
        assert_eq!(s.count("getCoverArt"), 1);

        // Second run fetches only what's missing.
        s.file("stream", &["id=s3", "format=raw"], b"fLaC", "audio/flac");
        assert_eq!(syncer.run().unwrap(), "Downloaded 1 song");
        assert!(dir.0.join("music/s3.flac").exists());
        assert_eq!(syncer.run().unwrap(), "Everything is up to date");

        // Unsyncing deletes the files and the cover.
        syncer.db.lock().unwrap().remove_item(item).unwrap();
        syncer.clean().unwrap();
        assert!(std::fs::read_dir(dir.0.join("music")).unwrap().next().is_none());
        assert!(std::fs::read_dir(dir.0.join("covers")).unwrap().next().is_none());
    }

    #[test]
    fn unreachable_item_keeps_its_songs() {
        let (s, syncer, dir) = setup();
        syncer.db.lock().unwrap().add_item("album", "al1", "Parallel Lines", None, None).unwrap();
        s.file("stream", &["id=s3", "format=raw"], b"fLaC", "audio/flac");
        syncer.run().unwrap();
        // The album lookup now fails with a non-"not found" error.
        s.reply("getAlbum", r#"{"subsonic-response":{"status":"failed","error":{"code":0,"message":"boom"}}}"#);
        syncer.run().unwrap();
        assert!(dir.0.join("music/s1.mp3").exists());
        let item = &syncer.db.lock().unwrap().items(None).unwrap()[0];
        assert_eq!(item.error.as_deref(), Some("boom"));
        assert_eq!(item.downloaded, 3);
    }

    #[test]
    fn deleted_on_server_drops_songs() {
        let (s, syncer, dir) = setup();
        syncer.db.lock().unwrap().add_item("album", "al1", "Parallel Lines", None, None).unwrap();
        syncer.run().unwrap();
        s.reply("getAlbum", r#"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"Album not found"}}}"#);
        s.reply("search3", &ok(r#""searchResult3":{}"#));
        syncer.run().unwrap();
        assert!(!dir.0.join("music/s1.mp3").exists());
    }

    #[test]
    fn artist_skips_a_vanished_album() {
        let (s, syncer, _dir) = setup();
        s.reply("getArtist", &ok(r#""artist":{"id":"ar1","name":"Blondie","album":[{"id":"gone"},{"id":"al1"}]}"#));
        s.reply_when("getAlbum", &["id=gone"], r#"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"not found"}}}"#);
        let songs = syncer.songs_for("artist", "ar1").unwrap();
        assert_eq!(songs.len(), 3);
    }

    #[test]
    fn songs_are_measured_as_they_download_even_if_the_sync_stops() {
        let (s, syncer, dir) = setup();
        let wav = |name: &str| {
            let p = dir.0.join(name);
            crate::analysis::tests::write_sine_wav(&p, 1000.0, -12.0, 2.0);
            std::fs::read(p).unwrap()
        };
        s.reply(
            "getAlbum",
            &ok(r#""album":{"id":"al1","song":[
                {"id":"w1","title":"One","suffix":"wav"},
                {"id":"w2","title":"Two","suffix":"wav"}
            ]}"#),
        );
        s.file("stream", &["id=w1"], &wav("a.wav"), "audio/wav");
        s.file("stream", &["id=w2"], &wav("b.wav"), "audio/wav");
        // Stop is tapped while w2 comes in: the sync ends there, before its
        // closing analysis pass. w1 must already have been measured.
        s.cancel_during("id=w2");
        syncer.db.lock().unwrap().add_item("album", "al1", "Tones", None, None).unwrap();
        assert!(syncer.run().unwrap_err().is_cancelled());
        assert!(syncer.db.lock().unwrap().analysis("w1").unwrap().is_some(), "measured with its download");
        assert!(syncer.db.lock().unwrap().song("w2").unwrap().unwrap().local_file.is_none());
    }

    #[test]
    fn leftover_songs_are_measured_before_downloading_starts() {
        let (s, syncer, dir) = setup();
        let p = dir.0.join("t.wav");
        crate::analysis::tests::write_sine_wav(&p, 1000.0, -12.0, 2.0);
        s.reply(
            "getAlbum",
            &ok(r#""album":{"id":"al1","song":[
                {"id":"w1","title":"One","suffix":"wav"},
                {"id":"w2","title":"Two","suffix":"wav"}
            ]}"#),
        );
        s.file("stream", &["id=w1"], &std::fs::read(&p).unwrap(), "audio/wav");
        s.cancel_during("id=w2");
        syncer.db.lock().unwrap().add_item("album", "al1", "Tones", None, None).unwrap();
        let _ = syncer.run();
        // As if w1 had been downloaded by a build that measured only at the end.
        syncer.db.lock().unwrap().mark_downloaded("w1", "music/w1.wav", 1, None).unwrap();
        assert!(syncer.db.lock().unwrap().analysis("w1").unwrap().is_none());
        syncer.cancel.store(false, Ordering::Relaxed);
        assert!(syncer.run().unwrap_err().is_cancelled(), "stopped again during w2");
        assert!(syncer.db.lock().unwrap().analysis("w1").unwrap().is_some());
    }

    #[test]
    fn missing_file_is_fetched_again() {
        let (_s, syncer, dir) = setup();
        syncer.db.lock().unwrap().add_item("album", "al1", "X", None, None).unwrap();
        syncer.run().unwrap();
        std::fs::remove_file(dir.0.join("music/s1.mp3")).unwrap();
        syncer.run().unwrap();
        assert!(dir.0.join("music/s1.mp3").exists());
    }

    /// A two-second tone as WAV bytes, cut to `keep` of its audio (the
    /// header still claims all of it), like a damaged file on the server.
    fn tone_wav(dir: &TempDir, keep: f64) -> Vec<u8> {
        let p = dir.0.join(format!("tone-{keep}.wav"));
        crate::analysis::tests::write_sine_wav(&p, 1000.0, -12.0, 2.0);
        let mut bytes = std::fs::read(&p).unwrap();
        bytes.truncate(44 + ((bytes.len() - 44) as f64 * keep) as usize / 4 * 4);
        bytes
    }

    fn one_wav_album(s: &FakeServer, syncer: &Syncer) {
        s.reply("getAlbum", &ok(r#""album":{"id":"al1","song":[{"id":"w1","title":"One","suffix":"wav"}]}"#));
        syncer.db.lock().unwrap().add_item("album", "al1", "Tones", None, None).unwrap();
    }

    fn damaged(syncer: &Syncer) -> Vec<(String, f64)> {
        let db = syncer.db.lock().unwrap();
        db.damaged_songs().unwrap().into_iter().map(|(s, d)| (s.song.id, d)).collect()
    }

    #[test]
    fn damaged_song_is_replaced_once_the_server_has_fixed_it() {
        let (s, syncer, dir) = setup();
        one_wav_album(&s, &syncer);
        s.file("stream", &["id=w1"], &tone_wav(&dir, 0.7), "audio/wav");
        syncer.run().unwrap();
        assert_eq!(damaged(&syncer).len(), 1, "the 70% file is listed as damaged");

        // Fixed on the server. A sync within a day of the download doesn't
        // fetch it again.
        let good = tone_wav(&dir, 1.0);
        s.file("stream", &["id=w1"], &good, "audio/wav");
        assert_eq!(syncer.run().unwrap(), "Everything is up to date");
        assert_eq!(s.count("stream"), 1);

        // A day later it does, and keeps the good copy.
        syncer.db.lock().unwrap().age_song("w1", RECHECK_EVERY + 1).unwrap();
        assert_eq!(syncer.run().unwrap(), "Replaced 1 song that the server has fixed");
        assert_eq!(s.count("stream"), 2);
        assert!(damaged(&syncer).is_empty());
        let song = syncer.db.lock().unwrap().song("w1").unwrap().unwrap();
        assert_eq!(std::fs::read(dir.0.join(song.local_file.unwrap())).unwrap(), good);
        assert_eq!(song.local_bytes, Some(good.len() as i64));
        assert!(syncer.db.lock().unwrap().analysis("w1").unwrap().is_some(), "measured again");
        let names: Vec<_> = std::fs::read_dir(dir.0.join("music")).unwrap().flatten().map(|e| e.file_name()).collect();
        assert_eq!(names, vec![std::ffi::OsString::from("w1.wav")], "no temporary copies left");

        // No longer damaged, so never fetched again.
        syncer.db.lock().unwrap().age_song("w1", RECHECK_EVERY + 1).unwrap();
        syncer.run().unwrap();
        assert_eq!(s.count("stream"), 2);
    }

    #[test]
    fn still_damaged_copy_is_kept_and_checked_again_a_day_later() {
        let (s, syncer, dir) = setup();
        one_wav_album(&s, &syncer);
        let damaged_copy = tone_wav(&dir, 0.7);
        s.file("stream", &["id=w1"], &damaged_copy, "audio/wav");
        syncer.run().unwrap();
        syncer.db.lock().unwrap().age_song("w1", RECHECK_EVERY + 1).unwrap();
        // The server now has a copy that's worse: keep the one we have.
        s.file("stream", &["id=w1"], &tone_wav(&dir, 0.6), "audio/wav");
        assert_eq!(syncer.run().unwrap(), "Everything is up to date");
        assert_eq!(s.count("stream"), 2);
        let song = syncer.db.lock().unwrap().song("w1").unwrap().unwrap();
        assert_eq!(std::fs::read(dir.0.join(song.local_file.unwrap())).unwrap(), damaged_copy);
        let (_, decoded) = damaged(&syncer)[0];
        assert!((decoded - 0.7).abs() < 0.02, "still the 70% copy's figure, {decoded}");
        let names: Vec<_> = std::fs::read_dir(dir.0.join("music")).unwrap().flatten().map(|e| e.file_name()).collect();
        assert_eq!(names.len(), 1, "the worse copy is thrown away: {names:?}");

        // Checked, so it waits another day...
        syncer.run().unwrap();
        assert_eq!(s.count("stream"), 2);
        // ...and then is fetched again.
        syncer.db.lock().unwrap().age_song("w1", RECHECK_EVERY + 1).unwrap();
        syncer.run().unwrap();
        assert_eq!(s.count("stream"), 3);
    }

    #[test]
    fn recheck_that_cannot_be_fetched_is_tried_at_the_next_sync() {
        let (s, syncer, dir) = setup();
        one_wav_album(&s, &syncer);
        s.file("stream", &["id=w1"], &tone_wav(&dir, 0.7), "audio/wav");
        syncer.run().unwrap();
        syncer.db.lock().unwrap().age_song("w1", RECHECK_EVERY + 1).unwrap();
        s.reply_when("stream", &["id=w1"], ""); // an empty reply: the fetch fails
        syncer.run().unwrap();
        s.file("stream", &["id=w1"], &tone_wav(&dir, 1.0), "audio/wav");
        assert_eq!(syncer.run().unwrap(), "Replaced 1 song that the server has fixed");
        assert!(damaged(&syncer).is_empty());
    }

    #[test]
    fn outcome_wording() {
        assert_eq!(outcome(0, 0, 0), "Everything is up to date");
        assert_eq!(outcome(1, 0, 0), "Downloaded 1 song");
        assert_eq!(outcome(2, 1, 0), "Downloaded 2, 1 couldn't be fetched");
        assert_eq!(outcome(0, 0, 2), "Replaced 2 songs that the server has fixed");
        assert_eq!(outcome(3, 0, 1), "Downloaded 3 songs, replaced 1 song that the server has fixed");
    }

    #[test]
    fn requests_and_names() {
        let ogg = Song { id: "x".into(), suffix: Some("OGG".into()), ..Default::default() };
        let flac = Song { id: "y".into(), suffix: Some("flac".into()), ..Default::default() };
        assert_eq!(stream_request(&ogg, 0), (Some("mp3"), 320));
        assert_eq!(stream_request(&flac, 0), (Some("raw"), 0));
        assert_eq!(stream_request(&flac, 192), (None, 192));
        assert_eq!(extension(Some("audio/mpeg"), None, Some("flac")), "mp3");
        assert_eq!(extension(None, Some("raw"), Some("FLAC")), "flac");
        assert_eq!(file_stem("al/1 2"), "al_2f1_202");
    }
}
