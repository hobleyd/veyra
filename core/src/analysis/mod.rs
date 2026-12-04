//! Loudness and waveform analysis of downloaded songs.
//!
//! Every song is decoded once, after it's downloaded, and measured the way
//! broadcasters do (EBU R128 integrated loudness, plus true peak). Playback
//! then turns each song up or down to the same target, so a quiet 1970s
//! master and a loud 2000s one sound equally loud.
//!
//! Turning a quiet song up can push its peaks past full scale. The player's
//! limiter (App/Core/AudioTap.swift) catches those moments, so the gain may
//! ask it for up to [`LIMITER_RANGE_DB`] of peak reduction; beyond that the
//! gain is capped instead, because heavier limiting audibly squashes the
//! music. So a very dynamic, very quiet song can still end up a little under
//! the target, but never distorted.
//!
//! The same pass records a waveform overview (the loudest sample in each of
//! [`WAVEFORM_BINS`] slices) for the Now Playing scrubber.
//!
//! Decoding: on Apple platforms with Apple's own decoders (`apple`), so the
//! measurement is of exactly what AVPlayer plays, in every format it plays;
//! elsewhere, or if Apple's decoder refuses a file, with symphonia
//! (`portable`). Both feed a [`Meter`].

#[cfg(target_vendor = "apple")]
mod apple;
mod portable;

use crate::error::{Error, Result};
use std::path::Path;
use std::sync::atomic::AtomicBool;

/// What every song is levelled to. Apple's Sound Check and most streaming
/// services sit between -14 and -16 LUFS; -16 leaves more room before the
/// peak cap stops quiet, dynamic songs from reaching it.
pub const TARGET_LUFS: f64 = -16.0;
/// The loudest a levelled song's true peak may be (dBTP).
pub const PEAK_CEILING_DB: f64 = -1.0;
/// How far past the ceiling a song's peaks may be pushed for the player's
/// limiter to bring back down (dB).
pub const LIMITER_RANGE_DB: f64 = 6.0;
/// Never turn anything up or down by more than this.
pub const MAX_BOOST_DB: f64 = 12.0;
pub const MAX_CUT_DB: f64 = -24.0;
pub const WAVEFORM_BINS: usize = 240;

#[derive(Debug, Clone, PartialEq)]
pub struct Analysis {
    /// Integrated loudness (LUFS).
    pub loudness: f64,
    /// True peak, as a linear factor of full scale (1.0 = 0 dBTP).
    pub peak: f64,
    /// The gain to play it at (dB).
    pub gain_db: f64,
    /// [`WAVEFORM_BINS`] values 0-255: each slice's peak, on a scale that
    /// shows quiet passages (square root of the linear peak).
    pub waveform: Vec<u8>,
    pub seconds: f64,
}

/// The gain that brings `loudness` to the target, with the true peak at most
/// [`LIMITER_RANGE_DB`] over the ceiling (for the limiter to catch).
pub fn track_gain_db(loudness: f64, peak: f64) -> f64 {
    if !loudness.is_finite() {
        // Silence (or nearly): leave it alone.
        return 0.0;
    }
    let mut gain = TARGET_LUFS - loudness;
    if peak > 0.0 {
        let headroom = PEAK_CEILING_DB + LIMITER_RANGE_DB - 20.0 * peak.log10();
        gain = gain.min(headroom);
    }
    gain.clamp(MAX_CUT_DB, MAX_BOOST_DB)
}

/// Shrinks per-block peaks to exactly `bins` values.
fn bin_waveform(blocks: &[f32], bins: usize) -> Vec<u8> {
    if blocks.is_empty() {
        return vec![0; bins];
    }
    (0..bins)
        .map(|i| {
            let start = (i * blocks.len() / bins).min(blocks.len() - 1);
            let end = ((i + 1) * blocks.len() / bins).max(start + 1).min(blocks.len());
            let peak = blocks[start..end].iter().cloned().fold(0.0f32, f32::max);
            (peak.clamp(0.0, 1.0).sqrt() * 255.0).round() as u8
        })
        .collect()
}

/// Measures interleaved float samples as a decoder hands them over.
pub struct Meter {
    meter: ebur128::EbuR128,
    channels: usize,
    rate: u32,
    /// Peaks of 50 ms blocks, binned at the end (the length isn't always
    /// known up front).
    blocks: Vec<f32>,
    block_peak: f32,
    block_fill: usize,
    block_len: usize,
    frames: u64,
}

