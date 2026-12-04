//! Decoding with Apple's own decoders (AudioToolbox's ExtAudioFile), the
//! same ones AVPlayer uses: every format the phone can play can be measured,
//! and the measurement is of exactly what will be heard.

use super::{Analysis, Meter};
use crate::error::{Error, Result};
use std::ffi::{c_void, CString};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

type OSStatus = i32;
type ExtAudioFileRef = *mut c_void;
type CFURLRef = *const c_void;

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct AudioStreamBasicDescription {
    sample_rate: f64,
    format_id: u32,
    format_flags: u32,
    bytes_per_packet: u32,
    frames_per_packet: u32,
    bytes_per_frame: u32,
    channels_per_frame: u32,
    bits_per_channel: u32,
    reserved: u32,
}

#[repr(C)]
struct AudioBuffer {
    number_channels: u32,
    data_byte_size: u32,
    data: *mut c_void,
}

#[repr(C)]
struct AudioBufferList {
    number_buffers: u32,
    buffers: [AudioBuffer; 1],
}

const fn fourcc(s: &[u8; 4]) -> u32 {
    ((s[0] as u32) << 24) | ((s[1] as u32) << 16) | ((s[2] as u32) << 8) | (s[3] as u32)
}

const K_AUDIO_FORMAT_LINEAR_PCM: u32 = fourcc(b"lpcm");
const K_AUDIO_FORMAT_FLAG_IS_FLOAT: u32 = 1 << 0;
const K_AUDIO_FORMAT_FLAG_IS_PACKED: u32 = 1 << 3;
const K_EXT_AUDIO_FILE_PROPERTY_FILE_DATA_FORMAT: u32 = fourcc(b"ffmt");
const K_EXT_AUDIO_FILE_PROPERTY_CLIENT_DATA_FORMAT: u32 = fourcc(b"cfmt");
const K_EXT_AUDIO_FILE_PROPERTY_FILE_LENGTH_FRAMES: u32 = fourcc(b"#frm");
const K_CF_ALLOCATOR_DEFAULT: *const c_void = std::ptr::null();

#[link(name = "AudioToolbox", kind = "framework")]
extern "C" {
    fn ExtAudioFileOpenURL(url: CFURLRef, file: *mut ExtAudioFileRef) -> OSStatus;
    fn ExtAudioFileDispose(file: ExtAudioFileRef) -> OSStatus;
    fn ExtAudioFileGetProperty(file: ExtAudioFileRef, id: u32, size: *mut u32, data: *mut c_void) -> OSStatus;
    fn ExtAudioFileSetProperty(file: ExtAudioFileRef, id: u32, size: u32, data: *const c_void) -> OSStatus;
    fn ExtAudioFileRead(file: ExtAudioFileRef, frames: *mut u32, data: *mut AudioBufferList) -> OSStatus;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFURLCreateFromFileSystemRepresentation(
        allocator: *const c_void,
        buffer: *const u8,
        len: isize,
        is_directory: u8,
    ) -> CFURLRef;
    fn CFRelease(cf: *const c_void);
}

/// Closes the file however `analyze` returns.
struct File(ExtAudioFileRef);

impl Drop for File {
    fn drop(&mut self) {
        unsafe {
            ExtAudioFileDispose(self.0);
        }
    }
}

fn check(status: OSStatus, what: &str) -> Result<()> {
    if status == 0 {
        Ok(())
    } else {
        Err(Error::new(format!("{what} failed (OSStatus {status})")))
    }
}

