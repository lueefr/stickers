package de.loicezt.stickers.audio

import java.io.ByteArrayOutputStream
import kotlin.random.Random

/**
 * Builds an Ogg container for 48 kHz Opus packets using the public Ogg and
 * Opus container specifications (RFC 3533 and RFC 7845).
 *
 * AudioEngine supplies consecutive 20 ms packets. The last page's granule
 * position trims encoder padding so the visible duration matches the PCM
 * input exactly after the decoder applies Opus pre-skip.
 */
object OggOpusWriter {
    private const val PAGE_HEADER_SIZE = 27
    private const val MAX_PAGE_SEGMENTS = 255
    private const val MAX_PAGE_PAYLOAD = MAX_PAGE_SEGMENTS * 255
    private const val OPUS_FRAME_SAMPLES = 960
    private const val OGG_CRC_POLYNOMIAL = 0x04C11DB7

    private val vendorName = "StickersApp".toByteArray(Charsets.UTF_8)

    fun buildOggOpus(
        packets: List<ByteArray>,
        preSkip: Int = 312,
        totalSamples: Int,
        channels: Int = 1,
        sampleRate: Int = 48_000
    ): ByteArray {
        require(packets.isNotEmpty()) { "An Opus stream must contain audio packets." }
        require(channels in 1..2) { "The Opus mapping family used here supports mono or stereo." }
        require(sampleRate > 0) { "The original sample rate must be positive." }
        require(totalSamples > 0) { "The PCM stream must contain samples." }

        val packetCount = packets.size.toLong()
        val decodedSamples = packetCount * OPUS_FRAME_SAMPLES
        val minSamples = (packetCount - 1L) * OPUS_FRAME_SAMPLES
        require(totalSamples.toLong() in minSamples..decodedSamples) {
            "The final Opus packet cannot represent the requested PCM duration."
        }

        val safePreSkip = preSkip.coerceIn(0, 65_535).toLong()
        val finalGranule = safePreSkip + totalSamples.toLong()
        val serial = Random.nextInt()
        val output = ByteArrayOutputStream(packets.sumOf { it.size + 8 } + 256)

        appendPage(
            output = output,
            headerType = 0x02,
            granulePosition = 0L,
            serial = serial,
            sequence = 0,
            packets = listOf(createIdentificationHeader(safePreSkip.toInt(), channels, sampleRate))
        )
        appendPage(
            output = output,
            headerType = 0x00,
            granulePosition = 0L,
            serial = serial,
            sequence = 1,
            packets = listOf(createCommentHeader())
        )

        var packetIndex = 0
        var completedPackets = 0L
        var sequence = 2

        while (packetIndex < packets.size) {
            val pagePackets = ArrayList<ByteArray>()
            var pageSegments = 0
            var pagePayloadBytes = 0

            while (packetIndex < packets.size) {
                val packet = packets[packetIndex]
                require(packet.isNotEmpty() && packet.size <= MAX_PAGE_PAYLOAD) {
                    "An Opus packet is empty or too large for one Ogg page."
                }

                val packetSegments = packet.size / 255 + 1
                if (pagePackets.isNotEmpty() &&
                    (pageSegments + packetSegments > MAX_PAGE_SEGMENTS ||
                        pagePayloadBytes + packet.size > MAX_PAGE_PAYLOAD)
                ) {
                    break
                }
                require(packetSegments <= MAX_PAGE_SEGMENTS) {
                    "An Opus packet exceeds the Ogg page segment limit."
                }

                pagePackets.add(packet)
                pageSegments += packetSegments
                pagePayloadBytes += packet.size
                packetIndex++
            }

            completedPackets += pagePackets.size.toLong()
            val isLastPage = packetIndex == packets.size
            val granulePosition = if (isLastPage) {
                finalGranule
            } else {
                safePreSkip + completedPackets * OPUS_FRAME_SAMPLES
            }

            appendPage(
                output = output,
                headerType = if (isLastPage) 0x04 else 0x00,
                granulePosition = granulePosition,
                serial = serial,
                sequence = sequence++,
                packets = pagePackets
            )
        }

        return output.toByteArray()
    }

    private fun createIdentificationHeader(preSkip: Int, channels: Int, sampleRate: Int): ByteArray {
        return ByteArray(19).also { header ->
            "OpusHead".toByteArray(Charsets.US_ASCII).copyInto(header, 0)
            header[8] = 1
            header[9] = channels.toByte()
            writeUnsignedShortLittleEndian(header, 10, preSkip)
            writeUnsignedIntLittleEndian(header, 12, sampleRate)
            // Output gain and channel mapping family are zero for mono/stereo.
        }
    }

