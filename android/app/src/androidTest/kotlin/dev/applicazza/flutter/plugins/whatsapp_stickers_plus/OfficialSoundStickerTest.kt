package dev.applicazza.flutter.plugins.whatsapp_stickers_plus

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import de.loicezt.stickers.audio.AudioEngine
import de.loicezt.stickers.video.StickerAudio
import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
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
            File("${outputBase.absolutePath}.opus").delete()
            File("${outputBase.absolutePath}.ogg").delete()
            File("${outputBase.absolutePath}.m4a").delete()
        }
    }
    @Test
    fun contentProviderAdvertisesAndServesTheOfficialSoundAsset() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val input = File(context.cacheDir, "provider_sound_test.webm")
        val outputBase = File(context.cacheDir, "provider_sound_test")
        val tray = File(context.cacheDir, "provider_tray.png")
        val stickerImage = File(context.cacheDir, "provider_sticker.webp")
        val packId = "sound_provider_test_${System.currentTimeMillis()}"

        instrumentation.context.assets.open("official_sound_test.webm").use { source ->
            input.outputStream().use { output -> source.copyTo(output) }
        }
        tray.writeBytes(byteArrayOf(0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))
        stickerImage.writeBytes(byteArrayOf(0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00))

        var soundFile: File? = null
        try {
            val encoded = AudioEngine.extractAndEncodeAudio(
                inputFile = input,
                outputBaseNoExt = outputBase,
                startMs = 0L,
                endMs = 9_900L,
                stereo = false,
                fadeMs = 5
            )
            val encodedFile = File(encoded.outputPath)
            val officialExtension = if (encoded.extension == "ogg") "opus" else "m4a"
            soundFile = File("${outputBase.absolutePath}.$officialExtension")
            if (encodedFile.absolutePath != soundFile.absolutePath) {
                encodedFile.copyTo(soundFile!!, overwrite = true)
                encodedFile.delete()
            }
            assertTrue(
                "O arquivo não usa a extensão oficial .opus/.m4a.",
                soundFile!!.extension == "opus" || soundFile!!.extension == "m4a"
            )
            StickerAudio.validate(soundFile!!)

            val pack = StickerPack(
                packId,
                "Provider sound test",
                "Stickers test",
                ConfigFileManager.getFileName("file://${tray.absolutePath}"),
                "test@example.com",
                null,
                null,
                null,
                "1",
                false,
                false
            )
            pack.setStickers(
                listOf(
                    Sticker(
                        ConfigFileManager.getFileName("file://${stickerImage.absolutePath}"),
                        listOf("🔊"),
                        "Audio test sticker",
                        ConfigFileManager.getFileName("file://${soundFile.absolutePath}")
                    )
                )
            )
            ConfigFileManager.addNewPack(context, pack)

            val metadataCursor = context.contentResolver.query(
                WhatsappStickersPlugin.getContentProviderAuthorityURI(context),
                null,
                null,
                null,
                null
            ) ?: throw AssertionError("O provider não devolveu metadados.")
            var trayName: String? = null
            metadataCursor.use { cursor ->
                val identifierColumn = cursor.getColumnIndexOrThrow(
                    StickerContentProvider.STICKER_PACK_IDENTIFIER_IN_QUERY
                )
                val trayColumn = cursor.getColumnIndexOrThrow(
                    StickerContentProvider.STICKER_PACK_ICON_IN_QUERY
                )
                while (cursor.moveToNext()) {
                    if (cursor.getString(identifierColumn) == packId) {
                        trayName = cursor.getString(trayColumn)
                        break
                    }
                }
            }
            assertEquals("tray.png", trayName)

            val stickerCursor = context.contentResolver.query(
                StickerPackLoader.getStickerListUri(context, packId),
                null,
                null,
                null,
                null
            ) ?: throw AssertionError("O provider não devolveu os stickers do pack.")
            var soundName: String? = null
            stickerCursor.use { cursor ->
                assertTrue("O pack de teste não contém uma figurinha.", cursor.moveToFirst())
                soundName = cursor.getString(
                    cursor.getColumnIndexOrThrow(
                        StickerContentProvider.STICKER_SOUND_FILE_NAME_IN_QUERY
                    )
                )
                assertEquals(
                    "Audio test sticker",
                    cursor.getString(
                        cursor.getColumnIndexOrThrow(
                            StickerContentProvider.STICKER_FILE_ACCESSIBILITY_TEXT_IN_QUERY
                        )
                    )
                )
            }

            val expectedSoundName = "0_sound.$officialExtension"
            assertEquals(expectedSoundName, soundName)

            val soundUri = StickerPackLoader.getStickerAssetUri(context, packId, soundName!!)
            val expectedMime = if (officialExtension == "opus") "audio/ogg" else "audio/mp4"
            assertEquals(expectedMime, context.contentResolver.getType(soundUri))
            val servedSound = context.contentResolver.openInputStream(soundUri).use { it!!.readBytes() }
            assertArrayEquals(soundFile!!.readBytes(), servedSound)

            val trayUri = StickerPackLoader.getStickerAssetUri(context, packId, trayName!!)
            assertEquals("image/png", context.contentResolver.getType(trayUri))
            val servedTray = context.contentResolver.openInputStream(trayUri).use { it!!.readBytes() }
            assertArrayEquals(tray.readBytes(), servedTray)
        } finally {
            runCatching { ConfigFileManager.removePack(context, packId) }
            input.delete()
            tray.delete()
            stickerImage.delete()
            soundFile?.delete()
            File("${outputBase.absolutePath}.ogg").delete()
            File("${outputBase.absolutePath}.m4a").delete()
        }
    }

}
