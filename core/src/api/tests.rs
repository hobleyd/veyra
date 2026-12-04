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
