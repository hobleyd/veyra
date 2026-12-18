//! Loudness and waveform analysis results, per song.

use super::Db;
use crate::analysis::Analysis;
use crate::error::Result;
use rusqlite::{params, OptionalExtension};
use serde::Serialize;

/// What the player needs to level a song and draw its waveform.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SongAnalysis {
    pub gain_db: f64,
    pub loudness: f64,
    pub peak: f64,
    pub waveform: Vec<u8>,
}

impl Db {
    /// (id, local file) of downloaded songs not analysed yet.
    pub fn songs_to_analyze(&self) -> Result<Vec<(String, String)>> {
        let mut st = self.conn.prepare(
            "select id, local_file from songs where local_file is not null and analyzed is null
             order by downloaded_at",
        )?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn set_analysis(&self, id: &str, a: &Analysis) -> Result<()> {
        // -inf (silence) can't be stored as REAL; it has no meaning beyond
        // "no gain" anyway.
        let loudness = if a.loudness.is_finite() { a.loudness } else { -70.0 };
        self.conn.execute(
            "update songs set loudness = ?, peak = ?, gain_db = ?, waveform = ?, analyzed = 1, decoded = ? where id = ?",
            params![loudness, a.peak, a.gain_db, a.waveform, (a.decoded < 0.99).then_some(a.decoded), id],
        )?;
        Ok(())
    }

    /// Records that a song couldn't be analysed, so it isn't tried again at
    /// every sync (only once its file is downloaded again).
    pub fn set_analysis_failed(&self, id: &str) -> Result<()> {
        self.conn.execute("update songs set analyzed = 0, decoded = 0 where id = ?", [id])?;
        Ok(())
    }

    /// Downloaded songs whose files are damaged, with how much of each
    /// decodes (0 = none), worst first.
    pub fn damaged_songs(&self) -> Result<Vec<(crate::db::LocalSong, f64)>> {
        let mut st = self.conn.prepare(&format!(
            "select {}, s.decoded from songs s where s.local_file is not null and s.decoded is not null
             order by s.decoded, s.artist collate nocase",
            super::SONG_COLS
        ))?;
        let rows = st.query_map([], |r| Ok((super::song_row(r)?, r.get::<_, f64>(18)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Damaged songs some item still wants, worst first, with how much of
    /// each decodes: the ones to download again in case the file has been
    /// replaced on the server. The server can't say a file changed (a
    /// replacement keeps its id, and often its size and length), so each is
    /// fetched again at most once every `every` seconds, counted from its
    /// last check or, failing that, its download.
    pub fn damaged_to_recheck(&self, every: i64) -> Result<Vec<(crate::db::LocalSong, f64)>> {
        let mut st = self.conn.prepare(&format!(
            "select {}, s.decoded from songs s
             where s.local_file is not null and s.decoded is not null
               and s.id in (select song_id from item_songs)
               and coalesce(s.rechecked_at, s.downloaded_at, 0) <= ?
             order by s.decoded, s.id",
            super::SONG_COLS
        ))?;
        let rows = st.query_map([super::now() - every], |r| Ok((super::song_row(r)?, r.get::<_, f64>(18)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn set_rechecked(&self, id: &str) -> Result<()> {
        self.conn.execute("update songs set rechecked_at = ? where id = ?", params![super::now(), id])?;
        Ok(())
    }

    /// Moves a song's download and last check `seconds` into the past.
    #[cfg(test)]
    pub fn age_song(&self, id: &str, seconds: i64) -> Result<()> {
        self.conn.execute(
            "update songs set downloaded_at = downloaded_at - ?1, rechecked_at = rechecked_at - ?1 where id = ?2",
            params![seconds, id],
        )?;
        Ok(())
    }

    pub fn analysis(&self, id: &str) -> Result<Option<SongAnalysis>> {
        Ok(self
            .conn
            .query_row(
                "select gain_db, loudness, peak, waveform from songs where id = ? and analyzed = 1",
                [id],
                |r| {
                    Ok(SongAnalysis {
                        gain_db: r.get(0)?,
                        loudness: r.get(1)?,
                        peak: r.get(2)?,
                        waveform: r.get::<_, Option<Vec<u8>>>(3)?.unwrap_or_default(),
                    })
                },
            )
            .optional()?)
    }

    /// Downloaded songs still waiting to be analysed.
    pub fn analysis_pending(&self) -> Result<i64> {
        Ok(self.conn.query_row(
            "select count(*) from songs where local_file is not null and analyzed is null",
            [],
            |r| r.get(0),
        )?)
    }
}
