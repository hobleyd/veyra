//! The API end to end, against a scripted server.

use super::*;
use serde_json::{json, Value};
use std::sync::Arc;
use crate::testing::{ok, FakeServer, TempDir};

fn core() -> (Arc<FakeServer>, Core, TempDir) {
    let s = FakeServer::new();
    let dir = TempDir::new();
    let core = Core::with_transport(&dir.0, s.clone()).unwrap();
    core.call("configure", &json!({"url": "https://m.example", "username": "u", "password": "p"})).unwrap();
    (s, core, dir)
}

#[test]
fn needs_a_server_first() {
    let dir = TempDir::new();
    let core = Core::with_transport(&dir.0, FakeServer::new()).unwrap();
    let e = core.call("artists", &json!({})).unwrap_err();
    assert!(e.message.contains("Settings"));
}

#[test]
fn end_to_end_sync_then_library() {
    let (s, core, dir) = core();
    s.reply("ping", &ok(""));
    s.reply(
        "getPlaylists",
        &ok(r#""playlists":{"playlist":[{"id":"p1","name":"Car","songCount":2,"coverArt":"pl-p1"}]}"#),
    );
    s.reply(
        "getPlaylist",
        &ok(r#""playlist":{"id":"p1","name":"Car","entry":[
            {"id":"s1","title":"Atomic","artist":"Blondie","artistId":"ar1","album":"Eat to the Beat","albumId":"al1","suffix":"mp3","coverArt":"al1"},
            {"id":"s2","title":"Heart of Glass","artist":"Blondie","artistId":"ar1","album":"Parallel Lines","albumId":"al2","suffix":"mp3"}
        ]}"#),
    );
    s.file("stream", &["id=s1"], b"ID3a", "audio/mpeg");
    s.file("stream", &["id=s2"], b"ID3b", "audio/mpeg");
    s.file("getCoverArt", &[], b"IMG", "image/jpeg");

    let lists = core.call("playlists", &json!({})).unwrap();
    assert_eq!(lists[0]["synced"], Value::Null);
    assert!(lists[0]["coverUrl"].as_str().unwrap().contains("getCoverArt"));

    let id = core.call("sync_add", &json!({"kind":"playlist","ref":"p1","name":"Car","coverArt":"pl-p1"})).unwrap();
    assert_eq!(core.call("playlists", &json!({})).unwrap()[0]["synced"], id);

    core.call("sync_start", &json!({})).unwrap();
    core.wait_for_sync();
    let status = core.call("sync_status", &json!({})).unwrap();
    assert_eq!(status["result"], "Downloaded 2 songs", "{status}");

    let pl = core.call("lib_items", &json!({"kind":"playlist"})).unwrap();
    assert_eq!(pl[0]["downloaded"], 2);
    assert!(pl[0]["coverPath"].as_str().unwrap().ends_with("covers/pl-p1.img"));
    let songs = core.call("lib_item_songs", &json!({"id": id})).unwrap();
    let path = songs[0]["localPath"].as_str().unwrap();
    assert!(path.starts_with(dir.0.to_str().unwrap()) && path.ends_with("music/s1.mp3"));
    assert_eq!(core.call("lib_artists", &json!({})).unwrap()[0]["songCount"], 2);
    assert_eq!(core.call("lib_albums", &json!({})).unwrap().as_array().unwrap().len(), 2);
    assert_eq!(core.call("storage", &json!({})).unwrap()["songs"], 2);

    core.call("sync_remove", &json!({"id": id})).unwrap();
    assert_eq!(core.call("storage", &json!({})).unwrap()["songs"], 0);
    assert!(!std::path::Path::new(path).exists());
}

#[test]
fn scrobbles_queue_when_offline_and_flush_on_sync() {
    let (s, core, _dir) = core();
    let sent = core.call("scrobble", &json!({"id":"s1","time":1000})).unwrap();
    assert_eq!(sent, json!(false));
    s.reply("ping", &ok(""));
    s.reply("scrobble", &ok(""));
    core.call("sync_start", &json!({})).unwrap();
    core.wait_for_sync();
    assert_eq!(s.count("scrobble"), 2);
    assert!(core.db.lock().unwrap().scrobbles().unwrap().is_empty());
}

