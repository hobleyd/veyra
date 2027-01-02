//! The slideshow's photos from a Jellyfin or Immich server. The engine keeps
//! nothing: the app stores the login or key (in the Keychain, or encrypted on
//! a TV) and hands it over with each call, Immich's as `immich: {url, key}`.

use super::{arg, opt, Core};
use crate::error::Result;
use crate::immich::Immich;
use crate::jellyfin::{self, Login, Waiting};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    let http = &*core.transport;
    let login = || arg::<Login>(args, "login");
    let immich = || arg::<Immich>(args, "immich");
    Some(match method {
        "jellyfin_start" => start(core, args),
        "jellyfin_check" => check(core, args),
        "jellyfin_albums" => login().and_then(|l| Ok(serde_json::to_value(l.albums(http)?)?)),
        "jellyfin_random" => login().and_then(|l| {
            let album: Option<String> = opt(args, "album");
            Ok(json!(l.random(http, opt(args, "count").unwrap_or(50), album.as_deref(), opt(args, "year"))?))
        }),
        "jellyfin_photo" => login().and_then(|l| Ok(json!(STANDARD.encode(l.photo(http, &arg::<String>(args, "id")?)?)))),
        "jellyfin_sign_out" => login().and_then(|l| l.sign_out(http).map(|_| json!(null))),
        "immich_albums" => immich().and_then(|i| Ok(serde_json::to_value(i.albums(http)?)?)),
        "immich_random" => immich().and_then(|i| {
            let album: Option<String> = opt(args, "album");
            Ok(json!(i.random(http, opt(args, "count").unwrap_or(50), album.as_deref(), opt(args, "year"))?))
        }),
        // Photos like the song's title and the things its lyrics mention.
        "immich_matches" => immich().and_then(|i| {
            let album: Option<String> = opt(args, "album");
            let lyrics: Vec<String> = opt(args, "lyrics").unwrap_or_default();
            let shown: Vec<String> = opt(args, "shown").unwrap_or_default();
            Ok(json!(i.matches(http, &arg::<String>(args, "title")?, &lyrics, album.as_deref(), &shown)?))
        }),
        // What to search any photo library for, to go with a song.
        "song_words" => {
            let lyrics: Vec<String> = opt(args, "lyrics").unwrap_or_default();
            arg::<String>(args, "title").map(|t| {
                json!({ "title": crate::song_words::title(&t), "words": crate::song_words::picturable(&lyrics, 4) })
            })
        }
        "immich_photo" => immich().and_then(|i| Ok(json!(STANDARD.encode(i.photo(http, &arg::<String>(args, "id")?)?)))),
        _ => return None,
    })
}

/// `{code, waiting}`: the code to show, and what to pass to `jellyfin_check`.
fn start(core: &Core, args: &Value) -> Result<Value> {
    let (code, waiting) = jellyfin::start(&*core.transport, &arg::<String>(args, "url")?, &arg::<String>(args, "device")?)?;
    Ok(json!({ "code": code, "waiting": waiting }))
}

/// The login once the code has been approved; null until then.
fn check(core: &Core, args: &Value) -> Result<Value> {
    let waiting: Waiting = arg(args, "waiting")?;
    // (Without an answer, the careful one.)
    let admins = opt(args, "allowAdmin").unwrap_or(false);
    Ok(serde_json::to_value(waiting.check(&*core.transport, admins)?)?)
}
