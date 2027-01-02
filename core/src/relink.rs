//! Keeping up when the server changes under the phone: moved to another one,
//! or something on it was deleted and made again. Ids are the server's own,
//! so each item is found again by its name, and a song that's the same file
//! on both keeps its download.

use crate::db::{server_key, Db, Item};
use crate::error::Result;
use crate::model::Song;
use crate::subsonic::Client;
use crate::sync::{file_stem, songs_for};
use std::path::Path;
use std::sync::Mutex;

/// Something to sync, as the server has it under its own id.
#[derive(Debug, Clone, PartialEq)]
pub struct Match {
    pub reference: String,
    pub cover_art: Option<String>,
}

/// What looking an item up came to.
pub enum Found {
    /// Its songs, and where it is now if that isn't where it was.
    Songs(Vec<Song>, Option<Match>),
    /// The server doesn't have it. `moved`: nor did this server ever, as far
    /// as the phone knows, so that says nothing about its songs.
    Gone { moved: bool },
}

pub fn look_up(client: &Client, db: &Mutex<Db>, item: &Item) -> Result<Found> {
    let moved = item.server.as_ref().is_some_and(|s| *s != server_key(client.base()));
    let songs = songs_for(client, db, &item.kind, &item.reference);
    // A smart list is a rule kept on the phone: it means the same anywhere.
    if item.kind == "smart" {
        return match songs {
            Ok(songs) => Ok(Found::Songs(songs, None)),
            Err(e) if e.code == Some(70) => Ok(Found::Gone { moved: false }),
            Err(e) => Err(e),
        };
    }
    match songs {
        // At a new address the id may be someone else's, unless it brings
        // back songs the phone knows: then it's the same server.
        Ok(songs) if !moved || db.lock().unwrap().knows_any(item.id, &songs)? => return Ok(Found::Songs(songs, None)),
        Ok(_) => {}
        // Another server may not say 70 to an id it can't even read.
        Err(e) if e.code == Some(70) || (moved && e.code.is_some()) => {}
        Err(e) => return Err(e),
    }
    match by_name(client, item)? {
        Some(m) => Ok(Found::Songs(songs_for(client, db, &item.kind, &m.reference)?, Some(m))),
        None => Ok(Found::Gone { moved }),
    }
}

fn same(a: &str, b: &str) -> bool {
    a.trim().to_lowercase() == b.trim().to_lowercase()
}

/// The one thing on the server with the item's name. None if there are
/// several: better to say so than to sync the wrong one.
fn by_name(client: &Client, item: &Item) -> Result<Option<Match>> {
    let found: Vec<Match> = match item.kind.as_str() {
        "playlist" => client
            .playlists()?
            .into_iter()
            .filter(|p| same(&p.name, &item.name))
            .map(|p| Match { reference: p.id, cover_art: p.cover_art })
            .collect(),
        "artist" => client
            .artists()?
            .into_iter()
            .filter(|a| same(&a.name, &item.name))
            .map(|a| Match { reference: a.id, cover_art: a.cover_art })
            .collect(),
        "album" => client
            .search(&item.name)?
            .albums
            .into_iter()
            .filter(|a| same(&a.name, &item.name))
            // An album's subtitle is its artist.
            .filter(|a| match (&item.subtitle, &a.artist) {
                (Some(want), Some(artist)) => same(want, artist),
                _ => true,
            })
            .map(|a| Match { reference: a.id, cover_art: a.cover_art })
            .collect(),
        _ => Vec::new(),
    };
    Ok(match <[Match; 1]>::try_from(found) {
        Ok([one]) => Some(one),
        Err(_) => None,
    })
}

