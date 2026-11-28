package de.loicezt.stickers.video

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.muxer.BufferInfo
import androidx.media3.muxer.OggMuxer
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

@UnstableApi
@RequiresApi(Build.VERSION_CODES.Q)
class OpusAudioExporter {
    companion object {
        const val SAMPLE_RATE = 48_000
        const val MAX_DURATION_SECONDS = 10
        private const val BIT_RATE = 32_000
        private const val TIMEOUT_US = 10_000L
    }

    fun export(
        inputFile: File,
        outputFile: File,
        startTimeUs: Long = 0L,
        endTimeUs: Long = 0L,
    ): Int {
        require(inputFile.isFile) { "The source video is unavailable" }
        require(startTimeUs >= 0L) { "Audio start time cannot be negative" }
        require(endTimeUs == 0L || endTimeUs > startTimeUs) { "Audio end time must be after its start time" }
        outputFile.parentFile?.mkdirs()

        val pcm = decodeAudio(inputFile, startTimeUs, endTimeUs)
        val mono = downmixAndResample(pcm.samples, pcm.channels, pcm.sampleRate)
        require(mono.isNotEmpty()) { "The video does not contain a decodable audio track" }

        encodeOpus(mono, outputFile)
        return ceil(mono.size.toDouble() / SAMPLE_RATE).toInt().coerceIn(1, MAX_DURATION_SECONDS)
    }

    private data class DecodedAudio(
        val samples: ShortArray,
        val sampleRate: Int,
        val channels: Int,
    )

