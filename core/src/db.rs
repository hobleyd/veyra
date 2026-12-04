//! The phone's own library: what is set to sync, the songs that belong to it,
//! where their files are, and a few settings. File paths are stored relative
//! to the data directory, because iOS moves the app's container when the app
//! is updated.

use crate::error::Result;
use crate::model::Song;
use crate::smart::SmartRule;
use rusqlite::{params, Connection, OptionalExtension, Row};
use serde::Serialize;

const SCHEMA: &str = r#"
pragma journal_mode = wal;
pragma foreign_keys = on;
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
"#;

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
    pub conn: Connection,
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
        conn.execute_batch(SCHEMA)?;
        let db = Db { conn };
        if db.setting("presets")?.is_none() {
            for (name, rule) in PRESETS {
                db.conn.execute("insert into smart_lists(name, rule, preset) values (?, ?, 1)", params![name, rule])?;
            }
            db.set_setting("presets", "1")?;
        }
        Ok(db)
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

    // ---- items -------------------------------------------------------------

    /// Adds something to sync, or returns the existing one.
    pub fn add_item(
        &self,
        kind: &str,
        reference: &str,
        name: &str,
        subtitle: Option<&str>,
        cover_art: Option<&str>,
    ) -> Result<i64> {
        self.conn.execute(
            "insert into items(kind, ref, name, subtitle, cover_art, added_at) values (?, ?, ?, ?, ?, ?)
             on conflict(kind, ref) do update set name = excluded.name,
                 subtitle = coalesce(excluded.subtitle, subtitle), cover_art = coalesce(excluded.cover_art, cover_art)",
            params![kind, reference, name, subtitle, cover_art, now()],
        )?;
        Ok(self.conn.query_row("select id from items where kind = ? and ref = ?", [kind, reference], |r| r.get(0))?)
    }

    pub fn remove_item(&self, id: i64) -> Result<()> {
        self.conn.execute("delete from items where id = ?", [id])?;
        Ok(())
    }

    pub fn item_id(&self, kind: &str, reference: &str) -> Result<Option<i64>> {
        Ok(self
            .conn
            .query_row("select id from items where kind = ? and ref = ?", [kind, reference], |r| r.get(0))
            .optional()?)
    }

    pub fn items(&self, kind: Option<&str>) -> Result<Vec<Item>> {
        let mut st = self.conn.prepare(
            "select i.id, i.kind, i.ref, i.name, i.subtitle,
                    -- Smart lists have no cover of their own: use their first song's.
                    coalesce(i.cover_art, (select s2.cover_art from item_songs x2 join songs s2 on s2.id = x2.song_id
                                           where x2.item_id = i.id and s2.cover_art is not null
                                           order by x2.position limit 1)),
                    i.added_at, i.synced_at, i.error,
                    count(x.song_id), count(s.local_file), coalesce(sum(s.local_bytes), 0)
             from items i
             left join item_songs x on x.item_id = i.id
             left join songs s on s.id = x.song_id
             where ?1 is null or i.kind = ?1
             group by i.id
             order by i.name collate nocase",
        )?;
        let rows = st.query_map([kind], |r| {
            Ok(Item {
                id: r.get(0)?,
                kind: r.get(1)?,
                reference: r.get(2)?,
                name: r.get(3)?,
                subtitle: r.get(4)?,
                cover_art: r.get(5)?,
                added_at: r.get(6)?,
                synced_at: r.get(7)?,
                error: r.get(8)?,
                song_count: r.get(9)?,
                downloaded: r.get(10)?,
                bytes: r.get(11)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn item(&self, id: i64) -> Result<Option<Item>> {
        Ok(self.items(None)?.into_iter().find(|i| i.id == id))
    }

    /// Replaces an item's songs after it was looked up on the server.
    pub fn set_item_songs(&mut self, item_id: i64, songs: &[Song]) -> Result<()> {
        let tx = self.conn.transaction()?;
        for s in songs {
            tx.execute(
                "insert into songs(id, title, album, album_id, artist, artist_id, track, disc, year, genre,
                                   duration, bit_rate, suffix, content_type, size, cover_art)
                 values (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
                 on conflict(id) do update set title = ?2, album = ?3, album_id = ?4, artist = ?5, artist_id = ?6,
                     track = ?7, disc = ?8, year = ?9, genre = ?10, duration = ?11, bit_rate = ?12, suffix = ?13,
                     content_type = ?14, size = ?15, cover_art = ?16",
                params![
                    s.id, s.title, s.album, s.album_id, s.artist, s.artist_id, s.track, s.disc_number, s.year,
                    s.genre, s.duration, s.bit_rate, s.suffix, s.content_type, s.size, s.cover_art
                ],
            )?;
        }
        tx.execute("delete from item_songs where item_id = ?", [item_id])?;
        {
            let mut ins = tx.prepare("insert into item_songs(item_id, position, song_id) values (?, ?, ?)")?;
            // A playlist may hold a song twice; both entries are kept (one file).
            for (pos, s) in songs.iter().enumerate() {
                ins.execute(params![item_id, pos as i64, s.id])?;
            }
        }
        tx.execute("update items set synced_at = ?, error = null where id = ?", params![now(), item_id])?;
        tx.commit()?;
        Ok(())
    }

    pub fn set_item_error(&self, item_id: i64, error: &str) -> Result<()> {
        self.conn.execute("update items set error = ? where id = ?", params![error, item_id])?;
        Ok(())
    }

    // ---- songs -------------------------------------------------------------

    /// Songs some item wants that have no file yet, in item order.
    pub fn wanted_songs(&self) -> Result<Vec<Song>> {
        let mut st = self.conn.prepare(&format!(
            "select {SONG_COLS} from songs s
             where s.local_file is null and s.id in (select song_id from item_songs)
             order by (select min(x.item_id * 100000 + x.position) from item_songs x where x.song_id = s.id)"
        ))?;
        let rows = st.query_map([], song_row)?;
        Ok(rows.map(|r| r.map(|s| s.song)).collect::<rusqlite::Result<_>>()?)
    }

    pub fn mark_downloaded(&self, id: &str, local_file: &str, bytes: i64, content_type: Option<&str>) -> Result<()> {
        self.conn.execute(
            "update songs set local_file = ?, local_bytes = ?, downloaded_at = ?,
                 content_type = coalesce(?, content_type) where id = ?",
            params![local_file, bytes, now(), content_type, id],
        )?;
        Ok(())
    }

    pub fn clear_local_file(&self, id: &str) -> Result<()> {
        self.conn
            .execute("update songs set local_file = null, local_bytes = null, downloaded_at = null where id = ?", [id])?;
        Ok(())
    }

    /// (id, local file) of every song that has a file.
    pub fn local_files(&self) -> Result<Vec<(String, String)>> {
        let mut st = self.conn.prepare("select id, local_file from songs where local_file is not null")?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Deletes songs no item wants any more, returning their files.
    pub fn remove_orphans(&self) -> Result<Vec<String>> {
        let mut st = self.conn.prepare(
            "select local_file from songs where id not in (select song_id from item_songs) and local_file is not null",
        )?;
        let files = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
        self.conn.execute("delete from songs where id not in (select song_id from item_songs)", [])?;
        Ok(files)
    }

    pub fn song(&self, id: &str) -> Result<Option<LocalSong>> {
        Ok(self
            .conn
            .query_row(&format!("select {SONG_COLS} from songs s where s.id = ?"), [id], song_row)
            .optional()?)
    }

    fn songs_where(&self, clause: &str, params: impl rusqlite::Params, order: &str) -> Result<Vec<LocalSong>> {
        let mut st = self.conn.prepare(&format!(
            "select {SONG_COLS} from songs s where s.local_file is not null and ({clause}) order by {order}"
        ))?;
        let rows = st.query_map(params, song_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    const ALBUM_ORDER: &'static str = "coalesce(s.disc, 1), coalesce(s.track, 0), s.title collate nocase";

    pub fn downloaded_songs(&self) -> Result<Vec<LocalSong>> {
        self.songs_where(
            "1",
            [],
            "s.artist collate nocase, s.year, s.album collate nocase, coalesce(s.disc, 1), coalesce(s.track, 0)",
        )
    }

    pub fn album_songs(&self, album_id: &str) -> Result<Vec<LocalSong>> {
        self.songs_where("coalesce(s.album_id, s.album) = ?", [album_id], Self::ALBUM_ORDER)
    }

    /// An item's songs in its own order, including ones still downloading
    /// (they have no local file yet) when `all` is set.
    pub fn item_songs(&self, item_id: i64, all: bool) -> Result<Vec<LocalSong>> {
        let mut st = self.conn.prepare(&format!(
            "select {SONG_COLS} from item_songs x join songs s on s.id = x.song_id
             where x.item_id = ? and (? or s.local_file is not null) order by x.position"
        ))?;
        let rows = st.query_map(params![item_id, all], song_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn albums(&self, artist_id: Option<&str>) -> Result<Vec<LocalAlbum>> {
        let mut st = self.conn.prepare(
            "select coalesce(s.album_id, s.album), coalesce(max(s.album), 'Unknown album'), max(s.artist),
                    max(s.artist_id), max(s.year), max(s.cover_art), count(*)
             from songs s where s.local_file is not null and (?1 is null or coalesce(s.artist_id, s.artist) = ?1)
             group by coalesce(s.album_id, s.album)
             order by case when ?1 is null then max(s.album) else max(s.year) end collate nocase, max(s.album) collate nocase",
        )?;
        let rows = st.query_map([artist_id], |r| {
            Ok(LocalAlbum {
                id: r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                name: r.get(1)?,
                artist: r.get(2)?,
                artist_id: r.get(3)?,
                year: r.get(4)?,
                cover_art: r.get(5)?,
                song_count: r.get(6)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn artists(&self) -> Result<Vec<LocalArtist>> {
        let mut st = self.conn.prepare(
            "select coalesce(s.artist_id, s.artist), coalesce(max(s.artist), 'Unknown artist'),
                    count(distinct coalesce(s.album_id, s.album)), count(*), max(s.cover_art)
             from songs s where s.local_file is not null
             group by coalesce(s.artist_id, s.artist)
             order by max(s.artist) collate nocase",
        )?;
        let rows = st.query_map([], |r| {
            Ok(LocalArtist {
                id: r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                name: r.get(1)?,
                album_count: r.get(2)?,
                song_count: r.get(3)?,
                cover_art: r.get(4)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Songs by an artist, for when the artist row had no id.
    pub fn artist_songs(&self, artist_id: &str) -> Result<Vec<LocalSong>> {
        self.songs_where(
            "coalesce(s.artist_id, s.artist) = ?",
            [artist_id],
            "s.year, s.album collate nocase, coalesce(s.disc, 1), coalesce(s.track, 0)",
        )
    }

    /// (songs downloaded, bytes on disk, songs still to fetch)
    pub fn storage(&self) -> Result<(i64, i64, i64)> {
        Ok(self.conn.query_row(
            "select count(local_file), coalesce(sum(local_bytes), 0),
                    (select count(*) from songs where local_file is null and id in (select song_id from item_songs))
             from songs",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )?)
    }

    // ---- covers ------------------------------------------------------------

    pub fn cover(&self, id: &str) -> Result<Option<String>> {
        Ok(self.conn.query_row("select local_file from covers where id = ?", [id], |r| r.get(0)).optional()?)
    }

    pub fn set_cover(&self, id: &str, local_file: &str) -> Result<()> {
        self.conn.execute("insert or replace into covers(id, local_file) values (?, ?)", [id, local_file])?;
        Ok(())
    }

    /// Cover art ids that synced songs and items use but that have no file.
    pub fn wanted_covers(&self) -> Result<Vec<String>> {
        let mut st = self.conn.prepare(
            "select distinct c from (
                 select s.cover_art c from songs s where s.id in (select song_id from item_songs)
                 union select cover_art from items
             ) where c is not null and c not in (select id from covers)",
        )?;
        let rows = st.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Deletes covers nothing uses any more, returning their files.
    pub fn remove_orphan_covers(&self) -> Result<Vec<String>> {
        let used = "select cover_art from songs where cover_art is not null
                    union select cover_art from items where cover_art is not null";
        let mut st = self.conn.prepare(&format!("select local_file from covers where id not in ({used})"))?;
        let files = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
        self.conn.execute(&format!("delete from covers where id not in ({used})"), [])?;
        Ok(files)
    }

    // ---- smart lists -------------------------------------------------------

    pub fn smart_lists(&self) -> Result<Vec<SmartList>> {
        let mut st = self.conn.prepare("select id, name, rule, preset from smart_lists order by preset desc, id")?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, String>(2)?, r.get(3)?)))?;
        let mut out = Vec::new();
        for row in rows {
            let (id, name, rule, preset) = row?;
            if let Ok(rule) = serde_json::from_str(&rule) {
                out.push(SmartList { id, name, rule, preset });
            }
        }
        Ok(out)
    }

    pub fn smart_list(&self, id: i64) -> Result<Option<SmartList>> {
        Ok(self.smart_lists()?.into_iter().find(|s| s.id == id))
    }

    pub fn save_smart_list(&self, id: Option<i64>, name: &str, rule: &SmartRule) -> Result<i64> {
        let json = serde_json::to_string(rule)?;
        match id {
            Some(id) => {
                self.conn.execute("update smart_lists set name = ?, rule = ? where id = ?", params![name, json, id])?;
                self.conn.execute(
                    "update items set name = ? where kind = 'smart' and ref = ?",
                    params![name, id.to_string()],
                )?;
                Ok(id)
            }
            None => {
                self.conn.execute("insert into smart_lists(name, rule) values (?, ?)", params![name, json])?;
                Ok(self.conn.last_insert_rowid())
            }
        }
    }

    pub fn delete_smart_list(&self, id: i64) -> Result<()> {
        self.conn.execute("delete from items where kind = 'smart' and ref = ?", [id.to_string()])?;
        self.conn.execute("delete from smart_lists where id = ?", [id])?;
        Ok(())
    }

    // ---- scrobbles ---------------------------------------------------------

    pub fn queue_scrobble(&self, song_id: &str, time_ms: i64) -> Result<()> {
        self.conn.execute("insert into scrobbles(song_id, time_ms) values (?, ?)", params![song_id, time_ms])?;
        Ok(())
    }

    pub fn scrobbles(&self) -> Result<Vec<(i64, String, i64)>> {
        let mut st = self.conn.prepare("select id, song_id, time_ms from scrobbles order by id limit 500")?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn delete_scrobble(&self, id: i64) -> Result<()> {
        self.conn.execute("delete from scrobbles where id = ?", [id])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: &str, album: &str) -> Song {
        Song {
            id: id.into(),
            title: format!("Song {id}"),
            album: Some(album.into()),
            album_id: Some(format!("al-{album}")),
            artist: Some("Blondie".into()),
            artist_id: Some("ar-1".into()),
            ..Default::default()
        }
    }

    #[test]
    fn presets_are_seeded_once() {
        let db = Db::memory().unwrap();
        let n = db.smart_lists().unwrap().len();
        assert_eq!(n, PRESETS.len());
        assert!(db.smart_lists().unwrap().iter().any(|s| s.name == "80s" && s.rule.from_year == Some(1980)));
    }

    #[test]
    fn items_count_their_songs_and_orphans_go() {
        let mut db = Db::memory().unwrap();
        let a = db.add_item("album", "al-x", "X", None, None).unwrap();
        let b = db.add_item("playlist", "p1", "Mix", None, None).unwrap();
        assert_eq!(db.add_item("album", "al-x", "X", None, None).unwrap(), a);
        db.set_item_songs(a, &[song("1", "x"), song("2", "x")]).unwrap();
        db.set_item_songs(b, &[song("2", "x"), song("3", "y")]).unwrap();
        db.mark_downloaded("2", "music/2.mp3", 100, Some("audio/mpeg")).unwrap();

        let items = db.items(None).unwrap();
        let x = items.iter().find(|i| i.id == a).unwrap();
        assert_eq!((x.song_count, x.downloaded, x.bytes), (2, 1, 100));
        assert_eq!(db.wanted_songs().unwrap().iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["1", "3"]);

        db.remove_item(b).unwrap();
        assert!(db.remove_orphans().unwrap().is_empty()); // 3 had no file
        assert!(db.song("3").unwrap().is_none());
        assert!(db.song("2").unwrap().is_some()); // album still wants it

        db.remove_item(a).unwrap();
        assert_eq!(db.remove_orphans().unwrap(), ["music/2.mp3"]);
    }

    #[test]
    fn artist_without_id_still_lists_albums() {
        let mut db = Db::memory().unwrap();
        let a = db.add_item("album", "al-x", "X", None, None).unwrap();
        let mut s = song("1", "x");
        s.artist_id = None;
        db.set_item_songs(a, &[s]).unwrap();
        db.mark_downloaded("1", "music/1.mp3", 10, None).unwrap();
        let artist = &db.artists().unwrap()[0];
        assert_eq!(artist.id, "Blondie");
        assert_eq!(db.albums(Some(&artist.id)).unwrap().len(), 1);
    }

    #[test]
    fn library_groups_downloaded_songs() {
        let mut db = Db::memory().unwrap();
        let a = db.add_item("artist", "ar-1", "Blondie", None, None).unwrap();
        db.set_item_songs(a, &[song("1", "x"), song("2", "x"), song("3", "y")]).unwrap();
        for id in ["1", "2", "3"] {
            db.mark_downloaded(id, &format!("music/{id}.mp3"), 10, None).unwrap();
        }
        let albums = db.albums(None).unwrap();
        assert_eq!(albums.len(), 2);
        assert_eq!(albums[0].song_count, 2);
        let artists = db.artists().unwrap();
        assert_eq!((artists[0].album_count, artists[0].song_count), (2, 3));
        assert_eq!(db.album_songs("al-x").unwrap().len(), 2);
        assert_eq!(db.storage().unwrap(), (3, 30, 0));
    }
}
