package de.loicezt.stickers.video

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min

internal object StickerAudio {
    private const val MAX_BYTES = 1_000_000L
    private const val MAX_DURATION_MS = 10_000L
    private const val OPUS_SAMPLE_RATE = 48_000L
    private const val MAX_SAMPLE_BUFFER_BYTES = 256 * 1024

    fun validate(file: File): Long {
        if (!file.isFile || file.length() <= 0L || file.length() > MAX_BYTES) {
            throw IllegalArgumentException("O áudio deve ter entre 1 byte e 1.000.000 bytes.")
        }
        return when (file.extension.lowercase()) {
            "opus" -> validateOpus(file)
            "m4a" -> validateM4a(file)
            else -> throw IllegalArgumentException("Use um arquivo .opus ou .m4a.")
        }
    }

    private fun validateOpus(file: File): Long {
        val bytes = file.readBytes()
        if (bytes.size < 64 || !matches(bytes, 0, byteArrayOf(0x4f, 0x67, 0x67, 0x53))) {
            throw IllegalArgumentException("O arquivo .opus não possui um contêiner Ogg válido.")
        }

        val segmentCount = bytes[26].toInt() and 0xff
        val segmentTableStart = 27
        if (segmentCount == 0 || segmentTableStart + segmentCount > bytes.size) {
            throw IllegalArgumentException("O arquivo Ogg não possui segmentos válidos.")
        }
        val firstPacketSize = bytes[segmentTableStart].toInt() and 0xff
        val opusHead = segmentTableStart + segmentCount
        if (firstPacketSize < 19 ||
            !matches(bytes, opusHead, "OpusHead".toByteArray(Charsets.US_ASCII)) ||
            opusHead + 12 > bytes.size ||
            bytes[opusHead + 9].toInt() == 0
        ) {
            throw IllegalArgumentException("O arquivo Ogg não contém um cabeçalho Opus válido.")
        }
        val preSkip = (bytes[opusHead + 10].toLong() and 0xffL) or
            ((bytes[opusHead + 11].toLong() and 0xffL) shl 8)

        var offset = 0
        var lastGranule = -1L
        while (offset + 27 <= bytes.size) {
            if (!matches(bytes, offset, byteArrayOf(0x4f, 0x67, 0x67, 0x53))) break
            val granule = littleEndianLong(bytes, offset + 6)
            if (granule >= 0L) lastGranule = granule
            val segmentCount = bytes[offset + 26].toInt() and 0xff
            val lacingStart = offset + 27
            if (lacingStart + segmentCount > bytes.size) {
                throw IllegalArgumentException("O arquivo Ogg está truncado.")
            }
            var bodySize = 0
            for (index in 0 until segmentCount) {
                bodySize += bytes[lacingStart + index].toInt() and 0xff
            }
            val next = lacingStart + segmentCount + bodySize
            if (next > bytes.size) {
                throw IllegalArgumentException("O arquivo Ogg está truncado.")
            }
            offset = next
        }

        if (lastGranule < preSkip) {
            throw IllegalArgumentException("Não foi possível ler a duração do áudio Opus.")
        }
        val durationSamples = lastGranule - preSkip
        if (durationSamples > OPUS_SAMPLE_RATE * MAX_DURATION_MS / 1000L) {
            throw IllegalArgumentException("O áudio deve ter no máximo 10 segundos.")
        }
        val durationMs = (durationSamples * 1000L + OPUS_SAMPLE_RATE - 1L) / OPUS_SAMPLE_RATE
        requireDuration(durationMs)
        return durationMs
    }