    private fun decodeAudio(inputFile: File, startTimeUs: Long, endTimeUs: Long): DecodedAudio {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(inputFile.absolutePath)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("The video has no audio track")

            val sourceFormat = extractor.getTrackFormat(track)
            val mime = sourceFormat.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalArgumentException("The audio format has no MIME type")
            extractor.selectTrack(track)
            if (startTimeUs > 0L) {
                extractor.seekTo(startTimeUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }

            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(sourceFormat, null, null, 0)
            decoder.start()

            val output = ByteArrayOutputStream()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var outputFormat = decoder.outputFormat

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = decoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val inputBuffer = decoder.getInputBuffer(inputIndex)
                            ?: throw IllegalStateException("Decoder input buffer is unavailable")
                        inputBuffer.clear()
                        val size = extractor.readSampleData(inputBuffer, 0)
                        val sampleTimeUs = extractor.sampleTime
                        if (size < 0 || (endTimeUs > 0L && sampleTimeUs >= endTimeUs)) {
                            decoder.queueInputBuffer(
                                inputIndex,
                                0,
                                0,
                                endTimeUs,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(
                                inputIndex,
                                0,
                                size,
                                sampleTimeUs,
                                0,
                            )
                            extractor.advance()
                        }
                    }
                }

                when (val outputIndex = decoder.dequeueOutputBuffer(info, TIMEOUT_US)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> outputFormat = decoder.outputFormat
                    MediaCodec.INFO_TRY_AGAIN_LATER, MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                    else -> if (outputIndex >= 0) {
                        if (info.size > 0) {
                            val buffer = decoder.getOutputBuffer(outputIndex)
                                ?: throw IllegalStateException("Decoder output buffer is unavailable")
                            val data = buffer.duplicate()
                            data.position(info.offset)
                            data.limit(info.offset + info.size)
                            val bytes = ByteArray(data.remaining())
                            data.get(bytes)

                            val channels = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            val rate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            val pcmEncoding = if (outputFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                outputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            } else {
                                AudioFormat.ENCODING_PCM_16BIT
                            }
                            val bytesPerSample = when (pcmEncoding) {
                                AudioFormat.ENCODING_PCM_16BIT -> 2
                                AudioFormat.ENCODING_PCM_FLOAT -> 4
                                else -> throw IllegalArgumentException("Unsupported decoded PCM encoding: $pcmEncoding")
                            }
                            val frameSize = channels * bytesPerSample
                            val frameCount = bytes.size / frameSize
                            val firstFrame = ceil(
                                (startTimeUs - info.presentationTimeUs).coerceAtLeast(0L).toDouble() *
                                    rate / 1_000_000.0
                            ).toInt().coerceIn(0, frameCount)
                            val lastFrame = if (endTimeUs > 0L) {
                                ceil(
                                    (endTimeUs - info.presentationTimeUs).coerceAtLeast(0L).toDouble() *
                                        rate / 1_000_000.0
                                ).toInt().coerceIn(firstFrame, frameCount)
                            } else {
                                frameCount
                            }
                            if (lastFrame > firstFrame) {
                                val byteStart = firstFrame * frameSize
                                val byteEnd = lastFrame * frameSize
                                output.write(bytes, byteStart, byteEnd - byteStart)
                            }

                            val maxDurationUs = if (endTimeUs > 0L) {
                                min(endTimeUs - startTimeUs, MAX_DURATION_SECONDS * 1_000_000L)
                            } else {
                                MAX_DURATION_SECONDS * 1_000_000L
                            }
                            val maxBytes = (maxDurationUs.toDouble() * rate * frameSize / 1_000_000.0).toInt()
                            if (output.size() > maxBytes) {
                                val capped = output.toByteArray().copyOf(maxBytes)
                                output.reset()
                                output.write(capped)
                            }
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                        decoder.releaseOutputBuffer(outputIndex, false)
                    }
                }
            }

            val sampleRate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val pcmEncoding = if (outputFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                outputFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }
            val samples = readPcm16(output.toByteArray(), pcmEncoding)
            return DecodedAudio(samples, sampleRate, channels)
        } finally {
            runCatching { decoder?.stop() }
            runCatching { decoder?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun readPcm16(bytes: ByteArray, encoding: Int): ShortArray {
        val input = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        return when (encoding) {
            AudioFormat.ENCODING_PCM_16BIT -> ShortArray(bytes.size / 2) {
                input.short
            }
            AudioFormat.ENCODING_PCM_FLOAT -> ShortArray(bytes.size / 4) {
                (input.float.coerceIn(-1f, 1f) * Short.MAX_VALUE).toInt().toShort()
            }
            else -> throw IllegalArgumentException("Unsupported decoded PCM encoding: $encoding")
        }
    }

    private fun downmixAndResample(samples: ShortArray, channels: Int, sourceRate: Int): ShortArray {
        require(channels in 1..8) { "Unsupported audio channel count: $channels" }
        require(sourceRate > 0) { "Invalid source audio sample rate" }

        val frameCount = samples.size / channels
        if (frameCount == 0) return ShortArray(0)

        val mono = FloatArray(frameCount)
        for (frame in 0 until frameCount) {
            var sum = 0f
            for (channel in 0 until channels) {
                sum += samples[frame * channels + channel] / 32768f
            }
            mono[frame] = sum / channels
        }

        val targetCount = min(
            MAX_DURATION_SECONDS * SAMPLE_RATE,
            floor(frameCount.toDouble() * SAMPLE_RATE / sourceRate).toInt(),
        )
        if (sourceRate == SAMPLE_RATE) {
            return ShortArray(min(targetCount, mono.size)) {
                (mono[it].coerceIn(-1f, 1f) * Short.MAX_VALUE).toInt().toShort()
            }
        }

        return ShortArray(targetCount) { index ->
            val sourcePosition = index.toDouble() * sourceRate / SAMPLE_RATE
            val left = min(sourcePosition.toInt(), mono.lastIndex)
            val right = min(left + 1, mono.lastIndex)
            val fraction = (sourcePosition - left).toFloat()
            val sample = mono[left] + (mono[right] - mono[left]) * fraction
            (sample.coerceIn(-1f, 1f) * Short.MAX_VALUE).toInt().toShort()
        }
    }

    private fun encodeOpus(samples: ShortArray, outputFile: File) {
        val encoderFormat = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_OPUS,
            SAMPLE_RATE,
            1,
        ).apply {
            setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
            setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
        }
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
        val fileStream = FileOutputStream(outputFile)
        var muxer: OggMuxer? = null
        var trackId = -1
        var inputOffset = 0
        var inputDone = false
        var outputDone = false

        try {
            encoder.configure(encoderFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()
            val info = MediaCodec.BufferInfo()

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = encoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val input = encoder.getInputBuffer(inputIndex)
                            ?: throw IllegalStateException("Opus encoder input buffer is unavailable")
                        input.clear()
                        val count = min(input.remaining() / 2, samples.size - inputOffset)
                        val ptsUs = inputOffset.toLong() * 1_000_000L / SAMPLE_RATE
                        for (index in 0 until count) {
                            input.putShort(samples[inputOffset + index])
                        }
                        inputOffset += count
                        val flags = if (inputOffset >= samples.size) {
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM
                        } else {
                            0
                        }
                        encoder.queueInputBuffer(
                            inputIndex,
                            0,
                            count * 2,
                            ptsUs,
                            flags,
                        )
                        inputDone = flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    }
                }

                when (val outputIndex = encoder.dequeueOutputBuffer(info, TIMEOUT_US)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outputFormat = encoder.outputFormat
                        val opusHead = outputFormat.getByteBuffer("csd-0")?.let { csd ->
                            val copy = csd.duplicate()
                            copy.position(0)
                            ByteArray(copy.remaining()).also(copy::get)
                        } ?: throw IllegalStateException("Opus encoder did not provide OpusHead data")
                        val format = Format.Builder()
                            .setSampleMimeType(MimeTypes.AUDIO_OPUS)
                            .setSampleRate(outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE))
                            .setChannelCount(outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                            .setInitializationData(listOf(opusHead))
                            .build()
                        muxer = OggMuxer.Builder(fileStream.channel).build()
                        trackId = muxer.addTrack(format)
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER, MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                    else -> if (outputIndex >= 0) {
                        if (info.size > 0) {
                            val output = encoder.getOutputBuffer(outputIndex)
                                ?: throw IllegalStateException("Opus encoder output buffer is unavailable")
                            val packet = output.duplicate()
                            packet.position(info.offset)
                            packet.limit(info.offset + info.size)
                            val sample = packet.slice()
                            val bufferInfo = BufferInfo(info.presentationTimeUs, info.size, 0)
                            (muxer ?: throw IllegalStateException("Opus muxer is not initialized"))
                                .writeSampleData(trackId, sample, bufferInfo)
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                        encoder.releaseOutputBuffer(outputIndex, false)
                    }
                }
            }

            if (muxer == null) throw IllegalStateException("Opus encoder produced no output")
            muxer.close()
            muxer = null
        } finally {
            runCatching { muxer?.close() }
            runCatching { encoder.stop() }
            runCatching { encoder.release() }
            runCatching { fileStream.close() }
        }
    }
}
