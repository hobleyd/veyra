//! Playback: reporting plays to the server.

use super::{arg, Core};
use crate::error::Result;
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "scrobble" => scrobble(core, args),
        _ => return None,
    })
}

/// Tells the server a song was played, or queues it for the next sync when
/// the server can't be reached.
fn scrobble(core: &Core, args: &Value) -> Result<Value> {
    let id: String = arg(args, "id")?;
    let time: i64 = arg(args, "time")?;
    let sent = core.client().and_then(|c| c.scrobble(&id, time));
    if sent.is_err() {
        core.db().queue_scrobble(&id, time)?;
    }
    Ok(json!(sent.is_ok()))
}
