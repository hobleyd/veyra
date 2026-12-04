//! Plays waiting to be reported to the server.

use super::Db;
use crate::error::Result;
use rusqlite::params;

impl Db {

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
