//! Items and songs that have new ids, because the server does.

use super::Db;
use crate::error::Result;
use crate::model::Song;
use crate::relink::Match;
use rusqlite::{params, OptionalExtension};

/// A server's address, to tell one from another.
pub fn server_key(url: &str) -> String {
    url.trim().trim_end_matches('/').to_ascii_lowercase()
}

/// A song with no file, and one with the same file under another id.
pub struct Twin {
    pub new_id: String,
    pub old_id: String,
    pub file: String,
}

impl Db {
    /// The server the phone is set to use.
    pub(super) fn server(&self) -> Result<Option<String>> {
        Ok(self.setting("url")?.map(|u| server_key(&u)))
    }

    pub fn set_item_server(&self, item_id: i64, url: &str) -> Result<()> {
        self.conn.execute("update items set server = ? where id = ?", params![server_key(url), item_id])?;
        Ok(())
    }

    /// Whether `songs` has any the item already held: the same id and title.
    pub fn knows_any(&self, item_id: i64, songs: &[Song]) -> Result<bool> {
        let mut st = self.conn.prepare(
            "select exists(select 1 from item_songs x join songs s on s.id = x.song_id
                           where x.item_id = ? and s.id = ? and s.title = ?)",
        )?;
        for s in songs {
            if st.query_row(params![item_id, s.id, s.title], |r| r.get(0))? {
                return Ok(true);
            }
        }
        Ok(false)
    }

    /// Points an item at what it's now called on the server, its shuffle
    /// cycle too. If that's being synced already the item goes, as it would
    /// be there twice, and this is false.
    pub fn relink_item(&self, item_id: i64, kind: &str, old: &str, new: &Match) -> Result<bool> {
        if self.item_id(kind, &new.reference)?.is_some_and(|id| id != item_id) {
            self.remove_item(item_id)?;
            return Ok(false);
        }
        self.conn.execute(
            "update items set ref = ?, cover_art = ? where id = ?",
            params![new.reference, new.cover_art, item_id],
        )?;
        let (from, to) = (format!("{kind}:{old}"), format!("{kind}:{}", new.reference));
        for table in ["play_cycles", "cycle_last"] {
            self.conn
                .execute(&format!("update or replace {table} set collection = ? where collection = ?"), [&to, &from])?;
        }
        Ok(true)
    }

    /// Forgets the files of songs whose ids are now other songs', before
    /// another server's songs are saved over them.
    pub fn forget_reused_ids(&self, songs: &[Song]) -> Result<()> {
        for s in songs {
            let title: Option<String> =
                self.conn.query_row("select title from songs where id = ?", [&s.id], |r| r.get(0)).optional()?;
            if title.is_some_and(|t| t != s.title) {
                self.clear_local_file(&s.id)?;
            }
        }
        Ok(())
    }

    /// An item's songs that have no file, each with a downloaded song that
    /// has the same title, format and size to the byte.
    pub fn twins(&self, item_id: i64) -> Result<Vec<Twin>> {
        let mut st = self.conn.prepare(
            "select n.id, min(o.id), o.local_file
             from songs n join songs o on o.size = n.size and o.id <> n.id
             where n.id in (select song_id from item_songs where item_id = ?)
               and n.local_file is null and o.local_file is not null and n.size > 0
               and o.title = n.title collate nocase and o.suffix = n.suffix collate nocase
             group by n.id",
        )?;
        let rows =
            st.query_map([item_id], |r| Ok(Twin { new_id: r.get(0)?, old_id: r.get(1)?, file: r.get(2)? }))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn is_wanted(&self, song_id: &str) -> Result<bool> {
        Ok(self.conn.query_row("select exists(select 1 from item_songs where song_id = ?)", [song_id], |r| r.get(0))?)
    }

    /// Records a song's file as its twin's, now at `file`, with what was
    /// measured from it and its lyrics. `moved`: plays kept under the old id
    /// are this song's too.
    pub fn adopt(&self, twin: &Twin, file: &str, moved: bool) -> Result<()> {
        let (new, old) = (&twin.new_id, &twin.old_id);
        self.conn.execute(
            "update songs set local_file = ?1,
                 (local_bytes, downloaded_at, analyzed, loudness, peak, gain_db, waveform, decoded, rechecked_at) =
                 (select local_bytes, downloaded_at, analyzed, loudness, peak, gain_db, waveform, decoded, rechecked_at
                  from songs where id = ?3)
             where id = ?2",
            params![file, new, old],
        )?;
        self.conn.execute(
            "insert or ignore into lyrics(song_id, source, lines, saved_at)
             select ?1, source, lines, saved_at from lyrics where song_id = ?2",
            [new, old],
        )?;
        if moved {
            for table in ["play_cycles", "cycle_last", "scrobbles"] {
                self.conn.execute(&format!("update or ignore {table} set song_id = ? where song_id = ?"), [new, old])?;
            }
        }
        Ok(())
    }
}
