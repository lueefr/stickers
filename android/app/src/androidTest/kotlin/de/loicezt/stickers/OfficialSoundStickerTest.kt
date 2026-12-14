package de.loicezt.stickers

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import de.loicezt.stickers.audio.AudioEngine
import de.loicezt.stickers.video.StickerAudio
import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OfficialSoundStickerTest {
    @Test
    fun videoAudioIsEncodedForOfficialWhatsappPacks() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val input = File(context.cacheDir, "official_sound_test.webm")
        val outputBase = File(context.cacheDir, "official_sound_test")

        instrumentation.context.assets.open("official_sound_test.webm").use { source ->
            input.outputStream().use { output -> source.copyTo(output) }
        }

        try {
            val encoded = AudioEngine.extractAndEncodeAudio(
                inputFile = input,
                outputBaseNoExt = outputBase,
                startMs = 0L,
                endMs = 9_900L,
                stereo = false,
                fadeMs = 5
            )
            val soundFile = File(encoded.outputPath)

            assertTrue("O codificador não criou o arquivo de áudio.", soundFile.isFile)
            assertTrue("O áudio excede 1 MB.", soundFile.length() in 1L..1_000_000L)
            assertTrue(
                "Formato oficial inesperado: ${encoded.extension}",
                encoded.extension == "ogg" || encoded.extension == "m4a"
            )

            val durationMs = StickerAudio.validate(soundFile)
            assertTrue("A duração oficial excede 10 segundos: ${durationMs}ms", durationMs in 1L..10_000L)
            assertTrue("O áudio não contém dados válidos.", soundFile.length() > 96L)
            assertTrue(
                "A extração produziu silêncio; a faixa Opus do vídeo não foi decodificada.",
                encoded.waveform.any { level -> level > 0 }
            )

            val decoded = AudioEngine.analyzeWaveform(soundFile)
            val decodedLevels = decoded["waveform"] as? List<*>
            assertTrue(
                "O Android não conseguiu reabrir/decodificar o áudio Opus gerado.",
                decodedLevels?.any { level -> (level as? Number)?.toInt()?.let { it > 0 } == true } == true
            )
        } finally {
            input.delete()
            File("${outputBase.absolutePath}.ogg").delete()
            File("${outputBase.absolutePath}.m4a").delete()
        }
    }
}
