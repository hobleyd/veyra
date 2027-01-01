package au.com.sharpblue.veyra.tv.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Plays each song at its own gain, with a limiter for the peaks of quiet
 * songs turned up, and measures bass, middle and treble for the slideshow.
 * The same sums as AudioTap.swift and BandSplitter (MusicAnalysis.swift).
 */
@UnstableApi
class Leveller : BaseAudioProcessor() {
    @Volatile private var gain = 1f
    @Volatile var enabled = true
    /** Where in the song the next sound through here is from, in seconds. */
    @Volatile var startsAt = 0.0
    val levels = Levels()

    private var envelope = 1f
    private var release = 0f
    private var bands: BandMeter? = null

    fun setGain(db: Double) { gain = 10.0.pow(db / 20).toFloat() }

    override fun onConfigure(inputAudioFormat: AudioFormat): AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT) throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        return inputAudioFormat
    }

    // (Not the newer form that's told the position: it isn't told after a
    // seek within the same song.)
    @Deprecated("Deprecated in Java")
    override fun onFlush() {
        envelope = 1f
        release = exp(-1f / (0.3f * max(1, inputAudioFormat.sampleRate)))
        if (inputAudioFormat.sampleRate > 0) bands = BandMeter(inputAudioFormat.sampleRate, startsAt, levels)
    }

    override fun queueInput(input: ByteBuffer) {
        val channels = inputAudioFormat.channelCount
        val output = replaceOutputBuffer(input.remaining())
        val enabled = enabled
        val gain = if (enabled) gain else 1f
        val frame = FloatArray(channels)
        while (input.remaining() >= channels * 2) {
            var peak = 0f
            var sum = 0f
            for (c in 0 until channels) {
                val v = input.short / 32_768f
                sum += v
                frame[c] = v * gain
                peak = max(peak, abs(frame[c]))
            }
            bands?.add(sum / channels)
            // Down at once, back up over about 300 ms.
            val needed = if (peak > CEILING) CEILING / peak else 1f
            envelope = if (needed < envelope) needed else min(1f, needed + (envelope - needed) * release)
            if (!enabled) envelope = 1f
            for (v in frame) output.putShort((v * envelope * 32_768f).roundToInt().coerceIn(-32_768, 32_767).toShort())
        }
        output.flip()
    }

    private companion object { const val CEILING = 0.891f /* -1 dBFS */ }
}

/** The song's levels so far, [HZ] times a second, by time in the song. */
class Levels {
    /** Three bytes at a place in the song: 255 times the root of the level. */
    class Piece(val index: Int, val bytes: ByteArray)

    private val waiting = ArrayList<Piece>()
    @Volatile var wanted = false

    @Synchronized fun add(index: Int, bands: FloatArray) {
        if (!wanted) return
        waiting += Piece(index, ByteArray(3) { (255 * sqrt(bands[it])).roundToInt().coerceIn(0, 255).toByte() })
        if (waiting.size > HZ * 60) waiting.removeAt(0)
    }

    /** Those measured since last asked. */
    @Synchronized fun take(): List<Piece> = waiting.toList().also { waiting.clear() }

    companion object { const val HZ = 40 }
}

class BandMeter(rate: Int, startsAt: Double, private val levels: Levels) {
    private val lowK = 1 - exp(-2 * PI * 150 / rate).toFloat()
    private val midK = 1 - exp(-2 * PI * 2_000 / rate).toFloat()
    private val length = max(1, rate / Levels.HZ)
    private var index = (startsAt * Levels.HZ).roundToInt()
    private var low = 0f
    private var lowMid = 0f
    private val sums = FloatArray(3)
    private var fill = 0

    fun add(sample: Float) {
        low += lowK * (sample - low)
        lowMid += midK * (sample - lowMid)
        val mid = lowMid - low
        val high = sample - lowMid
        sums[0] += low * low
        sums[1] += mid * mid
        sums[2] += high * high
        if (++fill < length) return
        levels.add(index++, FloatArray(3) { min(1f, sqrt(sums[it] / length)) })
        sums.fill(0f)
        fill = 0
    }
}