    private fun createCommentHeader(): ByteArray {
        return ByteArray(8 + 4 + vendorName.size + 4).also { header ->
            "OpusTags".toByteArray(Charsets.US_ASCII).copyInto(header, 0)
            writeUnsignedIntLittleEndian(header, 8, vendorName.size)
            vendorName.copyInto(header, 12)
            writeUnsignedIntLittleEndian(header, 12 + vendorName.size, 0)
        }
    }

    private fun appendPage(
        output: ByteArrayOutputStream,
        headerType: Int,
        granulePosition: Long,
        serial: Int,
        sequence: Int,
        packets: List<ByteArray>
    ) {
        val lacingValues = ArrayList<Int>()
        var payloadSize = 0

        for (packet in packets) {
            payloadSize += packet.size
            var remaining = packet.size
            while (remaining >= 255) {
                lacingValues.add(255)
                remaining -= 255
            }
            lacingValues.add(remaining)
        }

        require(lacingValues.size <= MAX_PAGE_SEGMENTS)
        require(payloadSize <= MAX_PAGE_PAYLOAD)

        val page = ByteArray(PAGE_HEADER_SIZE + lacingValues.size + payloadSize)
        page[0] = 'O'.code.toByte()
        page[1] = 'g'.code.toByte()
        page[2] = 'g'.code.toByte()
        page[3] = 'S'.code.toByte()
        page[4] = 0
        page[5] = headerType.toByte()
        writeLongLittleEndian(page, 6, granulePosition)
        writeUnsignedIntLittleEndian(page, 14, serial)
        writeUnsignedIntLittleEndian(page, 18, sequence)
        writeUnsignedIntLittleEndian(page, 22, 0)
        page[26] = lacingValues.size.toByte()

        for (index in lacingValues.indices) {
            page[PAGE_HEADER_SIZE + index] = lacingValues[index].toByte()
        }

        var payloadOffset = PAGE_HEADER_SIZE + lacingValues.size
        for (packet in packets) {
            packet.copyInto(page, payloadOffset)
            payloadOffset += packet.size
        }

        writeUnsignedIntLittleEndian(page, 22, calculatePageChecksum(page))
        output.write(page)
    }

    private fun calculatePageChecksum(page: ByteArray): Int {
        var checksum = 0
        for (value in page) {
            checksum = checksum xor ((value.toInt() and 0xff) shl 24)
            repeat(8) {
                checksum = if ((checksum and Int.MIN_VALUE) != 0) {
                    (checksum shl 1) xor OGG_CRC_POLYNOMIAL
                } else {
                    checksum shl 1
                }
            }
        }
        return checksum
    }

    private fun writeUnsignedShortLittleEndian(destination: ByteArray, offset: Int, value: Int) {
        destination[offset] = value.toByte()
        destination[offset + 1] = (value ushr 8).toByte()
    }

    private fun writeUnsignedIntLittleEndian(destination: ByteArray, offset: Int, value: Int) {
        for (index in 0 until 4) {
            destination[offset + index] = (value ushr (index * 8)).toByte()
        }
    }

    private fun writeLongLittleEndian(destination: ByteArray, offset: Int, value: Long) {
        for (index in 0 until 8) {
            destination[offset + index] = (value ushr (index * 8)).toByte()
        }
    }

    /**
     * Identifies streams generated by this app so an already-compliant Ogg
     * file can be retained without encoding it again.
     */
    fun isCleanStickersAppOgg(bytes: ByteArray): Boolean {
        if (bytes.size < 96 ||
            bytes[0] != 'O'.code.toByte() ||
            bytes[1] != 'g'.code.toByte() ||
            bytes[2] != 'g'.code.toByte() ||
            bytes[3] != 'S'.code.toByte()
        ) {
            return false
        }
        val headerBytes = minOf(bytes.size, 256)
        return containsAscii(bytes, "OpusHead", headerBytes) &&
            containsAscii(bytes, "StickersApp", headerBytes)
    }

    private fun containsAscii(bytes: ByteArray, text: String, limit: Int): Boolean {
        val needle = text.toByteArray(Charsets.US_ASCII)
        if (needle.size > limit) return false
        for (start in 0..(limit - needle.size)) {
            var matches = true
            for (index in needle.indices) {
                if (bytes[start + index] != needle[index]) {
                    matches = false
                    break
                }
            }
            if (matches) return true
        }
        return false
    }
}
