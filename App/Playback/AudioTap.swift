import AVFoundation
import MediaToolbox
import Synchronization

/// Shared between the main thread and the real-time audio thread. Only
/// atomics cross between them: the audio thread can't take locks or
/// allocate.
final class TapState: @unchecked Sendable {
    /// Linear gain, as Float bits. Written by the main thread.
    let gain = Atomic<UInt32>(Float(1).bitPattern)
    /// Whether to level at all (Settings), as 0/1.
    let enabled = Atomic<UInt32>(1)
    /// Output level of the latest buffer (RMS and peak, linear), as Float bits.
    let rms = Atomic<UInt32>(0)
    let peak = Atomic<UInt32>(0)
    /// How much the limiter is pulling down right now (linear, 1 = not at all).
    let reduction = Atomic<UInt32>(Float(1).bitPattern)
    /// Count of buffers processed, so tests and logs can tell it's running.
    let buffers = Atomic<UInt64>(0)

    /// Whether to measure the bands below, as 0/1. Only while the photo
    /// slideshow is up, so it costs nothing otherwise.
    let analysing = Atomic<UInt32>(0)
    /// Bass, middle and treble of the latest buffer (RMS), as Float bits.
    let bass = Atomic<UInt32>(0)
    let mid = Atomic<UInt32>(0)
    let treble = Atomic<UInt32>(0)
    /// Count of band measurements, bumped after each is stored.
    let bandReadings = Atomic<UInt64>(0)

    func set(gainDB: Double) {
        gain.store(Float(pow(10, gainDB / 20)).bitPattern, ordering: .relaxed)
    }

    var currentRMS: Float { Float(bitPattern: rms.load(ordering: .relaxed)) }
    var currentPeak: Float { Float(bitPattern: peak.load(ordering: .relaxed)) }
    var currentReduction: Float { Float(bitPattern: reduction.load(ordering: .relaxed)) }
    var currentBands: Bands {
        Bands(bass: Float(bitPattern: bass.load(ordering: .relaxed)),
              mid: Float(bitPattern: mid.load(ordering: .relaxed)),
              treble: Float(bitPattern: treble.load(ordering: .relaxed)))
    }
}

/// One tap's own working state, touched only by the audio thread. Each item
/// gets its own, so a new song's tap starting can't disturb the last one's
/// while they overlap.
private final class TapContext {
    let shared: TapState
    var isFloat = false
    var envelope: Float = 1
    var releaseCoefficient: Float = 0.9995
    var splitter = BandSplitter(sampleRate: 44_100)

    init(shared: TapState) { self.shared = shared }
}

/// Loudness levelling and level metering inside AVPlayer's audio path, for
/// downloaded and streamed songs alike.
///
/// Each song is played at the gain its analysis worked out. Where that gain
/// would push a peak past the ceiling, a peak limiter (instant attack, slow
/// release) brings just those moments down, so quiet songs with loud peaks
/// can still reach the target without clipping.
enum AudioTap {
    /// The ceiling the limiter holds output under: -1 dBFS.
    static let ceiling: Float = 0.891

    /// Attaches a tap to `item`'s audio track. Needs the track loaded, so
    /// it's async; returns false if the item has no audio track.
    @MainActor @discardableResult
    static func attach(to item: AVPlayerItem, state: TapState) async -> Bool {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return false }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(TapContext(shared: state)).toOpaque()),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(callbacks.clientInfo!).release()
            return false
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
        return true
    }
}

// MARK: - Callbacks (C function pointers: no captures)

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let asbd = format.pointee
    context.isFloat = asbd.mFormatID == kAudioFormatLinearPCM
        && asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 && asbd.mBitsPerChannel == 32
    // Release over about 300 ms at this rate.
    let rate = Float(asbd.mSampleRate > 0 ? asbd.mSampleRate : 44_100)
    context.releaseCoefficient = expf(-1 / (0.3 * rate))
    context.envelope = 1
    context.splitter = BandSplitter(sampleRate: rate)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let state = context.shared
    state.buffers.add(1, ordering: .relaxed)
    guard context.isFloat else { return }

    let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
    let enabled = state.enabled.load(ordering: .relaxed) != 0
    let gain: Float = enabled ? Float(bitPattern: state.gain.load(ordering: .relaxed)) : 1
    let ceiling = AudioTap.ceiling
    let release = context.releaseCoefficient
    var envelope = context.envelope
    var sumSquares: Float = 0
    var peak: Float = 0
    var minEnvelope: Float = 1
    let count = Int(framesOut.pointee)
    let analysing = state.analysing.load(ordering: .relaxed) != 0
    var splitter = context.splitter

    // Buffers are usually one per channel (non-interleaved); handle both.
    // (No arrays here: nothing on this thread may allocate.)
    var channels = 0
    for buffer in buffers { channels += max(1, Int(buffer.mNumberChannels)) }
    for frame in 0..<count {
        // The loudest sample across channels at this instant, after gain.
        var framePeak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = max(1, Int(buffer.mNumberChannels))
            for c in 0..<stride {
                framePeak = max(framePeak, abs(data[frame * stride + c] * gain))
            }
        }
        // Instant attack, smooth release: never above the ceiling.
        let needed: Float = framePeak > ceiling ? ceiling / framePeak : 1
        envelope = needed < envelope ? needed : min(1, needed + (envelope - needed) * release)
        if !enabled { envelope = 1 }
        minEnvelope = min(minEnvelope, envelope)
        let factor = gain * envelope
        var frameSum: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = max(1, Int(buffer.mNumberChannels))
            for c in 0..<stride {
                let v = data[frame * stride + c] * factor
                data[frame * stride + c] = v
                sumSquares += v * v
                peak = max(peak, abs(v))
                frameSum += v
            }
        }
        if analysing { splitter.add(frameSum / Float(max(1, channels))) }
    }
    context.envelope = envelope
    if analysing, count > 0 {
        let bands = splitter.take()
        state.bass.store(bands.bass.bitPattern, ordering: .relaxed)
        state.mid.store(bands.mid.bitPattern, ordering: .relaxed)
        state.treble.store(bands.treble.bitPattern, ordering: .relaxed)
        state.bandReadings.add(1, ordering: .releasing)
    }
    context.splitter = splitter
    let samples = max(1, count * channels)
    state.rms.store(sqrtf(sumSquares / Float(samples)).bitPattern, ordering: .relaxed)
    state.peak.store(peak.bitPattern, ordering: .relaxed)
    state.reduction.store(minEnvelope.bitPattern, ordering: .relaxed)
}
