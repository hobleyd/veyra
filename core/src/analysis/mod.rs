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
//! The same pass records a waveform overview for the Now Playing scrubber:
//! the loudness (RMS, in dBFS) of each of [`WAVEFORM_BINS`] slices. Peaks
//! would be useless: a modern master peaks at full scale almost everywhere,
//! which draws as a flat bar. The values are absolute; the app scales them
//! to each song's own range when drawing, so how it looks can change without
//! measuring every song again.
//!
//! Decoding: on Apple platforms with Apple's own decoders (`apple`), so the
//! measurement is of exactly what AVPlayer plays, in every format it plays;
//! elsewhere, or if Apple's decoder refuses a file, with symphonia
//! (`portable`). Both feed a [`Meter`].

#[cfg(all(target_vendor = "apple", not(feature = "portable-only")))]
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
pub const BANDS_HZ: u32 = 40;
/// The waveform's floor: slices this quiet or quieter (dBFS RMS) are 0.
pub const WAVEFORM_FLOOR_DB: f32 = -60.0;

#[derive(Debug, Clone, PartialEq)]
pub struct Analysis {
    /// Integrated loudness (LUFS).
    pub loudness: f64,
    /// True peak, as a linear factor of full scale (1.0 = 0 dBTP).
    pub peak: f64,
    /// The gain to play it at (dB).
    pub gain_db: f64,
    /// [`WAVEFORM_BINS`] values 0-255: each slice's RMS level, linear in dB
    /// from [`WAVEFORM_FLOOR_DB`] (0) to 0 dBFS (255).
    pub waveform: Vec<u8>,
    pub seconds: f64,
    /// Bass, middle and treble levels [`BANDS_HZ`] times a second (three
    /// bytes each time): what the slideshow on a TV moves to. 255 times the
    /// square root of the RMS level, which keeps quiet music from rounding away.
    pub bands: Vec<u8>,
    /// How much of the file decoded (1.0 = all). Less means the file is
    /// damaged: playback will stop or skip at the same place.
    pub decoded: f64,
}

/// A damaged file is still measured if at least this much of it decodes.
pub const MIN_DECODED: f64 = 0.5;
/// Less than this much decoded counts as damaged. (Not 1.0: the length a
/// variable-bitrate MP3 declares is only an estimate.)
pub const COMPLETE: f64 = 0.97;

/// How much of a file decoded, given the frames decoded and the frames it
/// says it has (if it says). Refuses a file below [`MIN_DECODED`].
pub fn decoded_fraction(decoded: u64, expected: Option<u64>) -> Result<f64> {
    let fraction = match expected {
        Some(n) if n > 0 => (decoded as f64 / n as f64).min(1.0),
        _ => 1.0,
    };
    if fraction < MIN_DECODED {
        return Err(Error::new(format!("only {:.0}% of the file decodes", fraction * 100.0)));
    }
    Ok(if fraction < COMPLETE { fraction } else { 1.0 })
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

/// Shrinks per-block energies (mean square) to exactly `bins` levels, each
/// 0-255 for [`WAVEFORM_FLOOR_DB`]..0 dBFS.
fn bin_waveform(blocks: &[f32], bins: usize) -> Vec<u8> {
    if blocks.is_empty() {
        return vec![0; bins];
    }
    (0..bins)
        .map(|i| {
            let start = (i * blocks.len() / bins).min(blocks.len() - 1);
            let end = ((i + 1) * blocks.len() / bins).max(start + 1).min(blocks.len());
            let energy = blocks[start..end].iter().sum::<f32>() / (end - start) as f32;
            let db = if energy > 0.0 { 10.0 * energy.log10() } else { WAVEFORM_FLOOR_DB };
            ((db.clamp(WAVEFORM_FLOOR_DB, 0.0) - WAVEFORM_FLOOR_DB) / -WAVEFORM_FLOOR_DB * 255.0).round() as u8
        })
        .collect()
}

/// The same two one-pole filters as BandSplitter in the app
/// (App/Visualizer/MusicAnalysis.swift), so the TV and the phone agree.
struct Bands {
    low_k: f32,
    mid_k: f32,
    low: f32,
    low_mid: f32,
    sums: [f32; 3],
    fill: usize,
    len: usize,
    out: Vec<u8>,
}

impl Bands {
    fn new(rate: u32) -> Bands {
        let k = |hz: f32| 1.0 - (-2.0 * std::f32::consts::PI * hz / rate as f32).exp();
        Bands {
            low_k: k(150.0),
            mid_k: k(2_000.0),
            low: 0.0,
            low_mid: 0.0,
            sums: [0.0; 3],
            fill: 0,
            len: (rate / BANDS_HZ).max(1) as usize,
            out: Vec::new(),
        }
    }

    fn add(&mut self, sample: f32) {
        self.low += self.low_k * (sample - self.low);
        self.low_mid += self.mid_k * (sample - self.low_mid);
        for (sum, v) in self.sums.iter_mut().zip([self.low, self.low_mid - self.low, sample - self.low_mid]) {
            *sum += v * v;
        }
        self.fill += 1;
        if self.fill == self.len {
            let n = self.len as f32;
            self.out.extend(self.sums.iter().map(|s| (255.0 * (s / n).sqrt().sqrt()).round().min(255.0) as u8));
            self.sums = [0.0; 3];
            self.fill = 0;
        }
    }
}

/// Measures interleaved float samples as a decoder hands them over.
pub struct Meter {
    meter: ebur128::EbuR128,
    channels: usize,
    rate: u32,
    /// Energy (mean square) of 50 ms blocks, binned at the end (the length
    /// isn't always known up front).
    blocks: Vec<f32>,
    block_energy: f32,
    block_fill: usize,
    block_len: usize,
    bands: Bands,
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
            block_energy: 0.0,
            block_fill: 0,
            block_len: (rate as usize / 20).max(1),
            bands: Bands::new(rate),
            frames: 0,
        })
    }

    /// Frames measured so far.
    pub fn frames(&self) -> u64 {
        self.frames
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
        let per_frame = 1.0 / self.channels as f32;
        for frame in samples.chunks_exact(self.channels) {
            self.block_energy += frame.iter().map(|s| s * s).sum::<f32>() * per_frame;
            self.bands.add(frame.iter().sum::<f32>() * per_frame);
            self.block_fill += 1;
            if self.block_fill == self.block_len {
                self.blocks.push(self.block_energy / self.block_len as f32);
                self.block_energy = 0.0;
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
            self.blocks.push(self.block_energy / self.block_fill as f32);
        }
        let loudness = self.meter.loudness_global().unwrap_or(f64::NEG_INFINITY);
        let peak = (0..self.channels as u32).filter_map(|c| self.meter.true_peak(c).ok()).fold(0.0f64, f64::max);
        Ok(Analysis {
            loudness,
            peak,
            gain_db: track_gain_db(loudness, peak),
            waveform: bin_waveform(&self.blocks, WAVEFORM_BINS),
            seconds: self.frames as f64 / self.rate as f64,
            bands: self.bands.out,
            decoded: 1.0,
        })
    }
}