impl Meter {
    pub fn new(channels: usize, rate: u32) -> Result<Meter> {
        if channels == 0 || rate == 0 {
            return Err(Error::new("no audio in this file"));
        }
        let meter = ebur128::EbuR128::new(channels as u32, rate, ebur128::Mode::I | ebur128::Mode::TRUE_PEAK)
            .map_err(|e| Error::new(format!("can't measure loudness: {e:?}")))?;
        Ok(Meter {
            meter,
            channels,
            rate,
            blocks: Vec::new(),
            block_peak: 0.0,
            block_fill: 0,
            block_len: (rate as usize / 20).max(1),
            frames: 0,
        })
    }

    pub fn channels(&self) -> usize {
        self.channels
    }

    pub fn rate(&self) -> u32 {
        self.rate
    }

    /// `samples` is interleaved, a whole number of frames.
    pub fn push(&mut self, samples: &[f32]) -> Result<()> {
        let samples = &samples[..samples.len() - samples.len() % self.channels];
        self.meter.add_frames_f32(samples).map_err(|e| Error::new(format!("can't measure loudness: {e:?}")))?;
        for frame in samples.chunks_exact(self.channels) {
            for s in frame {
                self.block_peak = self.block_peak.max(s.abs());
            }
            self.block_fill += 1;
            if self.block_fill == self.block_len {
                self.blocks.push(self.block_peak);
                self.block_peak = 0.0;
                self.block_fill = 0;
            }
        }
        self.frames += (samples.len() / self.channels) as u64;
        Ok(())
    }

    pub fn finish(mut self) -> Result<Analysis> {
        if self.frames == 0 {
            return Err(Error::new("no audio could be decoded"));
        }
        if self.block_fill > 0 {
            self.blocks.push(self.block_peak);
        }
        let loudness = self.meter.loudness_global().unwrap_or(f64::NEG_INFINITY);
        let peak = (0..self.channels as u32).filter_map(|c| self.meter.true_peak(c).ok()).fold(0.0f64, f64::max);
        Ok(Analysis {
            loudness,
            peak,
            gain_db: track_gain_db(loudness, peak),
            waveform: bin_waveform(&self.blocks, WAVEFORM_BINS),
            seconds: self.frames as f64 / self.rate as f64,
        })
    }
}

