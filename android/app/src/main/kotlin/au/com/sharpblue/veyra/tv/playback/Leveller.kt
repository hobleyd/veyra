package au.com.sharpblue.veyra.tv.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import au.com.sharpblue.prism.BandMeter
import au.com.sharpblue.prism.Levels
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Plays each song at its own gain, with a limiter for the peaks of quiet
 * songs turned up, and measures bass, middle and treble for the slideshow.
 * The same sums as AudioTap.swift; the measuring is prism/kotlin's.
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
