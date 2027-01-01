//! Lyrics for the slideshow: saved ones, else the file's, else LRCLIB's. The
//! app generates them itself (with Apple's speech recognition) when the
//! answer is `none`, and hands them back to be saved.

use super::{arg, opt, Core};
use crate::db::SongLyrics;
use crate::error::Result;
use crate::lyrics::{self, Found, Line, Query};
use serde_json::{json, Value};

/// How long to take LRCLIB's "no" for an answer.
const RETRY_AFTER: i64 = 30 * 24 * 3600;

pub(super) fn handle(core: &Core, method: &str, args: &Value) -> Option<Result<Value>> {
    Some(match method {
        "lyrics" => find(core, args).and_then(|l| Ok(serde_json::to_value(l)?)),
        "save_generated_lyrics" => save_generated(core, args),
        _ => return None,
    })
}

/// Fails, saving nothing, if LRCLIB can't be reached.
fn find(core: &Core, args: &Value) -> Result<SongLyrics> {
    let id: String = arg(args, "id")?;
    // (The database isn't held while asking LRCLIB: playback needs it.)
    let file = {
        let db = core.db();
        if let Some(saved) = db.lyrics(&id, RETRY_AFTER)? {
            return Ok(saved);
        }
        db.song(&id)?.and_then(|s| s.local_file)
    };
    let in_file = file.map(|f| lyrics::from_file(&core.data_dir.join(f))).unwrap_or_default();
    let title: String = arg(args, "title")?;
    let (source, lines) = if !in_file.is_empty() {
        ("file", in_file)
    } else if let (Some(artist), Some(duration)) = (opt::<String>(args, "artist"), opt::<f64>(args, "duration")) {
        let album: Option<String> = opt(args, "album");
        let query = Query { title: &title, artist: &artist, album: album.as_deref(), duration };
        match lyrics::look_up(&*core.transport, &query)? {
            Found::Lines(lines) => ("lrclib", lines),
            Found::Instrumental => ("instrumental", Vec::new()),
            Found::Nothing => ("none", Vec::new()),
        }
    } else {
        ("none", Vec::new())
    };
    let found = SongLyrics { source: source.into(), lines };
    core.db().save_lyrics(&id, &found)?;
    Ok(found)
}

/// Saved even when empty: nothing could be made out, so don't try again.
fn save_generated(core: &Core, args: &Value) -> Result<Value> {
    let lines: Vec<Line> = arg(args, "lines")?;
    core.db().save_lyrics(&arg::<String>(args, "id")?, &SongLyrics { source: "generated".into(), lines })?;
    Ok(json!(null))
}
