//! Lyrics found or generated, kept so each song is only done once. They
//! outlive the song's download: syncing it again shouldn't redo the work.

use super::Db;
use crate::error::Result;
use crate::lyrics::Line;
use rusqlite::{params, OptionalExtension};
use serde::Serialize;

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct SongLyrics {
    /// `file`, `lrclib`, `generated`, `instrumental`, or `none` when nothing
    /// was found (so they could be generated).
    pub source: String,
    pub lines: Vec<Line>,
}

impl Db {
    /// Made on opening rather than by a migration while this is experimental:
    /// a phone that has run it can go back to a build without it, and a later
    /// migration there won't be taken for this one.
    pub(super) fn create_lyrics(&self) -> Result<()> {
        self.conn.execute_batch(
            "create table if not exists lyrics(
                song_id text primary key, source text not null, lines text not null, saved_at integer not null)",
        )?;
        Ok(())
    }

    /// What's saved for a song. A "none" older than `retry_after` seconds is
    /// left out, so it's looked up again: LRCLIB grows.
    pub fn lyrics(&self, song_id: &str, retry_after: i64) -> Result<Option<SongLyrics>> {
        let row: Option<(String, String)> = self
            .conn
            .query_row(
                "select source, lines from lyrics where song_id = ? and (source <> 'none' or saved_at > ?)",
                params![song_id, super::now() - retry_after],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        row.map(|(source, lines)| Ok(SongLyrics { source, lines: serde_json::from_str(&lines)? })).transpose()
    }

    pub fn save_lyrics(&self, song_id: &str, lyrics: &SongLyrics) -> Result<()> {
        self.conn.execute(
            "insert or replace into lyrics(song_id, source, lines, saved_at) values (?, ?, ?, ?)",
            params![song_id, lyrics.source, serde_json::to_string(&lyrics.lines)?, super::now()],
        )?;
        Ok(())
    }
}
