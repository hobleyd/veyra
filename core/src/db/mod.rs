//! The phone's own library: what is set to sync, the songs that belong to it,
//! where their files are, loudness analysis, shuffle cycles and a few
//! settings. File paths are stored relative to the data directory, because
//! iOS moves the app's container when the app is updated.
//!
//! The schema grows by numbered migrations (`MIGRATIONS`), tracked in
//! SQLite's `user_version`, so a phone updating from any earlier version
//! catches up in order.

mod analysis;
mod covers;
mod cycles;
mod items;
mod lyrics;
mod relink;
mod scrobbles;
mod smart;
mod songs;
#[cfg(test)]
mod tests;

pub use analysis::SongAnalysis;
pub use lyrics::SongLyrics;
pub use relink::server_key;

use crate::error::Result;
use crate::model::Song;
use crate::smart::SmartRule;
use rusqlite::{params, Connection, OptionalExtension, Row};
use serde::Serialize;

/// Each entry upgrades the schema by one version. Never edit one that has
/// shipped; add another.
const MIGRATIONS: &[&str] = &[
    // 1: the first schema. (Libraries from before migrations already have
    // these tables, hence "if not exists".)
    r#"
create table if not exists settings(key text primary key, value text not null);
create table if not exists songs(
    id text primary key,
    title text not null,
    album text, album_id text, artist text, artist_id text,
    track integer, disc integer, year integer, genre text,
    duration integer, bit_rate integer, suffix text, content_type text,
    size integer, cover_art text,
    local_file text, local_bytes integer, downloaded_at integer
);
create index if not exists songs_album on songs(album_id);
create index if not exists songs_artist on songs(artist_id);
create table if not exists items(
    id integer primary key,
    kind text not null,
    ref text not null,
    name text not null,
    subtitle text,
    cover_art text,
    added_at integer not null,
    synced_at integer,
    error text,
    unique(kind, ref)
);
create table if not exists item_songs(
    item_id integer not null references items(id) on delete cascade,
    position integer not null,
    song_id text not null,
    primary key(item_id, position)
);
create index if not exists item_songs_song on item_songs(song_id);
create table if not exists smart_lists(
    id integer primary key,
    name text not null,
    rule text not null,
    preset integer not null default 0
);
create table if not exists covers(id text primary key, local_file text not null);
create table if not exists scrobbles(id integer primary key, song_id text not null, time_ms integer not null);
"#,
    // 2: loudness and waveform analysis, and shuffle cycles.
    r#"
alter table songs add column loudness real;
alter table songs add column peak real;
alter table songs add column gain_db real;
alter table songs add column waveform blob;
-- null: not analysed yet; 1: done; 0: couldn't be analysed (not retried
-- until the file is downloaded again).
alter table songs add column analyzed integer;
create table play_cycles(
    collection text not null,
    song_id text not null,
    played_at integer not null,
    primary key(collection, song_id)
);
create table cycle_last(collection text primary key, song_id text not null);
"#,
    // 3: how much of a damaged file could be decoded (null: all of it).
    r#"
alter table songs add column decoded real;
-- Retry songs that failed under the stricter rule before this.
update songs set analyzed = null where analyzed = 0;
"#,
    // 4: waveforms are now the level (dB RMS) of each slice, not its peak:
    // measure again.
    r#"
update songs set analyzed = null, waveform = null where analyzed is not null;
"#,
    // 5: when a damaged song was last downloaded again to see whether the
    // server's copy has been replaced.
    r#"
alter table songs add column rechecked_at integer;
"#,
    // 6: the server each item was last found on, whose id its ref is (as
    // `server_key` writes it).
    r#"
alter table items add column server text;
update items set server = (select lower(rtrim(trim(value), '/')) from settings where key = 'url');
"#,
];