pub fn analyze(path: &Path, cancel: &AtomicBool) -> Result<Analysis> {
    let c_path = CString::new(path.as_os_str().as_encoded_bytes()).map_err(|_| Error::new("bad file name"))?;
    let file = unsafe {
        let url = CFURLCreateFromFileSystemRepresentation(
            K_CF_ALLOCATOR_DEFAULT,
            c_path.as_ptr() as *const u8,
            c_path.as_bytes().len() as isize,
            0,
        );
        if url.is_null() {
            return Err(Error::new("bad file name"));
        }
        let mut handle: ExtAudioFileRef = std::ptr::null_mut();
        let status = ExtAudioFileOpenURL(url, &mut handle);
        CFRelease(url);
        check(status, "opening the file")?;
        File(handle)
    };

    let mut source = AudioStreamBasicDescription::default();
    let mut size = std::mem::size_of::<AudioStreamBasicDescription>() as u32;
    check(
        unsafe {
            ExtAudioFileGetProperty(
                file.0,
                K_EXT_AUDIO_FILE_PROPERTY_FILE_DATA_FORMAT,
                &mut size,
                &mut source as *mut _ as *mut c_void,
            )
        },
        "reading the format",
    )?;
    let mut length: i64 = 0;
    let mut length_size = std::mem::size_of::<i64>() as u32;
    unsafe {
        ExtAudioFileGetProperty(
            file.0,
            K_EXT_AUDIO_FILE_PROPERTY_FILE_LENGTH_FRAMES,
            &mut length_size,
            &mut length as *mut _ as *mut c_void,
        );
    }
    let channels = source.channels_per_frame as usize;
    let rate = source.sample_rate.round() as u32;
    let mut meter = Meter::new(channels, rate)?;

    // Ask for interleaved 32-bit float at the file's own rate and channels.
    let client = AudioStreamBasicDescription {
        sample_rate: source.sample_rate,
        format_id: K_AUDIO_FORMAT_LINEAR_PCM,
        format_flags: K_AUDIO_FORMAT_FLAG_IS_FLOAT | K_AUDIO_FORMAT_FLAG_IS_PACKED,
        bytes_per_packet: 4 * channels as u32,
        frames_per_packet: 1,
        bytes_per_frame: 4 * channels as u32,
        channels_per_frame: channels as u32,
        bits_per_channel: 32,
        reserved: 0,
    };
    check(
        unsafe {
            ExtAudioFileSetProperty(
                file.0,
                K_EXT_AUDIO_FILE_PROPERTY_CLIENT_DATA_FORMAT,
                std::mem::size_of::<AudioStreamBasicDescription>() as u32,
                &client as *const _ as *const c_void,
            )
        },
        "setting up decoding",
    )?;

    const FRAMES: usize = 8192;
    let mut buf = vec![0f32; FRAMES * channels];
    let mut decoded: i64 = 0;
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(Error::cancelled());
        }
        let mut list = AudioBufferList {
            number_buffers: 1,
            buffers: [AudioBuffer {
                number_channels: channels as u32,
                data_byte_size: (buf.len() * 4) as u32,
                data: buf.as_mut_ptr() as *mut c_void,
            }],
        };
        let mut frames = FRAMES as u32;
        let status = unsafe { ExtAudioFileRead(file.0, &mut frames, &mut list) };
        if status != 0 {
            // A damaged file: if most of it decoded, its loudness is known
            // well enough (playback will stop at the same place anyway).
            // A damaged file: if enough of it decoded, its loudness is known
            // well enough (playback stops at the same place anyway).
            if length > 0 {
                let fraction = super::decoded_fraction(decoded as u64, Some(length as u64))
                    .map_err(|_| Error::new(format!("decoding failed at {:.0}% (OSStatus {status})", 100.0 * decoded as f64 / length as f64)))?;
                let mut a = meter.finish()?;
                a.decoded = fraction.min(super::COMPLETE - 1e-9);
                return Ok(a);
            }
            check(status, "decoding")?;
        }
        if frames == 0 {
            break;
        }
        decoded += frames as i64;
        meter.push(&buf[..frames as usize * channels])?;
    }
    // A file can also just end early (truncated): compare with its length.
    let fraction = super::decoded_fraction(decoded as u64, (length > 0).then_some(length as u64))?;
    let mut a = meter.finish()?;
    a.decoded = fraction;
    Ok(a)
}