/// Decodes and measures the file at `path`. Stops with
/// [`Error::cancelled`] once `cancel` is set.
pub fn analyze(path: &Path, cancel: &AtomicBool) -> Result<Analysis> {
    #[cfg(all(target_vendor = "apple", not(feature = "portable-only")))]
    {
        match apple::analyze(path, cancel) {
            Ok(mut a) => {
                // Apple's decoder takes some formats' length from the file's
                // actual size, so it can't see a truncated file. The length
                // the file declares can.
                if a.decoded >= COMPLETE {
                    if let Some(declared) = portable::declared_seconds(path).filter(|d| *d > 0.0) {
                        let fraction = a.seconds / declared;
                        if fraction < MIN_DECODED {
                            return Err(Error::new(format!("only {:.0}% of the file is there", fraction * 100.0)));
                        }
                        if fraction < COMPLETE {
                            a.decoded = fraction;
                        }
                    }
                }
                Ok(a)
            }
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
    #[cfg(not(all(target_vendor = "apple", not(feature = "portable-only"))))]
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
        #[cfg(all(target_vendor = "apple", not(feature = "portable-only")))]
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
    fn waveform_records_the_level_of_each_slice() {
        // A sine peaking at -6 dBFS has an RMS of -9 dBFS: 51 dB above the
        // -60 floor, so 51/60 of 255.
        let a = measure(-6.0);
        assert_eq!(a.waveform.len(), WAVEFORM_BINS);
        let expected = ((60.0 - 9.03) / 60.0 * 255.0) as i32;
        assert!(a.waveform.iter().all(|&v| (v as i32 - expected).abs() <= 1), "{:?} vs {expected}", &a.waveform[..4]);
        // Full scale, -30 dB, silence.
        assert_eq!(bin_waveform(&[1.0, 0.001, 0.0], 3), vec![255, 128, 0]);
        assert_eq!(bin_waveform(&[], 4), vec![0, 0, 0, 0]);
    }

    #[test]
    fn decoded_fraction_flags_truncated_files() {
        assert_eq!(decoded_fraction(1000, Some(1000)).unwrap(), 1.0);
        assert_eq!(decoded_fraction(980, Some(1000)).unwrap(), 1.0, "a VBR length estimate is close enough");
        assert!((decoded_fraction(600, Some(1000)).unwrap() - 0.6).abs() < 1e-9);
        assert!(decoded_fraction(400, Some(1000)).is_err());
        assert_eq!(decoded_fraction(400, None).unwrap(), 1.0, "unknown length: can't tell");
    }

    #[test]
    fn truncated_wav_is_reported_as_damaged() {
        let dir = TempDir::new();
        let p = tone(&dir, -12.0);
        let mut bytes = std::fs::read(&p).unwrap();
        // Keep the header (which still claims 5 seconds) and 70% of the audio.
        bytes.truncate(44 + (bytes.len() - 44) * 7 / 10);
        std::fs::write(&p, &bytes).unwrap();
        let a = analyze(&p, &AtomicBool::new(false)).unwrap();
        assert!((a.decoded - 0.7).abs() < 0.02, "decoded {}", a.decoded);
        let portable = portable::analyze(&p, &AtomicBool::new(false)).unwrap();
        assert!((portable.decoded - 0.7).abs() < 0.02, "portable decoded {}", portable.decoded);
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
