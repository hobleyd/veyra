//! Songs and their files, and the phone's library views of them.

use super::{now, song_row, Db, LocalAlbum, LocalArtist, LocalSong, SONG_COLS};
use crate::error::Result;
use crate::model::Song;
use rusqlite::{params, OptionalExtension};

impl Db {

    /// Songs some item wants that have no file yet, in item order. Items not
    /// found on this server are left out: it doesn't know their songs.
    pub fn wanted_songs(&self) -> Result<Vec<Song>> {
        let mut st = self.conn.prepare(&format!(
            "select {SONG_COLS} from songs s
             where s.local_file is null and s.id in (
                 select x.song_id from item_songs x join items i on i.id = x.item_id
                 where ?1 is null or i.server is null or i.server = ?1)
             order by (select min(x.item_id * 100000 + x.position) from item_songs x where x.song_id = s.id)"
        ))?;
        let rows = st.query_map([self.server()?], song_row)?;
        Ok(rows.map(|r| r.map(|s| s.song)).collect::<rusqlite::Result<_>>()?)
    }

    pub fn mark_downloaded(&self, id: &str, local_file: &str, bytes: i64, content_type: Option<&str>) -> Result<()> {
        self.conn.execute(
            "update songs set local_file = ?, local_bytes = ?, downloaded_at = ?,
                 content_type = coalesce(?, content_type),
                 -- A new file needs measuring again.
                 analyzed = null, loudness = null, peak = null, gain_db = null, waveform = null, decoded = null
             where id = ?",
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
}
