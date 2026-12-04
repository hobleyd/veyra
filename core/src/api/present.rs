//! Turning library objects into what the app is sent: where to play a song
//! from, cover art locations, and whether something is set to sync.

use super::Core;
use crate::db::LocalSong;
use crate::model::Song;
use crate::sync;
use serde_json::{json, Value};

impl Core {
    /// `rel` (relative to the data directory) as an absolute path.
    pub(super) fn abs(&self, rel: &Option<String>) -> Option<String> {
        rel.as_ref().map(|r| self.data_dir.join(r).to_string_lossy().into_owned())
    }

    pub(super) fn cover_path(&self, id: &Option<String>) -> Option<String> {
        let id = id.as_ref()?;
        let rel = self.db().cover(id).ok().flatten();
        self.abs(&rel)
    }

    /// A song for the app: where to play it from (the file if it has been
    /// downloaded, otherwise a stream URL) and its cover.
    pub(super) fn song_out(&self, s: &Song, local: Option<&LocalSong>) -> Value {
        let mut v = serde_json::to_value(s).unwrap_or(Value::Null);
        let local_file = match local {
            Some(l) => l.local_file.clone(),
            None => self.db().song(&s.id).ok().flatten().and_then(|l| l.local_file),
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

    pub(super) fn songs_out(&self, songs: &[Song]) -> Value {
        Value::Array(songs.iter().map(|s| self.song_out(s, None)).collect())
    }

    pub(super) fn local_out(&self, songs: &[LocalSong]) -> Value {
        Value::Array(songs.iter().map(|s| self.song_out(&s.song, Some(s))).collect())
    }

    /// Adds `coverUrl` (and `coverPath` if downloaded) to anything with a
    /// `coverArt`, and `synced` (the item id) where it is set to sync.
    pub(super) fn decorate(&self, mut v: Value, kind: Option<&str>) -> Value {
        let client = self.client.read().unwrap().clone();
        let fix = |o: &mut serde_json::Map<String, Value>| {
            if let Some(art) = o.get("coverArt").and_then(Value::as_str).map(str::to_string) {
                if let Some(c) = &client {
                    o.insert("coverUrl".into(), json!(c.cover_url(&art, 600)));
                }
                o.insert("coverPath".into(), json!(self.cover_path(&Some(art))));
            }
            if let (Some(kind), Some(id)) = (kind, o.get("id").and_then(Value::as_str)) {
                let synced = self.db().item_id(kind, id).ok().flatten();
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

    /// Serialises `value` and decorates it.
    pub(super) fn present<T: serde::Serialize>(&self, value: T, kind: Option<&str>) -> crate::error::Result<Value> {
        Ok(self.decorate(serde_json::to_value(value)?, kind))
    }
}