#[test]
fn smart_lists_save_and_delete() {
    let (_s, core, _dir) = core();
    let id = core
        .call("smart_save", &json!({"name":"Rock","rule":{"genres":["Rock"],"limit":200}}))
        .unwrap();
    let lists = core.call("smart_lists", &json!({})).unwrap();
    let rock = lists.as_array().unwrap().iter().find(|l| l["id"] == id).unwrap();
    assert_eq!(rock["description"], "Rock · up to 200 songs");
    core.call("sync_add", &json!({"kind":"smart","ref": id.to_string(),"name":"Rock"})).unwrap();
    core.call("smart_delete", &json!({"id": id})).unwrap();
    assert!(core.call("sync_items", &json!({})).unwrap().as_array().unwrap().is_empty());
}

#[test]
fn synced_songs_are_measured_and_levelled() {
    let (s, core, dir) = core();
    s.reply("ping", &ok(""));
    s.reply(
        "getAlbum",
        &ok(r#""album":{"id":"al1","name":"Tones","song":[
            {"id":"loud","title":"Loud","suffix":"wav","albumId":"al1"},
            {"id":"quiet","title":"Quiet","suffix":"wav","albumId":"al1"}
        ]}"#),
    );
    let wav = |name: &str, dbfs: f64| {
        let p = dir.0.join(name);
        crate::analysis::tests::write_sine_wav(&p, 1000.0, dbfs, 3.0);
        std::fs::read(p).unwrap()
    };
    s.file("stream", &["id=loud"], &wav("l.wav", -10.0), "audio/wav");
    s.file("stream", &["id=quiet"], &wav("q.wav", -22.0), "audio/wav");
    core.call("sync_add", &json!({"kind":"album","ref":"al1","name":"Tones"})).unwrap();
    core.call("sync_start", &json!({})).unwrap();
    core.wait_for_sync();
    let loud = core.call("song_analysis", &json!({"id":"loud"})).unwrap();
    let quiet = core.call("song_analysis", &json!({"id":"quiet"})).unwrap();
    let gain = |v: &Value| v["gainDb"].as_f64().unwrap();
    assert!((gain(&quiet) - gain(&loud) - 12.0).abs() < 0.2, "{loud} {quiet}");
    assert_eq!(quiet["waveform"].as_array().unwrap().len(), crate::analysis::WAVEFORM_BINS);
    assert_eq!(core.call("song_analysis", &json!({"id":"nope"})).unwrap(), Value::Null);
    // Levelling can be turned off and is on by default.
    assert_eq!(core.call("levelling", &json!({})).unwrap(), json!(true));
    core.call("set_levelling", &json!({"on": false})).unwrap();
    assert_eq!(core.call("settings", &json!({})).unwrap()["levelling"], json!(false));
}

#[test]
fn shuffle_cycle_survives_a_restart() {
    let dir = TempDir::new();
    let songs: Vec<String> = (0..6).map(|i| format!("s{i}")).collect();
    let order = |core: &Core, start: Option<&str>| -> Vec<String> {
        let mut args = json!({"collection": "playlist:p1", "songIds": songs});
        if let Some(s) = start {
            args["start"] = json!(s);
        }
        let v = core.call("cycle_order", &args).unwrap();
        serde_json::from_value(v["order"].clone()).unwrap()
    };
    let played: Vec<String> = {
        let core = Core::with_transport(&dir.0, FakeServer::new()).unwrap();
        let first = order(&core, None);
        assert_eq!(first.len(), 6);
        for id in &first[..4] {
            core.call("cycle_played", &json!({"collection": "playlist:p1", "id": id})).unwrap();
        }
        first[..4].to_vec()
        // The engine is dropped here: the app quits.
    };
    let core = Core::with_transport(&dir.0, FakeServer::new()).unwrap();
    let rest = order(&core, None);
    assert_eq!(rest.len(), 2, "only the two unplayed songs remain");
    assert!(rest.iter().all(|s| !played.contains(s)));
    for id in &rest {
        core.call("cycle_played", &json!({"collection": "playlist:p1", "id": id})).unwrap();
    }
    // Everything played: a new cycle of all six, not opening with the last.
    let v = core.call("cycle_order", &json!({"collection": "playlist:p1", "songIds": songs})).unwrap();
    assert_eq!(v["newCycle"], json!(true));
    let next: Vec<String> = serde_json::from_value(v["order"].clone()).unwrap();
    assert_eq!(next.len(), 6);
    assert_ne!(next[0], rest[1]);
}

