//! What's on the phone: everything here plays without a connection.

use super::{arg, opt, Core};
use crate::error::{Error, Result};
use crate::sync;
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "lib_items" => arg::<String>(args, "kind").and_then(|kind| {
            let items = core.db().items(Some(&kind))?;
            core.present(items, None)
        }),
        "lib_item_songs" => arg::<i64>(args, "id").and_then(|id| {
            let songs = core.db().item_songs(id, opt(args, "all").unwrap_or(false))?;
            Ok(core.local_out(&songs))
        }),
        "lib_albums" => {
            let albums = core.db().albums(opt::<String>(args, "artistId").as_deref());
            albums.and_then(|a| core.present(a, None))
        }
        "lib_album_songs" => arg::<String>(args, "id").and_then(|id| {
            let songs = core.db().album_songs(&id)?;
            Ok(core.local_out(&songs))
        }),
        "lib_artists" => {
            let artists = core.db().artists();
            artists.and_then(|a| core.present(a, None))
        }
        "lib_artist_songs" => arg::<String>(args, "id").and_then(|id| {
            let songs = core.db().artist_songs(&id)?;
            Ok(core.local_out(&songs))
        }),
        "lib_songs" => {
            let songs = core.db().downloaded_songs();
            songs.map(|s| core.local_out(&s))
        }
        "storage" => core.db().storage().map(|(songs, bytes, pending)| {
            json!({ "songs": songs, "bytes": bytes, "pending": pending })
        }),
        "remove_all_downloads" => remove_all(core),
        "damaged_songs" => damaged(core),
        _ => return None,
    })
}

/// Songs whose files are damaged (on the server too: they were downloaded
/// as they are), with how much of each can be played.
fn damaged(core: &Core) -> Result<Value> {
    let songs = core.db().damaged_songs()?;
    Ok(Value::Array(
        songs
            .iter()
            .map(|(s, decoded)| json!({ "song": core.song_out(&s.song, Some(s)), "decoded": decoded }))
            .collect(),
    ))
}

fn remove_all(core: &Core) -> Result<Value> {
    if core.status.lock().unwrap().running {
        return Err(Error::new("Stop the sync first."));
    }
    core.db().remove_all_items()?;
    sync::clean(&core.db, &core.data_dir)?;
    Ok(json!(null))
}
