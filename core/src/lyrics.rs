//! Time-synced lyrics: from the song's own file, or from LRCLIB (a free
//! public database). Lyrics without times are no use here, because they're
//! shown in time with the song.

use crate::error::{Error, Result};
use crate::transport::Transport;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use serde::{Deserialize, Serialize};
use std::path::Path;

const LRCLIB: &str = "https://lrclib.net/api";
/// How far apart (seconds) two versions of a song can be in length and still
/// be taken for the same recording.
const LENGTH_TOLERANCE: f64 = 3.0;

/// A line and when it's sung, in seconds. Empty text is a gap in the singing.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Line {
    pub time: f64,
    pub text: String,
}

/// What to look a song up by.
pub struct Query<'a> {
    pub title: &'a str,
    pub artist: &'a str,
    pub album: Option<&'a str>,
    pub duration: f64,
}

#[derive(Debug, PartialEq)]
pub enum Found {
    Lines(Vec<Line>),
    Instrumental,
    Nothing,
}

/// Reads LRC text (`[01:23.45]words`). Empty if it has no times.
pub fn parse_lrc(text: &str) -> Vec<Line> {
    let mut offset = 0.0;
    let mut lines = Vec::new();
    for row in text.lines() {
        let mut rest = row.trim();
        let mut times = Vec::new();
        // A repeated line can have several times in front of it.
        while let Some((tag, after)) = rest.strip_prefix('[').and_then(|r| r.split_once(']')) {
            if let Some(t) = parse_time(tag) {
                times.push(t);
            } else if let Some(ms) = tag.strip_prefix("offset:").and_then(|o| o.trim().parse::<f64>().ok()) {
                offset = ms / 1000.0;
            } else {
                // Another tag ([ar:Blondie]), or words such as [Chorus].
                break;
            }
            rest = after.trim_start();
        }
        let words = without_word_times(rest);
        lines.extend(times.into_iter().map(|time| Line { time, text: words.clone() }));
    }
    for l in &mut lines {
        // A positive offset means "show it sooner".
        l.time = (l.time - offset).max(0.0);
    }
    lines.sort_by(|a, b| a.time.total_cmp(&b.time));
    if lines.iter().all(|l| l.text.is_empty()) {
        lines.clear();
    }
    lines
}

/// `mm:ss`, `mm:ss.xx` or `mm:ss:xx`, in seconds.
fn parse_time(tag: &str) -> Option<f64> {
    let (minutes, seconds) = tag.split_once(':')?;
    let digits = |s: &str| !s.is_empty() && s.chars().all(|c| c.is_ascii_digit() || c == '.');
    let seconds = seconds.replace(':', ".");
    if !digits(minutes) || !digits(&seconds) {
        return None;
    }
    Some(minutes.parse::<f64>().ok()? * 60.0 + seconds.parse::<f64>().ok()?)
}

