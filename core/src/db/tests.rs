//! The library database.

use super::*;

fn song(id: &str, album: &str) -> Song {
    Song {
        id: id.into(),
        title: format!("Song {id}"),
        album: Some(album.into()),
        album_id: Some(format!("al-{album}")),
        artist: Some("Blondie".into()),
        artist_id: Some("ar-1".into()),
        ..Default::default()
    }
}

#[test]
fn presets_are_seeded_once() {
    let db = Db::memory().unwrap();
    let n = db.smart_lists().unwrap().len();
    assert_eq!(n, PRESETS.len());
    assert!(db.smart_lists().unwrap().iter().any(|s| s.name == "80s" && s.rule.from_year == Some(1980)));
}

#[test]
fn items_count_their_songs_and_orphans_go() {
    let mut db = Db::memory().unwrap();
    let a = db.add_item("album", "al-x", "X", None, None).unwrap();
    let b = db.add_item("playlist", "p1", "Mix", None, None).unwrap();
    assert_eq!(db.add_item("album", "al-x", "X", None, None).unwrap(), a);
    db.set_item_songs(a, &[song("1", "x"), song("2", "x")]).unwrap();
    db.set_item_songs(b, &[song("2", "x"), song("3", "y")]).unwrap();
    db.mark_downloaded("2", "music/2.mp3", 100, Some("audio/mpeg")).unwrap();

    let items = db.items(None).unwrap();
    let x = items.iter().find(|i| i.id == a).unwrap();
    assert_eq!((x.song_count, x.downloaded, x.bytes), (2, 1, 100));
    assert_eq!(db.wanted_songs().unwrap().iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["1", "3"]);

    db.remove_item(b).unwrap();
    assert!(db.remove_orphans().unwrap().is_empty()); // 3 had no file
    assert!(db.song("3").unwrap().is_none());
    assert!(db.song("2").unwrap().is_some()); // album still wants it

    db.remove_item(a).unwrap();
    assert_eq!(db.remove_orphans().unwrap(), ["music/2.mp3"]);
}

#[test]
fn artist_without_id_still_lists_albums() {
    let mut db = Db::memory().unwrap();
    let a = db.add_item("album", "al-x", "X", None, None).unwrap();
    let mut s = song("1", "x");
    s.artist_id = None;
    db.set_item_songs(a, &[s]).unwrap();
    db.mark_downloaded("1", "music/1.mp3", 10, None).unwrap();
    let artist = &db.artists().unwrap()[0];
    assert_eq!(artist.id, "Blondie");
    assert_eq!(db.albums(Some(&artist.id)).unwrap().len(), 1);
}

#[test]
fn library_groups_downloaded_songs() {
    let mut db = Db::memory().unwrap();
    let a = db.add_item("artist", "ar-1", "Blondie", None, None).unwrap();
    db.set_item_songs(a, &[song("1", "x"), song("2", "x"), song("3", "y")]).unwrap();
    for id in ["1", "2", "3"] {
        db.mark_downloaded(id, &format!("music/{id}.mp3"), 10, None).unwrap();
    }
    let albums = db.albums(None).unwrap();
    assert_eq!(albums.len(), 2);
    assert_eq!(albums[0].song_count, 2);
    let artists = db.artists().unwrap();
    assert_eq!((artists[0].album_count, artists[0].song_count), (2, 3));
    assert_eq!(db.album_songs("al-x").unwrap().len(), 2);
    assert_eq!(db.storage().unwrap(), (3, 30, 0));
}

