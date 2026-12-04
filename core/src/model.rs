//! Library objects as the Subsonic API sends them, and as the app receives
//! them. Deserialising is lenient: servers send ids as strings or numbers,
//! leave out empty lists and most fields, and very old ones send a lone
//! object where a list of one is meant.

use serde::de::{self, Deserializer};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// An id that may arrive as `"123"` or `123`.
pub fn id<'de, D: Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    match Value::deserialize(d)? {
        Value::String(s) => Ok(s),
        Value::Number(n) => Ok(n.to_string()),
        other => Err(de::Error::custom(format!("expected an id, got {other}"))),
    }
}

/// Like [`id`] but optional.
pub fn opt_id<'de, D: Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    match Option::<Value>::deserialize(d)? {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) if s.is_empty() => Ok(None),
        Some(Value::String(s)) => Ok(Some(s)),
        Some(Value::Number(n)) => Ok(Some(n.to_string())),
        Some(other) => Err(de::Error::custom(format!("expected an id, got {other}"))),
    }
}

/// A number that may arrive as `5`, `5.0` or `"5"`.
pub fn opt_num<'de, D: Deserializer<'de>>(d: D) -> Result<Option<i64>, D::Error> {
    Ok(match Option::<Value>::deserialize(d)? {
        Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().map(|f| f as i64)),
        Some(Value::String(s)) => s.trim().parse().ok(),
        _ => None,
    })
}

/// A list that may be missing, `null`, a list, or a lone object.
pub fn list<'de, D, T>(d: D) -> Result<Vec<T>, D::Error>
where
    D: Deserializer<'de>,
    T: serde::de::DeserializeOwned,
{
    match Option::<Value>::deserialize(d)? {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(items)) => items
            .into_iter()
            .map(|v| serde_json::from_value(v).map_err(de::Error::custom))
            .collect(),
        Some(v @ Value::Object(_)) => Ok(vec![serde_json::from_value(v).map_err(de::Error::custom)?]),
        Some(other) => Err(de::Error::custom(format!("expected a list, got {other}"))),
    }
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Artist {
    #[serde(deserialize_with = "id")]
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default, deserialize_with = "opt_id", skip_serializing_if = "Option::is_none")]
    pub cover_art: Option<String>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub album_count: Option<i64>,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Album {
    #[serde(deserialize_with = "id")]
    pub id: String,
    /// `getAlbum`/`getAlbumList2` call it `name`; the older folder-based
    /// calls call it `title`.
    #[serde(default, alias = "title")]
    pub name: String,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default, deserialize_with = "opt_id", skip_serializing_if = "Option::is_none")]
    pub artist_id: Option<String>,
    #[serde(default, deserialize_with = "opt_id", skip_serializing_if = "Option::is_none")]
    pub cover_art: Option<String>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub song_count: Option<i64>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub duration: Option<i64>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub year: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub genre: Option<String>,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Song {
    #[serde(deserialize_with = "id")]
    pub id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default, deserialize_with = "opt_id")]
    pub album_id: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default, deserialize_with = "opt_id")]
    pub artist_id: Option<String>,
    #[serde(default, deserialize_with = "opt_num")]
    pub track: Option<i64>,
    #[serde(default, deserialize_with = "opt_num")]
    pub disc_number: Option<i64>,
    #[serde(default, deserialize_with = "opt_num")]
    pub year: Option<i64>,
    #[serde(default)]
    pub genre: Option<String>,
    #[serde(default, deserialize_with = "opt_num")]
    pub duration: Option<i64>,
    #[serde(default, deserialize_with = "opt_num")]
    pub bit_rate: Option<i64>,
    #[serde(default)]
    pub suffix: Option<String>,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default, deserialize_with = "opt_num")]
    pub size: Option<i64>,
    #[serde(default, deserialize_with = "opt_id")]
    pub cover_art: Option<String>,
    /// Folder entries (`isDir`) turn up in some lists; they are not songs.
    #[serde(default, skip_serializing)]
    pub is_dir: bool,
    #[serde(default, skip_serializing)]
    pub is_video: bool,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Playlist {
    #[serde(deserialize_with = "id")]
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner: Option<String>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub song_count: Option<i64>,
    #[serde(default, deserialize_with = "opt_num", skip_serializing_if = "Option::is_none")]
    pub duration: Option<i64>,
    #[serde(default, deserialize_with = "opt_id", skip_serializing_if = "Option::is_none")]
    pub cover_art: Option<String>,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Genre {
    #[serde(default)]
    pub value: String,
    #[serde(default, deserialize_with = "opt_num")]
    pub song_count: Option<i64>,
    #[serde(default, deserialize_with = "opt_num")]
    pub album_count: Option<i64>,
}

impl Song {
    /// Folders and videos are dropped wherever songs are listed.
    pub fn is_audio(&self) -> bool {
        !self.is_dir && !self.is_video
    }

    /// Best guess at the file's size, for "this will take about 2.1 GB".
    pub fn estimated_bytes(&self, max_bitrate: u32) -> i64 {
        let duration = self.duration.unwrap_or(240);
        if max_bitrate > 0 {
            let source = self.bit_rate.unwrap_or(i64::MAX);
            if source > max_bitrate as i64 {
                return duration * max_bitrate as i64 * 1000 / 8;
            }
        }
        self.size.unwrap_or(duration * 320 * 1000 / 8)
    }
}
