//! Saved smart lists.

use super::{Db, SmartList};
use crate::error::Result;
use crate::smart::SmartRule;
use rusqlite::params;

impl Db {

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
}