/// Smart lists every new library starts with. Genre ones depend on how the
/// music is tagged, so those are made from the server's genre list instead.
const PRESETS: &[(&str, &str)] = &[
    ("60s", r#"{"fromYear":1960,"toYear":1969,"limit":500}"#),
    ("70s", r#"{"fromYear":1970,"toYear":1979,"limit":500}"#),
    ("80s", r#"{"fromYear":1980,"toYear":1989,"limit":500}"#),
    ("90s", r#"{"fromYear":1990,"toYear":1999,"limit":500}"#),
    ("2000s", r#"{"fromYear":2000,"toYear":2009,"limit":500}"#),
    ("2010s", r#"{"fromYear":2010,"toYear":2019,"limit":500}"#),
    ("Recently added", r#"{"list":"newest","limit":300}"#),
    ("Most played", r#"{"list":"frequent","limit":300}"#),
    ("Starred", r#"{"list":"starred","limit":1000}"#),
];

pub struct Db {
    conn: Connection,
}

/// Something set to sync: an album, artist, playlist or smart list.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: i64,
    pub kind: String,
    #[serde(rename = "ref")]
    pub reference: String,
    pub name: String,
    pub subtitle: Option<String>,
    pub cover_art: Option<String>,
    pub added_at: i64,
    pub synced_at: Option<i64>,
    pub error: Option<String>,
    /// The server `reference` is from. None: not known.
    #[serde(skip)]
    pub server: Option<String>,
    pub song_count: i64,
    pub downloaded: i64,
    pub bytes: i64,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SmartList {
    pub id: i64,
    pub name: String,
    pub rule: SmartRule,
    pub preset: bool,
}

/// A song as the app's library sees it.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LocalSong {
    #[serde(flatten)]
    pub song: Song,
    /// Relative to the data directory; the API layer makes it absolute.
    #[serde(skip)]
    pub local_file: Option<String>,
    pub local_bytes: Option<i64>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LocalAlbum {
    pub id: String,
    pub name: String,
    pub artist: Option<String>,
    pub artist_id: Option<String>,
    pub year: Option<i64>,
    pub cover_art: Option<String>,
    pub song_count: i64,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LocalArtist {
    pub id: String,
    pub name: String,
    pub album_count: i64,
    pub song_count: i64,
    pub cover_art: Option<String>,
}

const SONG_COLS: &str = "s.id, s.title, s.album, s.album_id, s.artist, s.artist_id, s.track, s.disc, s.year, \
    s.genre, s.duration, s.bit_rate, s.suffix, s.content_type, s.size, s.cover_art, s.local_file, s.local_bytes";

fn song_row(r: &Row) -> rusqlite::Result<LocalSong> {
    Ok(LocalSong {
        song: Song {
            id: r.get(0)?,
            title: r.get(1)?,
            album: r.get(2)?,
            album_id: r.get(3)?,
            artist: r.get(4)?,
            artist_id: r.get(5)?,
            track: r.get(6)?,
            disc_number: r.get(7)?,
            year: r.get(8)?,
            genre: r.get(9)?,
            duration: r.get(10)?,
            bit_rate: r.get(11)?,
            suffix: r.get(12)?,
            content_type: r.get(13)?,
            size: r.get(14)?,
            cover_art: r.get(15)?,
            is_dir: false,
            is_video: false,
        },
        local_file: r.get(16)?,
        local_bytes: r.get(17)?,
    })
}

pub fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

impl Db {
    pub fn open(path: &std::path::Path) -> Result<Db> {
        Self::init(Connection::open(path)?)
    }

    pub fn memory() -> Result<Db> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> Result<Db> {
        conn.execute_batch("pragma journal_mode = wal; pragma foreign_keys = on;")?;
        let mut db = Db { conn };
        db.migrate()?;
        db.create_lyrics()?;
        if db.setting("presets")?.is_none() {
            for (name, rule) in PRESETS {
                db.conn.execute("insert into smart_lists(name, rule, preset) values (?, ?, 1)", params![name, rule])?;
            }
            db.set_setting("presets", "1")?;
        }
        Ok(db)
    }

    /// Brings the schema up to date, one migration at a time, each in its
    /// own transaction.
    fn migrate(&mut self) -> Result<()> {
        let current: usize = self.conn.query_row("pragma user_version", [], |r| r.get::<_, i64>(0))? as usize;
        for (i, sql) in MIGRATIONS.iter().enumerate().skip(current) {
            let tx = self.conn.transaction()?;
            tx.execute_batch(sql)?;
            tx.execute_batch(&format!("pragma user_version = {}", i + 1))?;
            tx.commit()?;
        }
        Ok(())
    }

    pub fn schema_version(&self) -> Result<i64> {
        Ok(self.conn.query_row("pragma user_version", [], |r| r.get(0))?)
    }

    pub fn setting(&self, key: &str) -> Result<Option<String>> {
        Ok(self
            .conn
            .query_row("select value from settings where key = ?", [key], |r| r.get(0))
            .optional()?)
    }

    pub fn set_setting(&self, key: &str, value: &str) -> Result<()> {
        self.conn.execute(
            "insert into settings(key, value) values (?1, ?2) on conflict(key) do update set value = ?2",
            [key, value],
        )?;
        Ok(())
    }

    /// Whether songs are levelled to the same loudness (on unless turned off).
    pub fn levelling(&self) -> bool {
        self.setting("levelling").ok().flatten().as_deref() != Some("0")
    }

    /// The download bitrate cap (kbps), 0 for the original files.
    pub fn max_bitrate(&self) -> u32 {
        self.setting("max_bitrate").ok().flatten().and_then(|v| v.parse().ok()).unwrap_or(0)
    }
}
