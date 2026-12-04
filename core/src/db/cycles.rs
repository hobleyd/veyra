//! Shuffle cycles: which songs of a collection have been played since its
//! cycle last started, so every song plays once before any plays again, even
//! across the app being quit.
//!
//! Collections are named by what they are, not by row ids (which change):
//! `playlist:<server id>`, `smart:<id>`, `artist:<id>`, `library:all`.

use super::{now, Db};
use crate::error::Result;
use rusqlite::{params, OptionalExtension};
use std::collections::HashSet;

impl Db {
    /// Songs of `collection` played in its current cycle.
    pub fn cycle_played(&self, collection: &str) -> Result<HashSet<String>> {
        let mut st = self.conn.prepare("select song_id from play_cycles where collection = ?")?;
        let rows = st.query_map([collection], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Records that a song of `collection` has been played.
    pub fn cycle_mark(&self, collection: &str, song_id: &str) -> Result<()> {
        self.conn.execute(
            "insert or ignore into play_cycles(collection, song_id, played_at) values (?, ?, ?)",
            params![collection, song_id, now()],
        )?;
        self.conn.execute(
            "insert into cycle_last(collection, song_id) values (?1, ?2)
             on conflict(collection) do update set song_id = ?2",
            params![collection, song_id],
        )?;
        Ok(())
    }

    /// Starts a new cycle: everything is unplayed again. The last song played
    /// is kept, so the new cycle doesn't open with it.
    pub fn cycle_reset(&self, collection: &str) -> Result<()> {
        self.conn.execute("delete from play_cycles where collection = ?", [collection])?;
        Ok(())
    }

    pub fn cycle_last(&self, collection: &str) -> Result<Option<String>> {
        Ok(self
            .conn
            .query_row("select song_id from cycle_last where collection = ?", [collection], |r| r.get(0))
            .optional()?)
    }

    /// Forgets the cycles of a collection that is no longer synced.
    pub fn cycle_forget(&self, collection: &str) -> Result<()> {
        self.conn.execute("delete from play_cycles where collection = ?", [collection])?;
        self.conn.execute("delete from cycle_last where collection = ?", [collection])?;
        Ok(())
    }
}
