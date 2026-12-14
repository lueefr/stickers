package de.loicezt.stickers.video

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal object StickerAudio {
    private const val MAX_BYTES = 25_000_000L
    private const val MAX_DURATION_MS = 10_000L
    private const val OPUS_SAMPLE_RATE = 48_000L
    private const val MAX_SAMPLE_BUFFER_BYTES = 256 * 1024
    private const val MAX_PCM_BYTES = 12 * 1024 * 1024

    fun validate(file: File): Long {
        if (!file.isFile || file.length() <= 0L || file.length() > MAX_BYTES) {
            throw IllegalArgumentException("O arquivo de áudio deve ter entre 1 byte e 25 MB.")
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

    private data class MuxSample(
        val data: ByteArray,
        val presentationTimeUs: Long,
        val flags: Int
    )

    private fun sampleBufferSize(format: MediaFormat): Int {
        val declared = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
            format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
        } else {
            0
        }
        return max(4 * 1024 * 1024, declared)
    }

    private fun readMuxSample(extractor: MediaExtractor, buffer: ByteBuffer): MuxSample? {
        val presentationTimeUs = extractor.sampleTime
        if (presentationTimeUs < 0L) return null
        buffer.clear()
        val size = extractor.readSampleData(buffer, 0)
        if (size <= 0) return null
        buffer.position(0)
        val bytes = ByteArray(size)
        buffer.get(bytes)
        val sample = MuxSample(bytes, presentationTimeUs, extractor.sampleFlags)
        extractor.advance()
        return sample
    }

    /**
     * Muxes the already-trimmed silent video and AAC sticker sound into one
     * preview-only MP4. Keeping both tracks in the same media clock makes the
     * editor preview naturally synchronized and loopable by one video player.
     */
    fun mergeVideoAndSound(videoFile: File, soundFile: File, outputFile: File): File {
        require(videoFile.isFile && videoFile.length() > 0L) {
            "O vídeo para a prévia não está disponível."
        }
        outputFile.parentFile?.mkdirs()
        val previewSoundFile = if (soundFile.extension.equals("opus", ignoreCase = true)) {
            val durationMs = validate(soundFile)
            val converted = File(
                outputFile.parentFile,
                "${outputFile.nameWithoutExtension}_preview_audio.m4a"
            )
            extractVideoSound(
                soundFile,
                converted,
                0L,
                durationMs * 1000L,
                validateOutput = false
            ) ?: throw IllegalArgumentException("Não foi possível converter o Opus para a prévia AAC.")
            converted
        } else {
            require(soundFile.extension.equals("m4a", ignoreCase = true)) {
                "O áudio da prévia precisa estar em Opus ou M4A/AAC."
            }
            validate(soundFile)
            soundFile
        }
        if (outputFile.exists()) outputFile.delete()

        val videoExtractor = MediaExtractor()
        val audioExtractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        try {
            videoExtractor.setDataSource(videoFile.absolutePath)
            audioExtractor.setDataSource(previewSoundFile.absolutePath)

            val videoTrack = (0 until videoExtractor.trackCount).firstOrNull { index ->
                videoExtractor.getTrackFormat(index)
                    .getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: throw IllegalArgumentException("O arquivo de prévia não contém uma faixa de vídeo.")
            val audioTrack = (0 until audioExtractor.trackCount).firstOrNull { index ->
                audioExtractor.getTrackFormat(index)
                    .getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("O áudio da prévia não contém uma faixa compatível.")

            val videoFormat = videoExtractor.getTrackFormat(videoTrack)
            val audioFormat = audioExtractor.getTrackFormat(audioTrack)
            // A longer imported sound must not extend the preview beyond the
            // animation: the player loops the two tracks as one clip.
            val declaredVideoDurationUs = if (videoFormat.containsKey(MediaFormat.KEY_DURATION)) {
                videoFormat.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            val videoDurationUs = declaredVideoDurationUs.takeIf { it > 0L } ?: Long.MAX_VALUE
            videoExtractor.selectTrack(videoTrack)
            audioExtractor.selectTrack(audioTrack)
            videoExtractor.seekTo(0L, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            audioExtractor.seekTo(0L, MediaExtractor.SEEK_TO_CLOSEST_SYNC)

            muxer = MediaMuxer(
                outputFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
            val outputVideoTrack = muxer.addTrack(videoFormat)
            val outputAudioTrack = muxer.addTrack(audioFormat)
            muxer.start()
            muxerStarted = true

            val videoBuffer = ByteBuffer.allocateDirect(sampleBufferSize(videoFormat))
            val audioBuffer = ByteBuffer.allocateDirect(sampleBufferSize(audioFormat))
            val bufferInfo = MediaCodec.BufferInfo()
            var nextVideo = readMuxSample(videoExtractor, videoBuffer)
            fun readPreviewAudioSample(): MuxSample? {
                val sample = readMuxSample(audioExtractor, audioBuffer) ?: return null
                return sample.takeIf { it.presentationTimeUs < videoDurationUs }
            }
            var nextAudio = readPreviewAudioSample()
            var samplesWritten = 0
            var audioSamplesWritten = 0

            while (nextVideo != null || nextAudio != null) {
                val writeVideo = nextAudio == null ||
                    (nextVideo != null &&
                        nextVideo.presentationTimeUs <= nextAudio.presentationTimeUs)
                val sample = if (writeVideo) {
                    nextVideo!!.also {
                        nextVideo = readMuxSample(videoExtractor, videoBuffer)
                    }
                } else {
                    nextAudio!!.also {
                        nextAudio = readPreviewAudioSample()
                    }
                }
                val outputTrack = if (writeVideo) outputVideoTrack else outputAudioTrack
                val sampleBuffer = ByteBuffer.allocateDirect(sample.data.size)
                sampleBuffer.put(sample.data)
                sampleBuffer.flip()
                bufferInfo.set(
                    0,
                    sample.data.size,
                    sample.presentationTimeUs,
                    sample.flags
                )
                muxer.writeSampleData(outputTrack, sampleBuffer, bufferInfo)
                samplesWritten++
                if (!writeVideo) audioSamplesWritten++
            }

            if (samplesWritten == 0 || audioSamplesWritten == 0) {
                throw IllegalStateException("A prévia não contém quadros de vídeo ou áudio.")
            }
            muxer.stop()
            muxerStarted = false
            if (!outputFile.isFile || outputFile.length() <= 0L) {
                throw IllegalStateException("Não foi possível criar o vídeo de prévia com áudio.")
            }
            return outputFile
        } catch (error: Exception) {
            outputFile.delete()
            throw error
        } finally {
            if (muxerStarted) runCatching { muxer?.stop() }
            muxer?.release()
            videoExtractor.release()
            audioExtractor.release()
            if (previewSoundFile.absolutePath != soundFile.absolutePath) {
                previewSoundFile.delete()
            }
        }
    }

    fun extractVideoSound(
        inputFile: File,
        outputFile: File,
        startTimeUs: Long,
        endTimeUs: Long,
        validateOutput: Boolean = true
    ): File? {
        if (!inputFile.isFile) throw IllegalArgumentException("O arquivo de origem não está disponível.")
        val startUs = max(0L, startTimeUs)
        val requestedEndUs = min(endTimeUs, startUs + (MAX_DURATION_MS - 100L) * 1000L)
        if (requestedEndUs <= startUs) return null

        outputFile.parentFile?.mkdirs()
        if (outputFile.exists()) outputFile.delete()

        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(inputFile.absolutePath)
            var audioTrack = -1
            var audioFormat: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                if (format.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    audioTrack = index
                    audioFormat = format
                    break
                }
            }
            val format = audioFormat ?: return null
            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalArgumentException("Não foi possível identificar o formato do áudio.")

            val trackDurationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                requestedEndUs
            }
            val endUs = min(requestedEndUs, trackDurationUs)
            if (endUs <= startUs) return null

            val output = when (mime) {
                MediaFormat.MIMETYPE_AUDIO_AAC ->
                    remuxAacTrack(extractor, audioTrack, format, outputFile, startUs, endUs)
                "audio/raw" ->
                    transcodeRawPcmTrack(inputFile, audioTrack, format, outputFile, startUs, endUs)
                else ->
                    transcodeAudioTrack(inputFile, audioTrack, format, outputFile, startUs, endUs)
            } ?: return null

            if (!output.isFile || output.length() <= 0L) return null
            if (validateOutput) validate(output)
            return output
        } catch (error: Exception) {
            outputFile.delete()
            throw error
        } finally {
            extractor.release()
        }
    }

    private fun remuxAacTrack(
        extractor: MediaExtractor,
        audioTrack: Int,
        format: MediaFormat,
        outputFile: File,
        startUs: Long,
        endUs: Long
    ): File? {
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        try {
            extractor.selectTrack(audioTrack)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val outputTrack = muxer.addTrack(format)
            muxer.start()
            muxerStarted = true

            val bufferSize = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                max(MAX_SAMPLE_BUFFER_BYTES, format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE))
            } else {
                MAX_SAMPLE_BUFFER_BYTES
            }
            val buffer = ByteBuffer.allocate(bufferSize)
            val info = MediaCodec.BufferInfo()
            var samplesWritten = 0
            var firstSampleTimeUs: Long? = null
            while (true) {
                val sampleTime = extractor.sampleTime
                if (sampleTime < 0L || sampleTime >= endUs) break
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

            if (samplesWritten == 0) return null
            muxer.stop()
            muxerStarted = false
            return outputFile
        } finally {
            if (muxerStarted) runCatching { muxer?.stop() }
            muxer?.release()
        }
    }

    private fun transcodeRawPcmTrack(
        inputFile: File,
        audioTrack: Int,
        inputFormat: MediaFormat,
        outputFile: File,
        startUs: Long,
        endUs: Long
    ): File? {
        val sampleRate = inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val channels = inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        require(sampleRate > 0 && channels > 0) { "A faixa PCM não possui parâmetros de áudio válidos." }
        val encoding = if (inputFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
            inputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
        } else {
            AudioFormat.ENCODING_PCM_16BIT
        }
        val bytesPerSample = when (encoding) {
            AudioFormat.ENCODING_PCM_8BIT -> 1
            AudioFormat.ENCODING_PCM_16BIT -> 2
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
            AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 4
            else -> throw IllegalArgumentException("O formato PCM de áudio não é suportado: $encoding")
        }
        val frameBytes = bytesPerSample * channels
        val extractor = MediaExtractor()
        val pcm = ByteArrayOutputStream()
        try {
            extractor.setDataSource(inputFile.absolutePath)
            extractor.selectTrack(audioTrack)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val bufferSize = if (inputFormat.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                max(MAX_SAMPLE_BUFFER_BYTES, inputFormat.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE))
            } else {
                MAX_SAMPLE_BUFFER_BYTES
            }
            val buffer = ByteBuffer.allocate(bufferSize)
            val info = MediaCodec.BufferInfo()
            while (true) {
                val sampleTime = extractor.sampleTime
                if (sampleTime < 0L || sampleTime >= endUs) break
                buffer.clear()
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val frameCount = size / frameBytes
                val chunkDurationUs = frameCount.toLong() * 1_000_000L / sampleRate
                val firstFrame = if (sampleTime < startUs) {
                    (((startUs - sampleTime) * sampleRate + 999_999L) / 1_000_000L)
                        .toInt().coerceIn(0, frameCount)
                } else {
                    0
                }
                val lastFrame = if (sampleTime + chunkDurationUs > endUs) {
                    (((endUs - sampleTime) * sampleRate) / 1_000_000L)
                        .toInt().coerceIn(firstFrame, frameCount)
                } else {
                    frameCount
                }
                if (lastFrame > firstFrame) {
                    info.set(
                        firstFrame * frameBytes,
                        (lastFrame - firstFrame) * frameBytes,
                        max(0L, sampleTime + firstFrame.toLong() * 1_000_000L / sampleRate),
                        0
                    )
                    pcm.write(convertPcmToStereoOrMono(buffer, info, channels, encoding))
                    if (pcm.size() > MAX_PCM_BYTES) {
                        throw IllegalArgumentException("O áudio extraído excede o limite permitido.")
                    }
                }
                extractor.advance()
            }
        } finally {
            extractor.release()
        }

        val decodedPcm = pcm.toByteArray()
        if (decodedPcm.isEmpty() || sampleRate <= 0 || channels <= 0) return null
        val outputChannels = if (channels == 1) 1 else 2
        val targetRate = chooseAacSampleRate(sampleRate)
        val normalized = resamplePcm16(decodedPcm, outputChannels, sampleRate, targetRate)
        return encodePcmToM4a(normalized, outputChannels, targetRate, outputFile)
    }

    private fun transcodeAudioTrack(
        inputFile: File,
        audioTrack: Int,
        inputFormat: MediaFormat,
        outputFile: File,
        startUs: Long,
        endUs: Long
    ): File? {
        val mime = inputFormat.getString(MediaFormat.KEY_MIME)
            ?: throw IllegalArgumentException("Não foi possível identificar o formato do áudio.")
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        val pcm = ByteArrayOutputStream()
        var sampleRate = 0
        var channelCount = 0
        var pcmEncoding = AudioFormat.ENCODING_PCM_16BIT

        try {
            extractor.setDataSource(inputFile.absolutePath)
            extractor.selectTrack(audioTrack)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(inputFormat, null, null, 0)
            decoder.start()

            var inputDone = false
            var outputDone = false
            val info = MediaCodec.BufferInfo()
            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = decoder.dequeueInputBuffer(10_000L)
                    if (inputIndex >= 0) {
                        val inputBuffer = decoder.getInputBuffer(inputIndex)
                            ?: throw IllegalStateException("O decodificador não forneceu um buffer de entrada.")
                        inputBuffer.clear()
                        val sampleTime = extractor.sampleTime
                        if (sampleTime < 0L || sampleTime >= endUs) {
                            decoder.queueInputBuffer(
                                inputIndex, 0, 0, endUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            val sampleSize = extractor.readSampleData(inputBuffer, 0)
                            if (sampleSize < 0) {
                                decoder.queueInputBuffer(
                                    inputIndex, 0, 0, endUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                )
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(
                                    inputIndex, 0, sampleSize, sampleTime, extractor.sampleFlags
                                )
                                extractor.advance()
                            }
                        }
                    }
                }

                when (val outputIndex = decoder.dequeueOutputBuffer(info, 10_000L)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val decodedFormat = decoder.outputFormat
                        sampleRate = decodedFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channelCount = decodedFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        pcmEncoding = if (decodedFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            decodedFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        } else {
                            AudioFormat.ENCODING_PCM_16BIT
                        }
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER, MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                    else -> if (outputIndex >= 0) {
                        if (info.size > 0 &&
                            info.presentationTimeUs >= startUs &&
                            info.presentationTimeUs < endUs
                        ) {
                            if (sampleRate <= 0 || channelCount <= 0) {
                                val decodedFormat = decoder.outputFormat
                                sampleRate = decodedFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                                channelCount = decodedFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                                pcmEncoding = if (decodedFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                    decodedFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                                } else {
                                    AudioFormat.ENCODING_PCM_16BIT
                                }
                            }
                            val outputBuffer = decoder.getOutputBuffer(outputIndex)
                                ?: throw IllegalStateException("O decodificador não forneceu áudio PCM.")
                            val converted = convertPcmToStereoOrMono(
                                outputBuffer, info, channelCount, pcmEncoding
                            )
                            pcm.write(converted)
                            if (pcm.size() > MAX_PCM_BYTES) {
                                throw IllegalArgumentException("O áudio extraído excede o limite permitido.")
                            }
                        }
                        val reachedEnd = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        decoder.releaseOutputBuffer(outputIndex, false)
                        if (reachedEnd) outputDone = true
                    }
                }
            }
        } finally {
            runCatching { decoder?.stop() }
            decoder?.release()
            extractor.release()
        }

        val decodedPcm = pcm.toByteArray()
        if (decodedPcm.isEmpty() || sampleRate <= 0 || channelCount <= 0) return null

        val outputChannels = if (channelCount == 1) 1 else 2
        val targetSampleRate = chooseAacSampleRate(sampleRate)
        val normalizedPcm = resamplePcm16(decodedPcm, outputChannels, sampleRate, targetSampleRate)
        return encodePcmToM4a(normalizedPcm, outputChannels, targetSampleRate, outputFile)
    }

    private fun convertPcmToStereoOrMono(
        source: ByteBuffer,
        info: MediaCodec.BufferInfo,
        sourceChannels: Int,
        encoding: Int
    ): ByteArray {
        val bytesPerSample = when (encoding) {
            AudioFormat.ENCODING_PCM_8BIT -> 1
            AudioFormat.ENCODING_PCM_16BIT -> 2
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
            AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 4
            else -> throw IllegalArgumentException("O formato PCM de áudio não é suportado: $encoding")
        }
        val frameBytes = bytesPerSample * sourceChannels
        val frameCount = info.size / frameBytes
        if (frameCount <= 0) return ByteArray(0)

        val input = source.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        input.position(info.offset)
        input.limit(info.offset + frameCount * frameBytes)
        val outputChannels = if (sourceChannels == 1) 1 else 2
        val output = ByteBuffer.allocate(frameCount * outputChannels * 2).order(ByteOrder.LITTLE_ENDIAN)

        repeat(frameCount) {
            if (sourceChannels == 1) {
                output.putShort(readPcmSample(input, encoding).toShort())
            } else {
                var leftSum = 0
                var leftCount = 0
                var rightSum = 0
                var rightCount = 0
                repeat(sourceChannels) { channel ->
                    val sample = readPcmSample(input, encoding)
                    if (channel % 2 == 0) {
                        leftSum += sample
                        leftCount++
                    } else {
                        rightSum += sample
                        rightCount++
                    }
                }
                output.putShort((leftSum / leftCount).coerceIn(-32768, 32767).toShort())
                output.putShort((rightSum / rightCount).coerceIn(-32768, 32767).toShort())
            }
        }
        return output.array()
    }

    private fun readPcmSample(buffer: ByteBuffer, encoding: Int): Int {
        return when (encoding) {
            AudioFormat.ENCODING_PCM_8BIT -> ((buffer.get().toInt() and 0xff) - 128) shl 8
            AudioFormat.ENCODING_PCM_16BIT -> buffer.short.toInt()
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> {
                val first = buffer.get().toInt() and 0xff
                val second = buffer.get().toInt() and 0xff
                val third = buffer.get().toInt()
                ((first or (second shl 8) or (third shl 16)) shr 8)
            }
            AudioFormat.ENCODING_PCM_32BIT -> buffer.int shr 16
            AudioFormat.ENCODING_PCM_FLOAT ->
                (buffer.float.coerceIn(-1f, 1f) * Short.MAX_VALUE).roundToInt()
            else -> throw IllegalArgumentException("O formato PCM de áudio não é suportado: $encoding")
        }
    }

    private fun chooseAacSampleRate(sampleRate: Int): Int {
        val supported = setOf(8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000)
        return if (sampleRate in supported) sampleRate else 48000
    }

    private fun resamplePcm16(
        pcm: ByteArray,
        channels: Int,
        sourceRate: Int,
        targetRate: Int
    ): ByteArray {
        if (sourceRate == targetRate) return pcm
        val input = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN)
        val sourceFrames = pcm.size / (channels * 2)
        if (sourceFrames <= 1) return pcm
        val samples = ShortArray(sourceFrames * channels)
        for (index in samples.indices) samples[index] = input.short

        val targetFrames = (sourceFrames.toDouble() * targetRate / sourceRate).roundToInt().coerceAtLeast(1)
        val output = ByteBuffer.allocate(targetFrames * channels * 2).order(ByteOrder.LITTLE_ENDIAN)
        repeat(targetFrames) { frame ->
            val sourcePosition = frame.toDouble() * sourceRate / targetRate
            val firstFrame = floor(sourcePosition).toInt().coerceIn(0, sourceFrames - 1)
            val secondFrame = min(firstFrame + 1, sourceFrames - 1)
            val fraction = sourcePosition - firstFrame
            repeat(channels) { channel ->
                val first = samples[firstFrame * channels + channel].toDouble()
                val second = samples[secondFrame * channels + channel].toDouble()
                val value = (first + (second - first) * fraction).roundToInt().coerceIn(-32768, 32767)
                output.putShort(value.toShort())
            }
        }
        return output.array()
    }

    private fun encodePcmToM4a(
        pcm: ByteArray,
        channels: Int,
        sampleRate: Int,
        outputFile: File
    ): File {
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        try {
            val outputFormat = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels
            ).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, if (channels == 1) 64_000 else 128_000)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
            }
            encoder.configure(outputFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

            val frameBytes = channels * 2
            var inputOffset = 0
            var inputDone = false
            var outputDone = false
            var outputTrack = -1
            var samplesWritten = 0
            val info = MediaCodec.BufferInfo()

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = encoder.dequeueInputBuffer(10_000L)
                    if (inputIndex >= 0) {
                        val inputBuffer = encoder.getInputBuffer(inputIndex)
                            ?: throw IllegalStateException("O codificador não forneceu um buffer de entrada.")
                        inputBuffer.clear()
                        if (inputOffset >= pcm.size) {
                            val presentationTimeUs =
                                (pcm.size / frameBytes).toLong() * 1_000_000L / sampleRate
                            encoder.queueInputBuffer(
                                inputIndex, 0, 0, presentationTimeUs,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            val available = min(inputBuffer.remaining(), pcm.size - inputOffset)
                            val chunkSize = available - (available % frameBytes)
                            if (chunkSize <= 0) {
                                throw IllegalStateException("O buffer do codificador é menor que um quadro PCM.")
                            }
                            inputBuffer.put(pcm, inputOffset, chunkSize)
                            val presentationTimeUs =
                                (inputOffset / frameBytes).toLong() * 1_000_000L / sampleRate
                            encoder.queueInputBuffer(inputIndex, 0, chunkSize, presentationTimeUs, 0)
                            inputOffset += chunkSize
                        }
                    }
                }

                when (val outputIndex = encoder.dequeueOutputBuffer(info, 10_000L)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        outputTrack = muxer.addTrack(encoder.outputFormat)
                        muxer.start()
                        muxerStarted = true
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER, MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                    else -> if (outputIndex >= 0) {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            if (!muxerStarted || outputTrack < 0) {
                                throw IllegalStateException("O contêiner M4A não foi inicializado.")
                            }
                            val encoded = encoder.getOutputBuffer(outputIndex)
                                ?: throw IllegalStateException("O codificador não forneceu áudio AAC.")
                            encoded.position(info.offset)
                            encoded.limit(info.offset + info.size)
                            muxer.writeSampleData(outputTrack, encoded, info)
                            samplesWritten++
                        }
                        val reachedEnd = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        encoder.releaseOutputBuffer(outputIndex, false)
                        if (reachedEnd) outputDone = true
                    }
                }
            }

            if (!muxerStarted || samplesWritten == 0) {
                throw IllegalStateException("Não foi possível codificar a faixa de áudio em AAC.")
            }
            muxer.stop()
            muxerStarted = false
        } catch (error: Exception) {
            outputFile.delete()
            throw error
        } finally {
            if (muxerStarted) runCatching { muxer?.stop() }
            muxer?.release()
            runCatching { encoder.stop() }
            encoder.release()
        }

        if (!outputFile.isFile || outputFile.length() <= 0L) {
            throw IllegalStateException("A conversão de áudio não produziu um arquivo M4A.")
        }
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
            throw IllegalArgumentException("O áudio deve ter no máximo 60 segundos.")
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