    private fun validateM4a(file: File): Long {
        val bytes = file.readBytes()
        if (bytes.size < 12 ||
            String(bytes, 4, 4, Charsets.US_ASCII) != "ftyp"
        ) {
            throw IllegalArgumentException("O arquivo .m4a não possui um cabeçalho MP4 válido.")
        }
        if (mp4HasEditList(bytes)) {
            throw IllegalArgumentException("O áudio M4A não pode conter uma lista de edição (elst).")
        }

        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            var durationUs = -1L
            var foundAudio = false
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/")) {
                    throw IllegalArgumentException("O arquivo M4A deve conter somente áudio.")
                }
                if (mime == MediaFormat.MIMETYPE_AUDIO_AAC) {
                    foundAudio = true
                    if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        durationUs = max(durationUs, format.getLong(MediaFormat.KEY_DURATION))
                    }
                }
            }
            if (!foundAudio || durationUs <= 0L) {
                throw IllegalArgumentException("O M4A não contém uma faixa AAC válida.")
            }
            if (durationUs > MAX_DURATION_MS * 1000L) {
                throw IllegalArgumentException("O áudio deve ter no máximo 10 segundos.")
            }
            val durationMs = (durationUs + 999L) / 1000L
            requireDuration(durationMs)
            return durationMs
        } finally {
            extractor.release()
        }
    }

    fun extractVideoSound(
        inputFile: File,
        outputFile: File,
        startTimeUs: Long,
        endTimeUs: Long
    ): File? {
        if (!inputFile.isFile) throw IllegalArgumentException("O vídeo de origem não está disponível.")
        outputFile.parentFile?.mkdirs()
        if (outputFile.exists()) outputFile.delete()

        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        try {
            extractor.setDataSource(inputFile.absolutePath)
            var audioTrack = -1
            var audioFormat: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrack = index
                    audioFormat = format
                    break
                }
            }
            val format = audioFormat ?: return null
            if (format.getString(MediaFormat.KEY_MIME) != MediaFormat.MIMETYPE_AUDIO_AAC) {
                return null
            }

            val trackDurationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                endTimeUs
            }
            val startUs = max(0L, startTimeUs)
            val endUs = min(min(endTimeUs, trackDurationUs), startUs + MAX_DURATION_MS * 1000L)
            if (endUs <= startUs) return null

            extractor.selectTrack(audioTrack)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val outputTrack = muxer.addTrack(format)
            muxer.start()
            muxerStarted = true

            val buffer = ByteBuffer.allocate(MAX_SAMPLE_BUFFER_BYTES)
            val info = MediaCodec.BufferInfo()
            var samplesWritten = 0
            var firstSampleTimeUs: Long? = null
            while (true) {
                val sampleTime = extractor.sampleTime
                if (sampleTime < 0L || sampleTime > endUs) break
                if (sampleTime >= startUs) {
                    buffer.clear()
                    val sampleSize = extractor.readSampleData(buffer, 0)
                    if (sampleSize < 0) break
                    val firstTime = firstSampleTimeUs ?: sampleTime.also {
                        firstSampleTimeUs = it
                    }
                    info.set(0, sampleSize, sampleTime - firstTime, extractor.sampleFlags)
                    muxer.writeSampleData(outputTrack, buffer, info)
                    samplesWritten++
                }
                extractor.advance()
            }

            if (samplesWritten == 0) {
                muxer.stop()
                muxerStarted = false
                outputFile.delete()
                return null
            }
            muxer.stop()
            muxerStarted = false
        } catch (error: Exception) {
            outputFile.delete()
            throw error
        } finally {
            if (muxerStarted) {
                try {
                    muxer?.stop()
                } catch (_: Exception) {
                }
            }
            muxer?.release()
            extractor.release()
        }

        if (!outputFile.isFile || outputFile.length() <= 0L) return null
        validate(outputFile)
        return outputFile
    }


    private data class Mp4Box(val contentStart: Int, val end: Int)

    private fun mp4HasEditList(bytes: ByteArray): Boolean {
        val moov = findBox(bytes, 0, bytes.size, "moov") ?: return false
        var offset = moov.contentStart
        while (offset < moov.end) {
            val track = findBox(bytes, offset, moov.end, "trak") ?: break
            if (findBox(bytes, track.contentStart, track.end, "edts") != null) return true
            offset = track.end
        }
        return false
    }

    private fun findBox(bytes: ByteArray, start: Int, end: Int, type: String): Mp4Box? {
        var offset = start
        while (offset + 8 <= end) {
            val size32 = readUInt32(bytes, offset)
            val headerSize: Int
            val boxSize: Long
            when (size32) {
                0L -> {
                    headerSize = 8
                    boxSize = (end - offset).toLong()
                }
                1L -> {
                    if (offset + 16 > end) return null
                    headerSize = 16
                    val high = readUInt32(bytes, offset + 8)
                    val low = readUInt32(bytes, offset + 12)
                    boxSize = (high shl 32) or low
                }
                else -> {
                    headerSize = 8
                    boxSize = size32
                }
            }
            if (boxSize < headerSize || boxSize > (end - offset).toLong()) return null
            if (String(bytes, offset + 4, 4, Charsets.US_ASCII) == type) {
                return Mp4Box(offset + headerSize, offset + boxSize.toInt())
            }
            offset += boxSize.toInt()
        }
        return null
    }

    private fun readUInt32(bytes: ByteArray, offset: Int): Long {
        return ((bytes[offset].toLong() and 0xffL) shl 24) or
            ((bytes[offset + 1].toLong() and 0xffL) shl 16) or
            ((bytes[offset + 2].toLong() and 0xffL) shl 8) or
            (bytes[offset + 3].toLong() and 0xffL)
    }

    private fun requireDuration(durationMs: Long) {
        if (durationMs <= 0L || durationMs > MAX_DURATION_MS) {
            throw IllegalArgumentException("O áudio deve ter no máximo 10 segundos.")
        }
    }

    private fun matches(data: ByteArray, offset: Int, value: ByteArray): Boolean {
        if (offset < 0 || offset + value.size > data.size) return false
        return value.indices.all { data[offset + it] == value[it] }
    }

    private fun littleEndianLong(data: ByteArray, offset: Int): Long {
        return ByteBuffer.wrap(data, offset, 8).order(ByteOrder.LITTLE_ENDIAN).getLong()
    }
}
