//! The server and account, and browsing what's on it.

use super::{arg, opt, Core};
use crate::error::Result;
use crate::subsonic::{AlbumListQuery, Client, Credentials};
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "configure" => configure(core, args),
        "ping" => core.client().and_then(|c| Ok(json!({ "version": c.ping()? }))),
        "settings" => settings(core),
        "set_max_bitrate" => arg::<u32>(args, "maxBitrate").and_then(|rate| {
            core.db().set_setting("max_bitrate", &rate.to_string())?;
            Ok(json!(null))
        }),
        "artists" => core.client().and_then(|c| core.present(c.artists()?, Some("artist"))),
        "artist" => artist(core, args),
        "album" => album(core, args),
        "album_list" => album_list(core, args),
        "playlists" => core.client().and_then(|c| core.present(c.playlists()?, Some("playlist"))),
        "playlist" => playlist(core, args),
        "genres" => core.client().and_then(|c| Ok(serde_json::to_value(c.genres()?)?)),
        "search" => search(core, args),
        _ => return None,
    })
}

fn configure(core: &Core, args: &Value) -> Result<Value> {
    let creds = Credentials {
        url: arg::<String>(args, "url")?.trim().to_string(),
        username: arg::<String>(args, "username")?.trim().to_string(),
        password: arg(args, "password")?,
    };
    if creds.url.is_empty() || creds.username.is_empty() {
        *core.client.write().unwrap() = None;
        return Ok(json!(null));
    }
    let db = core.db();
    db.set_setting("url", &creds.url)?;
    db.set_setting("username", &creds.username)?;
    // Kept from one launch to the next so stream and cover URLs stay the same
    // and the image cache keeps working.
    let salt = match db.setting("salt")? {
        Some(s) => s,
        None => {
            let s = crate::subsonic::new_salt();
            db.set_setting("salt", &s)?;
            s
        }
    };
    *core.client.write().unwrap() = Some(Client::with_salt(creds, core.transport.clone(), salt));
    Ok(json!(null))
}

fn settings(core: &Core) -> Result<Value> {
    let db = core.db();
    Ok(json!({
        "url": db.setting("url")?,
        "username": db.setting("username")?,
        "maxBitrate": db.max_bitrate(),
        "levelling": db.levelling(),
        "configured": core.client.read().unwrap().is_some(),
    }))
}

fn artist(core: &Core, args: &Value) -> Result<Value> {
    let d = core.client()?.artist(&arg::<String>(args, "id")?)?;
    Ok(json!({
        "artist": core.present(&d.item, Some("artist"))?,
        "albums": core.present(&d.children, Some("album"))?,
    }))
}

fn album(core: &Core, args: &Value) -> Result<Value> {
    let d = core.client()?.album(&arg::<String>(args, "id")?)?;
    Ok(json!({
        "album": core.present(&d.item, Some("album"))?,
        "songs": core.songs_out(&d.children),
    }))
}

fn album_list(core: &Core, args: &Value) -> Result<Value> {
    let q = AlbumListQuery {
        list: Some(arg(args, "type")?),
        size: opt(args, "size").unwrap_or(60),
        offset: opt(args, "offset").unwrap_or(0),
        from_year: opt(args, "fromYear"),
        to_year: opt(args, "toYear"),
        genre: opt(args, "genre"),
    };
    core.present(core.client()?.album_list(&q)?, Some("album"))
}

fn playlist(core: &Core, args: &Value) -> Result<Value> {
    let d = core.client()?.playlist(&arg::<String>(args, "id")?)?;
    Ok(json!({
        "playlist": core.present(&d.item, Some("playlist"))?,
        "songs": core.songs_out(&d.children),
    }))
}

fn search(core: &Core, args: &Value) -> Result<Value> {
    let r = core.client()?.search(&arg::<String>(args, "query")?)?;
    Ok(json!({
        "artists": core.present(&r.artists, Some("artist"))?,
        "albums": core.present(&r.albums, Some("album"))?,
        "songs": core.songs_out(&r.songs),
    }))
}
