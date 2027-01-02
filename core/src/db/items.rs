//! What is set to sync, and which songs each item holds.

use super::{now, Db, Item};
use crate::error::Result;
use crate::model::Song;
use rusqlite::{params, OptionalExtension};

impl Db {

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
            "insert into items(kind, ref, name, subtitle, cover_art, added_at, server) values (?, ?, ?, ?, ?, ?, ?)
             on conflict(kind, ref) do update set name = excluded.name,
                 subtitle = coalesce(excluded.subtitle, subtitle), cover_art = coalesce(excluded.cover_art, cover_art),
                 server = excluded.server",
            params![kind, reference, name, subtitle, cover_art, now(), self.server()?],
        )?;
        Ok(self.conn.query_row("select id from items where kind = ? and ref = ?", [kind, reference], |r| r.get(0))?)
    }

    /// Stops syncing an item, and forgets its shuffle cycle.
    pub fn remove_item(&self, id: i64) -> Result<()> {
        let key: Option<String> = self
            .conn
            .query_row("select kind || ':' || ref from items where id = ?", [id], |r| r.get(0))
            .optional()?;
        if let Some(key) = key {
            self.cycle_forget(&key)?;
        }
        self.conn.execute("delete from items where id = ?", [id])?;
        Ok(())
    }

    /// Stops syncing everything.
    pub fn remove_all_items(&self) -> Result<()> {
        let ids: Vec<i64> = {
            let mut st = self.conn.prepare("select id from items")?;
            let rows = st.query_map([], |r| r.get(0))?;
            rows.collect::<rusqlite::Result<_>>()?
        };
        for id in ids {
            self.remove_item(id)?;
        }
        Ok(())
    }

    /// Empties an item (its songs are deleted at the next clean-up), e.g.
    /// when it has gone from the server.
    pub fn clear_item_songs(&self, item_id: i64) -> Result<()> {
        self.conn.execute("delete from item_songs where item_id = ?", [item_id])?;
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
                    count(x.song_id), count(s.local_file), coalesce(sum(s.local_bytes), 0), i.server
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
                server: r.get(12)?,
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
}