#[test]
fn upgrades_a_library_from_before_migrations() {
    let dir = crate::testing::TempDir::new();
    let path = dir.0.join("old.db");
    {
        // The schema exactly as the first build created it, with a song in it.
        let c = Connection::open(&path).unwrap();
        c.execute_batch(MIGRATIONS[0]).unwrap();
        c.execute("insert into songs(id, title, local_file) values ('s1', 'Old', 'music/s1.mp3')", []).unwrap();
        c.execute("insert into settings(key, value) values ('presets', '1'), ('url', 'https://Old.example/')", []).unwrap();
        c.execute("insert into items(kind, ref, name, added_at) values ('playlist', '7', 'Mix', 0)", []).unwrap();
        assert_eq!(c.query_row("pragma user_version", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
    }
    let db = Db::open(&path).unwrap();
    assert_eq!(db.schema_version().unwrap(), MIGRATIONS.len() as i64);
    assert_eq!(db.song("s1").unwrap().unwrap().song.title, "Old");
    // Its items are known to be from the server it was using.
    assert_eq!(db.items(None).unwrap()[0].server.as_deref(), Some("https://old.example"));
    // The new columns are there and the song is waiting to be analysed.
    assert_eq!(db.songs_to_analyze().unwrap(), vec![("s1".to_string(), "music/s1.mp3".to_string())]);
    drop(db);
    // Opening again is a no-op.
    assert_eq!(Db::open(&path).unwrap().schema_version().unwrap(), MIGRATIONS.len() as i64);
}

#[test]
fn analysis_is_stored_and_reset_by_a_new_download() {
    let mut db = Db::memory().unwrap();
    let a = db.add_item("album", "al-x", "X", None, None).unwrap();
    db.set_item_songs(a, &[song("1", "x"), song("2", "x")]).unwrap();
    db.mark_downloaded("1", "music/1.flac", 10, None).unwrap();
    db.mark_downloaded("2", "music/2.flac", 10, None).unwrap();
    assert_eq!(db.analysis_pending().unwrap(), 2);
    let result = crate::analysis::Analysis {
        bands: Vec::new(),
        loudness: -9.5,
        peak: 0.98,
        gain_db: -6.5,
        waveform: vec![1, 2, 3],
        seconds: 200.0,
        decoded: 1.0,
    };
    db.set_analysis("1", &result).unwrap();
    db.set_analysis_failed("2").unwrap();
    assert_eq!(db.analysis_pending().unwrap(), 0);
    let got = db.analysis("1").unwrap().unwrap();
    assert_eq!((got.gain_db, got.waveform.clone()), (-6.5, vec![1, 2, 3]));
    assert!(db.analysis("2").unwrap().is_none(), "a failed analysis gives no gain");
    // Downloading again measures again.
    db.mark_downloaded("1", "music/1.flac", 10, None).unwrap();
    assert!(db.analysis("1").unwrap().is_none());
    assert_eq!(db.analysis_pending().unwrap(), 1);
}

#[test]
fn cycles_remember_plays_and_are_forgotten_with_their_item() {
    let db = Db::memory().unwrap();
    let id = db.add_item("playlist", "p1", "Car", None, None).unwrap();
    db.cycle_mark("playlist:p1", "a").unwrap();
    db.cycle_mark("playlist:p1", "b").unwrap();
    db.cycle_mark("playlist:p1", "a").unwrap();
    db.cycle_mark("smart:3", "z").unwrap();
    assert_eq!(db.cycle_played("playlist:p1").unwrap().len(), 2);
    assert_eq!(db.cycle_last("playlist:p1").unwrap().as_deref(), Some("a"));
    db.cycle_reset("playlist:p1").unwrap();
    assert!(db.cycle_played("playlist:p1").unwrap().is_empty());
    assert_eq!(db.cycle_last("playlist:p1").unwrap().as_deref(), Some("a"), "kept across a reset");
    db.cycle_mark("playlist:p1", "c").unwrap();
    db.remove_item(id).unwrap();
    assert!(db.cycle_played("playlist:p1").unwrap().is_empty());
    assert!(db.cycle_last("playlist:p1").unwrap().is_none());
    assert_eq!(db.cycle_played("smart:3").unwrap().len(), 1, "other collections untouched");
}

#[test]
fn damaged_files_are_listed_worst_first() {
    let mut db = Db::memory().unwrap();
    let a = db.add_item("album", "al-x", "X", None, None).unwrap();
    db.set_item_songs(a, &[song("1", "x"), song("2", "x"), song("3", "x")]).unwrap();
    for id in ["1", "2", "3"] {
        db.mark_downloaded(id, &format!("music/{id}.m4a"), 10, None).unwrap();
    }
    let partial = crate::analysis::Analysis {
        bands: Vec::new(),
        loudness: -12.0, peak: 0.9, gain_db: -4.0, waveform: vec![], seconds: 100.0, decoded: 0.55,
    };
    db.set_analysis("1", &partial).unwrap();
    db.set_analysis_failed("2").unwrap();
    db.set_analysis("3", &crate::analysis::Analysis { decoded: 1.0, ..partial.clone() }).unwrap();
    let damaged: Vec<(String, f64)> = db.damaged_songs().unwrap().into_iter().map(|(s, d)| (s.song.id, d)).collect();
    assert_eq!(damaged, vec![("2".to_string(), 0.0), ("1".to_string(), 0.55)]);
    assert!(db.analysis("1").unwrap().is_some(), "a mostly readable file is still levelled");
    // A fresh download clears the mark.
    db.mark_downloaded("1", "music/1.m4a", 10, None).unwrap();
    assert_eq!(db.damaged_songs().unwrap().len(), 1);
}