#[test]
fn lyrics_are_looked_up_once_and_kept() {
    let (s, core, _dir) = core();
    let song = json!({"id": "s1", "title": "Atomic", "artist": "Blondie", "duration": 278});
    // Offline isn't "there are none": nothing is saved, so it's asked again.
    s.set_offline(true);
    assert!(core.call("lyrics", &song).is_err());
    s.set_offline(false);
    s.reply("lrclib/get", r#"{"duration":278,"syncedLyrics":"[00:12.50]Uh huh"}"#);
    let expected = json!({"source": "lrclib", "lines": [{"time": 12.5, "text": "Uh huh"}]});
    assert_eq!(core.call("lyrics", &song).unwrap(), expected);
    s.set_offline(true);
    assert_eq!(core.call("lyrics", &song).unwrap(), expected);
    assert_eq!(s.count("lrclib/get"), 1);
}

#[test]
fn generated_lyrics_are_kept_even_if_empty() {
    let (s, core, _dir) = core();
    let song = json!({"id": "s1", "title": "Atomic", "artist": "Blondie", "duration": 278});
    assert_eq!(core.call("lyrics", &song).unwrap()["source"], "none");
    assert_eq!(core.call("lyrics", &song).unwrap()["source"], "none");
    assert_eq!(s.count("lrclib/search"), 1, "a no is remembered");

    core.call("save_generated_lyrics", &json!({"id": "s1", "lines": [{"time": 1.0, "text": "Oh"}]})).unwrap();
    assert_eq!(core.call("lyrics", &song).unwrap(), json!({"source": "generated", "lines": [{"time": 1.0, "text": "Oh"}]}));
    core.call("save_generated_lyrics", &json!({"id": "s1", "lines": []})).unwrap();
    assert_eq!(core.call("lyrics", &song).unwrap(), json!({"source": "generated", "lines": []}));
    assert_eq!(s.count("lrclib/search"), 1);
}

#[test]
fn cast_urls_are_ones_a_chromecast_can_play() {
    let (_s, core, _dir) = core();
    let cast = |args: Value| core.call("cast_url", &args).unwrap();
    let flac = cast(json!({"id": "s1", "suffix": "FLAC", "coverArt": "al1"}));
    assert_eq!(flac["contentType"], "audio/flac");
    assert!(flac["url"].as_str().unwrap().contains("format=raw"));
    assert!(flac["coverUrl"].as_str().unwrap().contains("getCoverArt"));
    assert_eq!(cast(json!({"id": "s1", "suffix": "m4a", "bitRate": 256}))["contentType"], "audio/mp4");
    // Apple Lossless and the unknown are converted.
    for args in [json!({"id": "s1", "suffix": "m4a", "bitRate": 900}), json!({"id": "s1", "suffix": "ape"}), json!({"id": "s1"})] {
        let c = cast(args);
        assert_eq!(c["contentType"], "audio/mpeg");
        assert!(c["url"].as_str().unwrap().contains("format=mp3"));
    }
    core.call("set_max_bitrate", &json!({"maxBitrate": 192})).unwrap();
    let limited = cast(json!({"id": "s1", "suffix": "flac"}));
    assert!(limited["url"].as_str().unwrap().contains("maxBitRate=192"));
}

#[test]
fn bands_follow_the_music() {
    let (_s, core, dir) = core();
    assert_eq!(core.call("song_bands", &json!({"id": "nope"})).unwrap(), Value::Null);
    for (name, hz, loudest) in [("low", 50.0, 0), ("middle", 600.0, 1), ("high", 9000.0, 2)] {
        let path = dir.0.join(format!("{name}.wav"));
        crate::analysis::tests::write_sine_wav(&path, hz, -12.0, 2.0);
        let a = crate::analysis::analyze(&path, &AtomicBool::new(false)).unwrap();
        assert_eq!(a.bands.len() as u32, 2 * crate::analysis::BANDS_HZ * 3);
        let last = &a.bands[a.bands.len() - 3..];
        assert_eq!((0..3).max_by_key(|i| last[*i]), Some(loudest), "{name}: {last:?}");
    }
}

#[test]
fn picks_words_to_search_photos_for() {
    let dir = TempDir::new();
    let core = Core::with_transport(&dir.0, FakeServer::new()).unwrap();
    let words = core.call("song_words", &json!({ "title": "Harbour Lights (Live)", "lyrics": ["A boat on the river", "boats"] })).unwrap();
    assert_eq!(words, json!({ "title": "Harbour Lights", "words": ["boat", "river"] }));
}
