//! Engine for Veyra, an iOS music player for an AirSonic (Subsonic) server.
//!
//! - `subsonic`: the server's REST API
//! - `smart`: smart lists (decades, genres, recently added…)
//! - `db`: the phone's library and what is set to sync
//! - `sync`: downloads and clean-up
//! - `lyrics`: time-synced lyrics, from files or LRCLIB
//! - `jellyfin`: photos for the slideshow, from a Jellyfin server
//! - `api` + `ffi`: what the Swift app calls

pub mod analysis;
pub mod api;
pub mod cycle;
pub mod db;
pub mod error;
pub mod ffi;
pub mod immich;
pub mod jellyfin;
pub mod lyrics;
pub mod model;
pub mod relink;
pub mod smart;
pub mod song_words;
pub mod subsonic;
pub mod sync;
pub mod transport;

#[cfg(test)]
pub mod testing;