/// Drops the `<mm:ss.xx>` some files put before each word.
fn without_word_times(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(start) = rest.find('<') {
        let Some(len) = rest[start..].find('>') else { break };
        out.push_str(&rest[..start]);
        if parse_time(&rest[start + 1..start + len]).is_none() {
            out.push_str(&rest[start..=start + len]);
        }
        rest = &rest[start + len + 1..];
    }
    out.push_str(rest);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Time-synced lyrics in the file's own tags. Empty if it has none.
pub fn from_file(path: &Path) -> Vec<Line> {
    use symphonia::core::formats::{probe::Hint, FormatOptions};
    use symphonia::core::io::MediaSourceStream;
    use symphonia::core::meta::{MetadataOptions, StandardTag};

    let Ok(file) = std::fs::File::open(path) else { return Vec::new() };
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let source = MediaSourceStream::new(Box::new(file), Default::default());
    let Ok(mut format) =
        symphonia::default::get_probe().probe(&hint, source, FormatOptions::default(), MetadataOptions::default())
    else {
        return Vec::new();
    };
    let mut metadata = format.metadata();
    while let Some(revision) = metadata.current() {
        for tag in &revision.media.tags {
            if let Some(StandardTag::Lyrics(text)) = &tag.std {
                let lines = parse_lrc(text);
                if !lines.is_empty() {
                    return lines;
                }
            }
        }
        if metadata.pop().is_none() {
            break;
        }
    }
    Vec::new()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Entry {
    #[serde(default)]
    duration: Option<f64>,
    #[serde(default)]
    instrumental: bool,
    #[serde(default)]
    synced_lyrics: Option<String>,
}

impl Entry {
    fn found(&self) -> Found {
        if self.instrumental {
            return Found::Instrumental;
        }
        let lines = self.synced_lyrics.as_deref().map(parse_lrc).unwrap_or_default();
        if lines.is_empty() { Found::Nothing } else { Found::Lines(lines) }
    }
}

/// Asks LRCLIB. An error means it couldn't be asked, not that it has none.
pub fn look_up(transport: &dyn Transport, q: &Query) -> Result<Found> {
    let mut exact = vec![
        ("artist_name", q.artist.to_string()),
        ("track_name", q.title.to_string()),
        ("duration", format!("{}", q.duration.round() as i64)),
    ];
    if let Some(album) = q.album {
        exact.push(("album_name", album.to_string()));
    }
    match get::<Entry>(transport, "get", &exact) {
        Ok(entry) => match entry.found() {
            Found::Nothing => {}
            found => return Ok(found),
        },
        Err(e) if e.is_not_found() => {}
        Err(e) => return Err(e),
    }
    // Not under that exact album and length: search, and take the one
    // closest in length, or the times won't fit this recording.
    let search = [("artist_name", q.artist.to_string()), ("track_name", plain_title(q.title).to_string())];
    let mut entries: Vec<Entry> = match get(transport, "search", &search) {
        Ok(entries) => entries,
        Err(e) if e.is_not_found() => Vec::new(),
        Err(e) => return Err(e),
    };
    let apart = |e: &Entry| e.duration.map_or(f64::INFINITY, |d| (d - q.duration).abs());
    entries.retain(|e| apart(e) <= LENGTH_TOLERANCE);
    entries.sort_by(|a, b| apart(a).total_cmp(&apart(b)));
    Ok(entries.iter().map(Entry::found).find(|f| matches!(f, Found::Lines(_))).unwrap_or(Found::Nothing))
}

fn get<T: for<'de> Deserialize<'de>>(transport: &dyn Transport, method: &str, params: &[(&str, String)]) -> Result<T> {
    let query: Vec<String> =
        params.iter().map(|(k, v)| format!("{k}={}", utf8_percent_encode(v, NON_ALPHANUMERIC))).collect();
    let body = transport.get(&format!("{LRCLIB}/{method}?{}", query.join("&")))?;
    serde_json::from_slice(&body).map_err(|e| Error::new(format!("unexpected reply from LRCLIB: {e}")))
}

/// A title without the edition notes libraries add: "Atomic (Remastered
/// 2001)" and "Atomic - 2001 Remaster" are both "Atomic".
fn plain_title(title: &str) -> &str {
    const NOTES: &[&str] = &["remaster", "version", "mono", "stereo", "single", "deluxe", "bonus", "mix", "edit"];
    let cut = title.rfind(" (").or_else(|| title.rfind(" [")).or_else(|| title.rfind(" - "));
    match cut {
        Some(i) if i > 0 && NOTES.iter().any(|n| title[i..].to_lowercase().contains(n)) => title[..i].trim(),
        _ => title,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{FakeServer, TempDir};

    fn line(time: f64, text: &str) -> Line {
        Line { time, text: text.into() }
    }

    const QUERY: Query = Query { title: "Atomic (Remastered 2001)", artist: "Blondie", album: Some("Eat"), duration: 278.0 };

    #[test]
    fn reads_lrc() {
        let text = "[ar:Blondie]\n[00:12.50]Uh huh\n[01:02]<01:02.00>Your <01:02.50>hair\n[00:20.00][00:40.00] Tonight\n[00:30.00]\nno time\n";
        assert_eq!(
            parse_lrc(text),
            [line(12.5, "Uh huh"), line(20.0, "Tonight"), line(30.0, ""), line(40.0, "Tonight"), line(62.0, "Your hair")]
        );
        assert_eq!(parse_lrc("[offset:500]\n[00:10.00][Chorus] I <3 you"), [line(9.5, "[Chorus] I <3 you")]);
        assert!(parse_lrc("Your hair is beautiful\nTonight").is_empty());
        assert!(parse_lrc("[00:00.00]\n[00:10.00]").is_empty());
    }

    #[test]
    fn exact_match_wins() {
        let s = FakeServer::new();
        s.reply_when("lrclib/get", &["duration=278", "artist_name=Blondie"], r#"{"duration":278,"syncedLyrics":"[00:01.00]Hi"}"#);
        assert_eq!(look_up(&*s, &QUERY).unwrap(), Found::Lines(vec![line(1.0, "Hi")]));
        assert_eq!(s.count("lrclib/search"), 0);
    }

    #[test]
    fn search_takes_the_closest_length() {
        let s = FakeServer::new();
        s.reply_when("lrclib/search", &["track_name=Atomic"], r#"[
            {"duration":230,"syncedLyrics":"[00:01.00]Single edit"},
            {"duration":280,"syncedLyrics":"[00:01.00]Near"},
            {"duration":278,"syncedLyrics":null,"plainLyrics":"Untimed"},
            {"duration":278.4,"syncedLyrics":"[00:01.00]Nearest"}]"#);
        assert_eq!(look_up(&*s, &QUERY).unwrap(), Found::Lines(vec![line(1.0, "Nearest")]));
    }

    #[test]
    fn nothing_instrumental_and_unreachable_differ() {
        let s = FakeServer::new();
        assert_eq!(look_up(&*s, &QUERY).unwrap(), Found::Nothing);
        s.reply("lrclib/get", r#"{"duration":278,"instrumental":true,"syncedLyrics":null}"#);
        assert_eq!(look_up(&*s, &QUERY).unwrap(), Found::Instrumental);
        s.set_offline(true);
        assert!(look_up(&*s, &QUERY).is_err());
    }

    #[test]
    fn titles_lose_only_edition_notes() {
        assert_eq!(plain_title("Atomic - 2001 Remaster"), "Atomic");
        assert_eq!(plain_title("Atomic [Single Version]"), "Atomic");
        assert_eq!(plain_title("Heroes (We Can Be)"), "Heroes (We Can Be)");
    }

    /// A WAV with an ID3v2 tag in front, holding a USLT (lyrics) frame.
    #[test]
    fn reads_lyrics_from_the_files_tags() {
        let dir = TempDir::new();
        let wav = dir.0.join("a.wav");
        crate::analysis::tests::write_sine_wav(&wav, 1000.0, -12.0, 0.2);
        assert!(from_file(&wav).is_empty());

        let mut body = b"\x00eng\x00".to_vec();
        body.extend(b"[00:05.00]From the file");
        let mut frame = b"USLT".to_vec();
        frame.extend((body.len() as u32).to_be_bytes());
        frame.extend([0, 0]);
        frame.extend(&body);
        let mut tagged = b"ID3\x03\x00\x00\x00\x00\x00".to_vec();
        tagged.push(frame.len() as u8); // (under 128, so the same when syncsafe)
        tagged.extend(&frame);
        tagged.extend(std::fs::read(&wav).unwrap());
        let path = dir.0.join("b.wav");
        std::fs::write(&path, tagged).unwrap();
        assert_eq!(from_file(&path), [line(5.0, "From the file")]);
    }
}