/// Gives an item's songs that have no file the file of a song that is the
/// same one under another id. The old song keeps its own, so stopping here
/// loses nothing; cleaning up deletes it once nothing wants it. `moved`
/// carries over what else was kept under the old ids.
pub fn adopt_files(db: &Db, data_dir: &Path, item_id: i64, moved: bool) -> Result<()> {
    for twin in db.twins(item_id)? {
        let Some(ext) = Path::new(&twin.file).extension().and_then(|e| e.to_str()) else { continue };
        let rel = format!("music/{}.{ext}", file_stem(&twin.new_id));
        let (from, to) = (data_dir.join(&twin.file), data_dir.join(&rel));
        // Nothing the database knows has this name, but a stray might.
        let _ = std::fs::remove_file(&to);
        // A link takes no space. Android doesn't let apps make them.
        if std::fs::hard_link(&from, &to).is_err() {
            if db.is_wanted(&twin.old_id)? {
                // Something else still needs the old one. It'd be as well
                // to download it as to fill the disk with copies.
                continue;
            }
            if std::fs::rename(&from, &to).is_err() {
                continue;
            }
        }
        db.adopt(&twin, &rel, moved)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::subsonic::Credentials;
    use crate::sync::{SyncStatus, Syncer};
    use crate::testing::{ok, FakeServer, TempDir};
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;

    const GONE: &str = r#"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"Not found."}}}"#;
    const ONE: &str = r#"{"id":"ID1","title":"One","suffix":"mp3","size":3,"coverArt":"C"}"#;
    const TWO: &str = r#"{"id":"ID2","title":"Two","suffix":"mp3","size":4,"coverArt":"C"}"#;

    fn songs(a: &str, b: &str) -> String {
        format!("{},{}", ONE.replace("ID1", a), TWO.replace("ID2", b))
    }

    /// A server with a playlist "Mix" of two songs.
    fn server(list: &str, a: &str, b: &str) -> Arc<FakeServer> {
        let s = FakeServer::new();
        s.reply("ping", &ok(""));
        s.reply("getPlaylist", GONE);
        s.reply("getPlaylists", &ok(&format!(r#""playlists":{{"playlist":[{{"id":"{list}","name":"Mix"}}]}}"#)));
        s.reply_when(
            "getPlaylist",
            &[&format!("id={list}")],
            &ok(&format!(r#""playlist":{{"id":"{list}","name":"Mix","entry":[{}]}}"#, songs(a, b))),
        );
        s.file("stream", &[&format!("id={a}")], b"ID3", "audio/mpeg");
        s.file("stream", &[&format!("id={b}")], b"ID3+", "audio/mpeg");
        s.file("getCoverArt", &[], b"JPEG", "image/jpeg");
        s
    }

    fn point_at(s: &Arc<FakeServer>, db: &Arc<Mutex<Db>>, dir: &TempDir, url: &str) -> Syncer {
        db.lock().unwrap().set_setting("url", url).unwrap();
        Syncer {
            db: db.clone(),
            client: Client::with_salt(
                Credentials { url: url.into(), username: "u".into(), password: "p".into() },
                s.clone(),
                "salt".into(),
            ),
            data_dir: dir.0.clone(),
            status: Arc::new(Mutex::new(SyncStatus::default())),
            cancel: Arc::new(AtomicBool::new(false)),
            max_bitrate: 0,
        }
    }

    /// A phone with "Mix" synced from the old server, as playlist 7.
    fn phone() -> (Arc<Mutex<Db>>, TempDir, i64) {
        let (db, dir) = (Arc::new(Mutex::new(Db::memory().unwrap())), TempDir::new());
        let old = point_at(&server("7", "1", "2"), &db, &dir, "https://old.example");
        let item = db.lock().unwrap().add_item("playlist", "7", "Mix", None, None).unwrap();
        assert_eq!(old.run().unwrap(), "Downloaded 2 songs");
        (db, dir, item)
    }

    fn files(dir: &TempDir) -> Vec<String> {
        let mut names: Vec<_> = std::fs::read_dir(dir.0.join("music"))
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        names
    }

    #[test]
    fn a_new_server_keeps_the_playlist_its_downloads_and_its_plays() {
        let (db, dir, item) = phone();
        {
            let db = db.lock().unwrap();
            db.cycle_mark("playlist:7", "1").unwrap();
            db.queue_scrobble("2", 5).unwrap();
        }
        let s = server("pl-a", "s-a", "s-b");
        s.reply("scrobble", GONE);
        let new = point_at(&s, &db, &dir, "https://new.example");
        assert_eq!(new.run().unwrap(), "Everything is up to date");
        assert_eq!(s.count("stream"), 0, "nothing is downloaded again");
        assert_eq!(files(&dir), ["s-a.mp3", "s-b.mp3"]);
        assert_eq!(std::fs::read(dir.0.join("music/s-b.mp3")).unwrap(), b"ID3+");
        let db = db.lock().unwrap();
        let i = db.item(item).unwrap().unwrap();
        assert_eq!((i.reference.as_str(), i.downloaded, i.error), ("pl-a", 2, None));
        assert!(db.cycle_played("playlist:pl-a").unwrap().contains("s-a"));
        assert_eq!(db.cycle_last("playlist:pl-a").unwrap().as_deref(), Some("s-a"));
        assert_eq!(db.scrobbles().unwrap()[0].1, "s-b", "reported under its new id next time");
    }

    #[test]
    fn a_different_file_is_downloaded() {
        let (db, dir, _) = phone();
        let s = server("pl-a", "s-a", "s-b");
        // Song two was replaced with a bigger file.
        let bigger = songs("s-a", "s-b").replace(r#""size":4"#, r#""size":5"#);
        s.reply_when("getPlaylist", &["id=pl-a"], &ok(&format!(r#""playlist":{{"id":"pl-a","entry":[{bigger}]}}"#)));
        assert_eq!(point_at(&s, &db, &dir, "https://new.example").run().unwrap(), "Downloaded 1 song");
        assert_eq!(files(&dir), ["s-a.mp3", "s-b.mp3"]);
    }

    #[test]
    fn what_a_new_server_lacks_or_has_twice_is_kept() {
        for lists in ["", r#"{"id":"a","name":"Mix"},{"id":"b","name":"mix"}"#] {
            let (db, dir, item) = phone();
            let s = server("pl-a", "s-a", "s-b");
            s.reply("getPlaylists", &ok(&format!(r#""playlists":{{"playlist":[{lists}]}}"#)));
            let new = point_at(&s, &db, &dir, "https://new.example");
            // And still is after a second sync.
            for _ in 0..2 {
                new.run().unwrap();
                assert_eq!(files(&dir), ["1.mp3", "2.mp3"]);
                assert_eq!(new.status.lock().unwrap().errors.len(), 1);
            }
            assert!(db.lock().unwrap().item(item).unwrap().unwrap().error.is_some());
            assert_eq!(s.count("stream"), 0);
        }
    }

    #[test]
    fn an_old_id_that_is_something_else_on_the_new_server_is_not_taken() {
        let (db, dir, _) = phone();
        // Its playlist 7 and song 1 are other things; "Mix" is 8.
        let s = server("8", "2", "1");
        s.reply_when(
            "getPlaylist",
            &["id=7"],
            &ok(r#""playlist":{"id":"7","name":"Polka","entry":[{"id":"1","title":"Roll out","size":9,"suffix":"mp3"}]}"#),
        );
        point_at(&s, &db, &dir, "https://new.example").run().unwrap();
        assert_eq!(db.lock().unwrap().items(None).unwrap()[0].reference, "8");
        assert_eq!(std::fs::read(dir.0.join("music/2.mp3")).unwrap(), b"ID3", "song 2 is One there");
        assert_eq!(std::fs::read(dir.0.join("music/1.mp3")).unwrap(), b"ID3+");
    }

    #[test]
    fn the_same_server_at_a_new_address_is_recognised_by_its_songs() {
        let (db, dir, _) = phone();
        let s = server("7", "1", "2");
        // Renamed since, so its name wouldn't find it.
        s.reply("getPlaylists", &ok(r#""playlists":{"playlist":[{"id":"7","name":"Renamed"}]}"#));
        assert_eq!(point_at(&s, &db, &dir, "https://vpn.example/").run().unwrap(), "Everything is up to date");
        assert_eq!(s.count("getPlaylists"), 0);
        assert_eq!(db.lock().unwrap().items(None).unwrap()[0].server.as_deref(), Some("https://vpn.example"));
    }

    #[test]
    fn an_item_that_lost_its_songs_to_a_move_is_found_again() {
        // As a build without this left it: on the new server already, empty,
        // under the old id.
        let (db, dir) = (Arc::new(Mutex::new(Db::memory().unwrap())), TempDir::new());
        let new = point_at(&server("pl-a", "s-a", "s-b"), &db, &dir, "https://new.example");
        db.lock().unwrap().add_item("playlist", "7", "Mix", None, None).unwrap();
        assert_eq!(new.run().unwrap(), "Downloaded 2 songs");
        // And one added again by hand isn't then there twice.
        db.lock().unwrap().add_item("playlist", "7", "Mix", None, None).unwrap();
        new.run().unwrap();
        let items = db.lock().unwrap().items(None).unwrap();
        assert_eq!(items.iter().map(|i| (i.reference.as_str(), i.downloaded)).collect::<Vec<_>>(), [("pl-a", 2)]);
    }

    #[test]
    fn albums_are_matched_by_artist_too() {
        let (db, dir, _) = phone();
        let s = server("pl-a", "s-a", "s-b");
        s.reply("getAlbum", GONE);
        s.reply(
            "search3",
            &ok(r#""searchResult3":{"album":[{"id":"x","name":"Greatest Hits","artist":"Queen"},
                {"id":"y","name":"Greatest Hits","artist":"ABBA"},{"id":"z","name":"Greatest Hits II","artist":"ABBA"}]}"#),
        );
        s.reply_when("getAlbum", &["id=y"], &ok(&format!(r#""album":{{"id":"y","song":[{}]}}"#, songs("s-a", "s-b"))));
        let id = db.lock().unwrap().add_item("album", "9", "Greatest Hits", Some("ABBA"), None).unwrap();
        point_at(&s, &db, &dir, "https://new.example").run().unwrap();
        assert_eq!(db.lock().unwrap().item(id).unwrap().unwrap().reference, "y");
    }

    #[test]
    fn being_offline_or_refused_changes_nothing() {
        let (db, dir, item) = phone();
        let s = server("pl-a", "s-a", "s-b");
        s.reply("getPlaylists", r#"{"subsonic-response":{"status":"failed","error":{"code":0,"message":"boom"}}}"#);
        point_at(&s, &db, &dir, "https://new.example").run().unwrap();
        s.set_offline(true);
        point_at(&s, &db, &dir, "https://new.example").run().unwrap_err();
        assert_eq!(files(&dir), ["1.mp3", "2.mp3"]);
        assert_eq!(db.lock().unwrap().item(item).unwrap().unwrap().reference, "7");
    }
}
