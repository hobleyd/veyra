//! Smart lists: listing, previewing, saving and deleting them.

use super::{arg, opt, Core};
use crate::error::Result;
use crate::smart::{self, SmartRule};
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "smart_lists" => lists(core),
        "smart_preview" => preview(core, args),
        "smart_save" => save(core, args),
        "smart_delete" => delete(core, args),
        _ => return None,
    })
}

fn lists(core: &Core) -> Result<Value> {
    let lists = core.db().smart_lists()?;
    let out = lists
        .iter()
        .map(|l| {
            let synced = core.db().item_id("smart", &l.id.to_string()).ok().flatten();
            json!({
                "id": l.id, "name": l.name, "rule": l.rule, "preset": l.preset,
                "description": l.rule.describe(), "synced": synced,
            })
        })
        .collect();
    Ok(Value::Array(out))
}

fn preview(core: &Core, args: &Value) -> Result<Value> {
    let rule: SmartRule = arg(args, "rule")?;
    let songs = smart::resolve(&core.client()?, &rule)?;
    let rate = core.max_bitrate();
    let bytes: i64 = songs.iter().map(|s| s.estimated_bytes(rate)).sum();
    Ok(json!({ "count": songs.len(), "bytes": bytes, "songs": core.songs_out(&songs) }))
}

fn save(core: &Core, args: &Value) -> Result<Value> {
    let rule: SmartRule = arg(args, "rule")?;
    let name: String = arg(args, "name")?;
    let id = core.db().save_smart_list(opt(args, "id"), name.trim(), &rule)?;
    Ok(json!(id))
}

fn delete(core: &Core, args: &Value) -> Result<Value> {
    core.db().delete_smart_list(arg(args, "id")?)?;
    core.clean_if_idle()?;
    Ok(json!(null))
}