/// Decodes and measures the file at `path`. Stops with
/// [`Error::cancelled`] once `cancel` is set.
pub fn analyze(path: &Path, cancel: &AtomicBool) -> Result<Analysis> {
    #[cfg(target_vendor = "apple")]
    {
        match apple::analyze(path, cancel) {
            Ok(a) => Ok(a),
            Err(e) if e.is_cancelled() => Err(e),
            // Apple's decoder refused it: try the portable one before giving up.
            Err(apple) => portable::analyze(path, cancel).map_err(|portable| {
                if portable.is_cancelled() {
                    portable
                } else {
                    Error::new(format!("{apple}; {portable}"))
                }
            }),
        }
    }
    #[cfg(not(target_vendor = "apple"))]
    portable::analyze(path, cancel)
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::testing::TempDir;

    /// Writes a 16-bit stereo WAV of a sine at `dbfs` (peak) for `seconds`.
    pub fn write_sine_wav(path: &Path, freq: f64, dbfs: f64, seconds: f64) {
        let rate = 48_000u32;
        let frames = (seconds * rate as f64) as u32;
        let amp = 10f64.powf(dbfs / 20.0);
        let mut data = Vec::with_capacity(frames as usize * 4);
        for i in 0..frames {
            let v = (amp * (2.0 * std::f64::consts::PI * freq * i as f64 / rate as f64).sin() * 32767.0) as i16;
            data.extend_from_slice(&v.to_le_bytes());
            data.extend_from_slice(&v.to_le_bytes());
        }
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
        wav.extend_from_slice(&2u16.to_le_bytes()); // stereo
        wav.extend_from_slice(&rate.to_le_bytes());
        wav.extend_from_slice(&(rate * 4).to_le_bytes());
        wav.extend_from_slice(&4u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
        wav.extend_from_slice(&data);
        std::fs::write(path, wav).unwrap();
    }

    fn tone(dir: &TempDir, dbfs: f64) -> std::path::PathBuf {
        let p = dir.0.join(format!("tone{dbfs}.wav"));
        write_sine_wav(&p, 1000.0, dbfs, 5.0);
        p
    }

    fn measure(dbfs: f64) -> Analysis {
        let dir = TempDir::new();
        analyze(&tone(&dir, dbfs), &AtomicBool::new(false)).unwrap()
    }

    #[test]
    fn reference_tone_reads_minus_23_lufs() {
        // EBU Tech 3341, test case 1: a stereo 1 kHz sine at -23 dBFS reads
        // -23.0 LUFS (±0.1).
        let a = measure(-23.0);
        assert!((a.loudness + 23.0).abs() < 0.1, "read {}", a.loudness);
        assert!((a.seconds - 5.0).abs() < 0.01);
    }

    #[test]
    fn both_decoders_agree() {
        let dir = TempDir::new();
        let p = tone(&dir, -18.0);
        let portable = portable::analyze(&p, &AtomicBool::new(false)).unwrap();
        assert!((portable.loudness + 18.0).abs() < 0.1, "portable read {}", portable.loudness);
        #[cfg(target_vendor = "apple")]
        {
            let apple = apple::analyze(&p, &AtomicBool::new(false)).unwrap();
            assert!((apple.loudness - portable.loudness).abs() < 0.05, "{} vs {}", apple.loudness, portable.loudness);
            assert!((apple.seconds - portable.seconds).abs() < 0.01);
            assert_eq!(apple.waveform.len(), WAVEFORM_BINS);
        }
    }

    #[test]
    fn quieter_by_6_db_gets_6_db_more_gain() {
        let loud = measure(-20.0);
        let quiet = measure(-26.0);
        assert!(((quiet.gain_db - loud.gain_db) - 6.0).abs() < 0.1, "{} vs {}", quiet.gain_db, loud.gain_db);
        // Both land on the target.
        assert!((loud.loudness + loud.gain_db - TARGET_LUFS).abs() < 0.1);
    }

    #[test]
    fn gain_leaves_the_limiter_at_most_its_range() {
        // A loud-peaked but quiet-on-average song: wants +10 dB; the peak
        // (-2 dBTP) allows +1 to the ceiling, plus the limiter's 6.
        assert!((track_gain_db(-26.0, 10f64.powf(-2.0 / 20.0)) - 7.0).abs() < 1e-9);
        // A quiet song with room to spare reaches the target exactly.
        assert!((track_gain_db(-20.0, 10f64.powf(-12.0 / 20.0)) - 4.0).abs() < 1e-9);
        // A loud master is turned down.
        assert!((track_gain_db(-8.0, 1.0) - (-8.0)).abs() < 1e-9);
        // Silence is left alone; extremes are clamped.
        assert_eq!(track_gain_db(f64::NEG_INFINITY, 0.0), 0.0);
        assert_eq!(track_gain_db(-60.0, 0.001), MAX_BOOST_DB);
        let a = measure(-6.0);
        let peak_after = 20.0 * a.peak.log10() + a.gain_db;
        assert!(peak_after <= PEAK_CEILING_DB + LIMITER_RANGE_DB + 1e-6);
    }

    #[test]
    fn waveform_has_fixed_size_and_follows_level() {
        let a = measure(-6.0);
        assert_eq!(a.waveform.len(), WAVEFORM_BINS);
        let expected = (10f64.powf(-6.0 / 20.0).sqrt() * 255.0) as i32;
        assert!(a.waveform.iter().all(|&v| (v as i32 - expected).abs() <= 2), "{:?}", &a.waveform[..4]);
        assert_eq!(bin_waveform(&[], 4), vec![0, 0, 0, 0]);
        assert_eq!(bin_waveform(&[1.0, 0.0], 4), vec![255, 255, 0, 0]);
    }

    #[test]
    fn meter_handles_mono_and_ragged_buffers() {
        let mut m = Meter::new(1, 48_000).unwrap();
        let block: Vec<f32> = (0..4801).map(|i| (i as f32 * 0.1).sin() * 0.5).collect();
        m.push(&block).unwrap();
        let a = m.finish().unwrap();
        assert!((a.seconds - 4801.0 / 48_000.0).abs() < 1e-9);
        assert!(Meter::new(0, 48_000).is_err());
        assert!(Meter::new(2, 48_000).unwrap().finish().is_err(), "nothing pushed");
    }

    #[test]
    fn garbage_is_an_error_not_a_crash() {
        let dir = TempDir::new();
        let p = dir.0.join("junk.mp3");
        std::fs::write(&p, b"not audio at all").unwrap();
        assert!(analyze(&p, &AtomicBool::new(false)).is_err());
        assert!(analyze(&dir.0.join("missing.flac"), &AtomicBool::new(false)).is_err());
    }

    #[test]
    fn cancels() {
        let dir = TempDir::new();
        let p = tone(&dir, -10.0);
        assert!(analyze(&p, &AtomicBool::new(true)).unwrap_err().is_cancelled());
    }
}
