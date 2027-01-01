//! Tries the Jellyfin photos against a real server, then signs out:
//!
//!     cargo run --example jellyfin -- https://jellyfin.example.com [photo.jpg]
//!
//! `photo.jpg` is where to put a photo it fetched.

use base64::Engine;
use serde_json::{json, Value};
use std::{error::Error, time::Duration};
use veyra_core::api::Core;

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = std::env::args().skip(1);
    let url = args.next().ok_or("which server?")?;
    let dir = std::env::temp_dir().join(format!("veyra-jellyfin-{}", std::process::id()));
    let core = Core::open(&dir)?;
    let started = core.call("jellyfin_start", &json!({ "url": url, "device": "Veyra probe" }))?;
    println!("Approve this code in Jellyfin: {}", started["code"].as_str().unwrap_or("?"));
    let login = loop {
        std::thread::sleep(Duration::from_secs(2));
        let login = core.call("jellyfin_check", &json!({ "waiting": started["waiting"] }))?;
        if login != Value::Null {
            break login;
        }
    };
    println!("Signed in as {}", login["user"]);
    println!("Albums: {}", core.call("jellyfin_albums", &json!({ "login": login }))?);
    let ids = core.call("jellyfin_random", &json!({ "login": login }))?;
    println!("{} random photos", ids.as_array().map_or(0, Vec::len));
    for id in ids.as_array().into_iter().flatten().take(5) {
        let photo = core.call("jellyfin_photo", &json!({ "login": login, "id": id }))?;
        let photo = base64::engine::general_purpose::STANDARD.decode(photo.as_str().unwrap_or(""))?;
        println!("  {id}: {} bytes", photo.len());
        if let Some(out) = args.next() {
            std::fs::write(out, photo)?;
        }
    }
    core.call("jellyfin_sign_out", &json!({ "login": login }))?;
    let after = core.call("jellyfin_random", &json!({ "login": login }));
    println!("Signed out; the login now gives: {}", after.err().map_or("photos still!".into(), |e| e.message));
    std::fs::remove_dir_all(dir)?;
    Ok(())
}
