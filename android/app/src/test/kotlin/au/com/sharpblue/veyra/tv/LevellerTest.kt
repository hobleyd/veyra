package au.com.sharpblue.veyra.tv

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import au.com.sharpblue.veyra.tv.playback.Leveller
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin

@RunWith(RobolectricTestRunner::class)
class LevellerTest {
    private fun tone(hz: Int, level: Float, seconds: Int = 1): ByteBuffer {
        val out = ByteBuffer.allocateDirect(44_100 * seconds * 4).order(ByteOrder.nativeOrder())
        for (i in 0 until 44_100 * seconds) repeat(2) { out.putShort((32_767 * level * sin(2 * PI * hz * i / 44_100)).toInt().toShort()) }
        return out.flip() as ByteBuffer
    }

    private fun through(l: Leveller, sound: ByteBuffer): Float {
        l.queueInput(sound)
        val out = l.output
        var peak = 0
        while (out.hasRemaining()) peak = maxOf(peak, abs(out.short.toInt()))
        return peak / 32_768f
    }

    private fun leveller(db: Double, from: Double = 0.0) = Leveller().apply {
        setGain(db)
        startsAt = from
        levels.wanted = true
        configure(AudioFormat(44_100, 2, C.ENCODING_PCM_16BIT))
        flush()
    }

    @Test fun turnsSongsUpAndDown() {
        assertEquals(0.25f, through(leveller(-6.0206), tone(440, 0.5f)), 0.01f)
        assertEquals(0.4f, through(leveller(6.0206), tone(440, 0.2f)), 0.01f)
    }

    @Test fun neverGoesOverTheCeiling() = assertTrue(through(leveller(12.0), tone(440, 0.9f)) <= 0.892f)

    @Test fun leavesSongsAloneWhenOff() {
        val l = leveller(-12.0).apply { enabled = false }
        assertEquals(0.99f, through(l, tone(440, 0.99f)), 0.001f)
    }

    @Test fun measuresBassAndTrebleByTimeInTheSong() {
        val l = leveller(0.0, from = 30.0)
        through(l, tone(60, 0.5f))
        val low = l.levels.take()
        assertEquals(40, low.size)
        assertEquals(1200, low.first().index)
        assertTrue((low[20].bytes[0].toInt() and 255) > (low[20].bytes[2].toInt() and 255) * 3)
        // After a seek, it counts from there.
        l.startsAt = 10.0
        l.flush()
        through(l, tone(8_000, 0.5f))
        val high = l.levels.take()
        assertEquals(400, high.first().index)
        assertTrue((high[20].bytes[2].toInt() and 255) > (high[20].bytes[0].toInt() and 255) * 3)
    }
}
