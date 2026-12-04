//! Runs the engine against a real server from the Mac, with no phone.
//!
//!   VEYRA_USER=dave VEYRA_PASSWORD=... cargo run --example probe -- ping
//!   ... cargo run --example probe -- genres
//!   ... cargo run --example probe -- smart '{"fromYear":1980,"toYear":1989,"limit":50}'
//!   ... cargo run --example probe -- sync playlist <id>      (downloads into ./probe-data)
//!   cargo run --release --example probe -- analyze FILE...    (loudness; no server needed)
//!
//! VEYRA_URL defaults to https://airsonic.sharpblue.com.au.

use serde_json::{json, Value};
use veyra_core::api::Core;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("analyze") {
        // Loudness and waveform of local files: no server needed.
        for path in &args[1..] {
            let start = std::time::Instant::now();
            match veyra_core::analysis::analyze(std::path::Path::new(path), &Default::default()) {
                Ok(a) => println!(
                    "{:>6.1} LUFS  peak {:>5.1} dBTP  gain {:>+5.1} dB  -> {:>6.1} LUFS  {:>5.0}s audio in {:>5.2}s  {:>4.0}% decoded  {}",
                    a.loudness, 20.0 * a.peak.log10(), a.gain_db, a.loudness + a.gain_db, a.seconds,
                    start.elapsed().as_secs_f64(), a.decoded * 100.0, path
                ),
                Err(e) => println!("error: {e}  {path}"),
            }
        }
        return;
    }
    let url = std::env::var("VEYRA_URL").unwrap_or_else(|_| "https://airsonic.sharpblue.com.au".into());
    let user = std::env::var("VEYRA_USER").expect("set VEYRA_USER");
    let pass = std::env::var("VEYRA_PASSWORD").expect("set VEYRA_PASSWORD");
    let core = Core::open("probe-data").expect("open");
    core.call("configure", &json!({"url": url, "username": user, "password": pass})).unwrap();

    let call = |m: &str, a: Value| match core.call(m, &a) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("{m} failed: {e} (code {:?})", e.code);
            std::process::exit(1);
        }
    };
    match args.first().map(String::as_str).unwrap_or("ping") {
        "ping" => println!("{}", call("ping", json!({}))),
        "genres" => {
            for g in call("genres", json!({})).as_array().unwrap() {
                println!("{:>6} songs  {}", g["songCount"], g["value"].as_str().unwrap_or(""));
            }
        }
        "playlists" => {
            for p in call("playlists", json!({})).as_array().unwrap() {
                println!("{}  {}  ({} songs)", p["id"], p["name"], p["songCount"]);
            }
        }
        "smart" => {
            let rule: Value = serde_json::from_str(args.get(1).expect("rule JSON")).expect("rule JSON");
            let r = call("smart_preview", json!({ "rule": rule }));
            println!("{} songs, about {} MB", r["count"], r["bytes"].as_i64().unwrap_or(0) / 1_000_000);
            for s in r["songs"].as_array().unwrap().iter().take(20) {
                println!("  {} — {} ({})", s["title"].as_str().unwrap_or(""), s["artist"].as_str().unwrap_or(""), s["year"]);
            }
        }
        "sync" => {
            let (kind, id) = (args.get(1).expect("kind"), args.get(2).expect("id"));
            call("sync_add", json!({"kind": kind, "ref": id, "name": format!("{kind} {id}")}));
            call("sync_start", json!({}));
            loop {
                std::thread::sleep(std::time::Duration::from_millis(500));
                let s = call("sync_status", json!({}));
                eprint!("\r{} {}/{} {:<60}", s["phase"], s["done"], s["total"], s["current"].as_str().unwrap_or(""));
                if s["running"] == json!(false) {
                    println!("\n{}", s["result"]);
                    for e in s["errors"].as_array().unwrap() {
                        println!("  {e}");
                    }
                    break;
                }
            }
            println!("{}", call("storage", json!({})));
        }
        other => eprintln!("unknown command {other}"),
    }
}
