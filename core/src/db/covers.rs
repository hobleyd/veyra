//! Downloaded cover art.

use super::Db;
use crate::error::Result;
use rusqlite::OptionalExtension;

impl Db {
    /// Every cover file the database knows.
    pub fn cover_files(&self) -> Result<Vec<String>> {
        let mut st = self.conn.prepare("select local_file from covers")?;
        let rows = st.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }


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
}
