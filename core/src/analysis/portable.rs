//! Decoding with symphonia: pure Rust, so it works anywhere (the Linux CI
//! tests, and as a fallback on Apple platforms).

use super::{Analysis, Meter};
use crate::error::{Error, Result};
use std::fs::File;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::errors::Error as DecodeError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, TrackType};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

pub fn analyze(path: &Path, cancel: &AtomicBool) -> Result<Analysis> {
    let file = File::open(path)?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let mut format = symphonia::default::get_probe()
        .probe(&hint, mss, FormatOptions::default(), MetadataOptions::default())
        .map_err(|e| Error::new(format!("can't read this file's format: {e}")))?;
    let track = format.default_track(TrackType::Audio).ok_or_else(|| Error::new("no audio in this file"))?;
    let track_id = track.id;
    let expected_frames = track.num_frames;
    let params = track
        .codec_params
        .as_ref()
        .and_then(|p| p.audio())
        .ok_or_else(|| Error::new("no audio in this file"))?
        .clone();
    let mut decoder = symphonia::default::get_codecs()
        .make_audio_decoder(&params, &AudioDecoderOptions::default())
        .map_err(|e| Error::new(format!("can't decode this file: {e}")))?;

    let mut meter: Option<Meter> = None;
    let mut samples: Vec<f32> = Vec::new();
    let (mut packets, mut failed) = (0u64, 0u64);
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(Error::cancelled());
        }
        let packet = match format.next_packet() {
            Ok(Some(p)) => p,
            Ok(None) => break,
            // A damaged or truncated tail: measure what decoded (and judge
            // how much that was below).
            Err(DecodeError::IoError(_)) => break,
            Err(e) => return Err(Error::new(format!("can't read this file: {e}"))),
        };
        if packet.track_id != track_id {
            continue;
        }
        packets += 1;
        let buf = match decoder.decode(&packet) {
            Ok(b) => b,
            // A bad packet is skipped; a file where many are bad is refused below.
            Err(DecodeError::DecodeError(_)) | Err(DecodeError::IoError(_)) => {
                failed += 1;
                continue;
            }
            Err(e) => return Err(Error::new(format!("can't decode this file: {e}"))),
        };
        let spec = buf.spec();
        let (channels, rate) = (spec.channels().count(), spec.rate());
        let m = match meter.as_mut() {
            Some(m) if m.channels() == channels && m.rate() == rate => m,
            // The format changed mid-file (rare): keep measuring the first.
            Some(_) => continue,
            None => meter.insert(Meter::new(channels, rate)?),
        };
        samples.resize(buf.samples_interleaved(), 0.0);
        buf.copy_to_slice_interleaved(&mut samples);
        m.push(&samples)?;
    }
    let meter = meter.ok_or_else(|| Error::new("no audio could be decoded"))?;
    // Two ways a file is damaged: packets that won't decode, and a file
    // that ends before the length it declares. The worse one counts.
    let packets_ok = if packets > 0 { 1.0 - failed as f64 / packets as f64 } else { 1.0 };
    let length_ok = super::decoded_fraction(meter.frames(), expected_frames)?;
    let decoded = packets_ok.min(length_ok);
    if decoded < super::MIN_DECODED {
        return Err(Error::new(format!("{failed} of {packets} packets wouldn't decode")));
    }
    let mut a = meter.finish()?;
    a.decoded = if decoded < super::COMPLETE { decoded } else { 1.0 };
    Ok(a)
}

/// How long the file says it is (seconds), from its headers alone, without
/// decoding. None if it doesn't say. (Checks Apple's decoder's results.)
#[cfg_attr(not(all(target_vendor = "apple", not(feature = "portable-only"))), allow(dead_code))]
pub fn declared_seconds(path: &Path) -> Option<f64> {
    let file = File::open(path).ok()?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let format = symphonia::default::get_probe()
        .probe(&hint, mss, FormatOptions::default(), MetadataOptions::default())
        .ok()?;
    let track = format.default_track(TrackType::Audio)?;
    let rate = track.codec_params.as_ref()?.audio()?.sample_rate?;
    Some(track.num_frames? as f64 / rate as f64)
}
