//! Playback: shuffle cycles, loudness levelling, and reporting plays.

use super::{arg, opt, Core};
use crate::cycle::{self, SystemRng};
use crate::error::Result;
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "scrobble" => scrobble(core, args),
        "cycle_order" => cycle_order(core, args),
        "cycle_played" => cycle_played(core, args),
        "song_analysis" => arg::<String>(args, "id").and_then(|id| Ok(serde_json::to_value(core.db().analysis(&id)?)?)),
        "levelling" => Ok(json!(core.db().levelling())),
        "set_levelling" => arg::<bool>(args, "on").and_then(|on| {
            core.db().set_setting("levelling", if on { "1" } else { "0" })?;
            Ok(json!(null))
        }),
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

/// The rest of a collection's shuffle cycle: `{order: [song ids], newCycle}`.
/// Starting a new cycle clears the played set.
fn cycle_order(core: &Core, args: &Value) -> Result<Value> {
    let collection: String = arg(args, "collection")?;
    let songs: Vec<String> = arg(args, "songIds")?;
    let start: Option<String> = opt(args, "start");
    let db = core.db();
    let played = db.cycle_played(&collection)?;
    let last = db.cycle_last(&collection)?;
    let o = cycle::order(&songs, &played, last.as_deref(), start.as_deref(), &mut SystemRng::new());
    if o.new_cycle {
        db.cycle_reset(&collection)?;
    }
    Ok(json!({ "order": o.order, "newCycle": o.new_cycle }))
}

fn cycle_played(core: &Core, args: &Value) -> Result<Value> {
    core.db().cycle_mark(&arg::<String>(args, "collection")?, &arg::<String>(args, "id")?)?;
    Ok(json!(null))
}
