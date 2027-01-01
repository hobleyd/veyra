//! What a Chromecast needs: an address it can play a song from, and the
//! music's levels worked out beforehand for the slideshow on the TV.

use super::{arg, opt, Core};
use crate::analysis::{self, BANDS_HZ};
use crate::error::Result;
use serde_json::{json, Value};
use std::sync::atomic::AtomicBool;

/// What Chromecasts play as it is, and its type. (Not Apple Lossless, which
/// shares the m4a suffix with AAC: see `cast_url`.)
const CASTABLE: &[(&str, &str)] = &[
    ("mp3", "audio/mpeg"),
    ("flac", "audio/flac"),
    ("m4a", "audio/mp4"),
    ("aac", "audio/aac"),
    ("ogg", "audio/ogg"),
    ("opus", "audio/ogg"),
    ("wav", "audio/wav"),
];
/// AAC isn't made above about this (kbps), so an m4a over it is lossless.
const MOST_AAC: i64 = 400;

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "cast_url" => cast_url(core, args),
        "song_bands" => song_bands(core, args),
        _ => return None,
    })
}

/// `{url, contentType, coverUrl}`. The TV fetches these from the server
/// itself, so a synced song is streamed too.
fn cast_url(core: &Core, args: &Value) -> Result<Value> {
    let id: String = arg(args, "id")?;
    let suffix = opt::<String>(args, "suffix").unwrap_or_default().to_ascii_lowercase();
    let lossless_m4a = suffix == "m4a" && opt::<i64>(args, "bitRate").unwrap_or(0) > MOST_AAC;
    let limit = core.max_bitrate();
    let as_is = CASTABLE.iter().find(|(s, _)| *s == suffix && limit == 0 && !lossless_m4a);
    let client = core.client()?;
    let (url, content_type) = match as_is {
        Some((_, t)) => (client.stream_url(&id, Some("raw"), 0), *t),
        None => (client.stream_url(&id, Some("mp3"), if limit > 0 { limit } else { 320 }), "audio/mpeg"),
    };
    let cover = opt::<String>(args, "coverArt").map(|c| client.cover_url(&c, 600));
    Ok(json!({ "url": url, "contentType": content_type, "coverUrl": cover }))
}

/// `{hz, bands}` of a downloaded song, or null (it can't be measured until
/// it's here). Decodes the file, so it takes a moment.
fn song_bands(core: &Core, args: &Value) -> Result<Value> {
    let file = core.db().song(&arg::<String>(args, "id")?)?.and_then(|s| s.local_file);
    let Some(file) = file else { return Ok(Value::Null) };
    let measured = analysis::analyze(&core.data_dir.join(file), &AtomicBool::new(false));
    Ok(measured.map_or(Value::Null, |a| json!({ "hz": BANDS_HZ, "bands": a.bands })))
}
