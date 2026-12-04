//! What is set to sync, and running a sync.

use super::{arg, opt, Core};
use crate::error::{Error, Result};
use crate::sync::{self, Syncer};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "sync_items" => {
            let items = core.db().items(opt::<String>(args, "kind").as_deref());
            items.and_then(|i| core.present(i, None))
        }
        "sync_add" => add(core, args),
        "sync_remove" => arg::<i64>(args, "id").and_then(|id| {
            core.db().remove_item(id)?;
            core.clean_if_idle()?;
            Ok(json!(null))
        }),
        "sync_start" => core.start_sync().map(|_| json!(null)),
        "sync_cancel" => {
            core.cancel.store(true, Ordering::Relaxed);
            Ok(json!(null))
        }
        "sync_status" => Ok(serde_json::to_value(core.status.lock().unwrap().clone()).unwrap_or(Value::Null)),
        _ => return None,
    })
}

fn add(core: &Core, args: &Value) -> Result<Value> {
    let kind: String = arg(args, "kind")?;
    if !["album", "artist", "playlist", "smart"].contains(&kind.as_str()) {
        return Err(Error::new(format!("can't sync a {kind}")));
    }
    let id = core.db().add_item(
        &kind,
        &arg::<String>(args, "ref")?,
        &arg::<String>(args, "name")?,
        opt::<String>(args, "subtitle").as_deref(),
        opt::<String>(args, "coverArt").as_deref(),
    )?;
    Ok(json!(id))
}

impl Core {
    /// Deletes files nothing wants straight away, unless a sync is running
    /// (it cleans up itself when it finishes, and might be mid-file).
    pub(super) fn clean_if_idle(&self) -> Result<()> {
        // Holding the status lock keeps a sync from starting (and writing its
        // first .part file) while the folders are swept.
        let status = self.status.lock().unwrap();
        if !status.running {
            sync::clean(&self.db, &self.data_dir)?;
        }
        Ok(())
    }

    pub(super) fn start_sync(&self) -> Result<()> {
        let client = self.client()?;
        {
            let mut s = self.status.lock().unwrap();
            if s.running {
                self.rerun.store(true, Ordering::Relaxed);
                return Ok(());
            }
            s.running = true;
        }
        self.cancel.store(false, Ordering::Relaxed);
        self.rerun.store(false, Ordering::Relaxed);
        let syncer = Syncer {
            db: self.db.clone(),
            client,
            data_dir: self.data_dir.clone(),
            status: self.status.clone(),
            cancel: self.cancel.clone(),
            max_bitrate: self.max_bitrate(),
        };
        let status = self.status.clone();
        let rerun = self.rerun.clone();
        std::thread::Builder::new()
            .name("veyra-sync".into())
            .spawn(move || {
                let mut outcome = syncer.run();
                // Something was added while it ran: go round again for it.
                while outcome.as_ref().is_ok() && rerun.swap(false, Ordering::Relaxed) {
                    outcome = syncer.run();
                }
                // A stopped or failed sync still deletes what was unsynced
                // while it ran, so Library and CarPlay don't keep showing it.
                let _ = sync::clean(&syncer.db, &syncer.data_dir);
                sync::finish(&status, outcome);
            })
            .map_err(|e| Error::new(format!("couldn't start the sync: {e}")))?;
        Ok(())
    }

    /// Waits for a running sync to finish (tests only).
    #[cfg(test)]
    pub fn wait_for_sync(&self) {
        while self.status.lock().unwrap().running {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }
}
