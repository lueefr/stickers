import struct
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import validate_audio_sticker as validator


def _riff_chunk(tag: bytes, payload: bytes) -> bytes:
    chunk = tag + struct.pack("<I", len(payload)) + payload
    return chunk + (b"\x00" if len(payload) & 1 else b"")


def _animated_webp(duration_ms: int = 1000) -> bytes:
    vp8x = bytes((0x02, 0, 0, 0)) + b"\x00\x00\x00" + b"\x00\x00\x00"
    anim = b"\x00" * 6
    anmf = b"\x00" * 12 + duration_ms.to_bytes(3, "little") + b"\x00" + _riff_chunk(b"VP8 ", b"frame")
    body = b"WEBP" + _riff_chunk(b"VP8X", vp8x) + _riff_chunk(b"ANIM", anim) + _riff_chunk(b"ANMF", anmf)
    return b"RIFF" + struct.pack("<I", len(body)) + body


def _ogg_page(packet: bytes, sequence: int, flags: int, granule: int) -> bytes:
    full, remainder = divmod(len(packet), 255)
    lacing = bytes([255] * full + [remainder])
    page = bytearray(
        b"OggS"
        + bytes((0, flags))
        + struct.pack("<QIII", granule, 0x12345678, sequence, 0)
        + bytes((len(lacing),))
        + lacing
        + packet
    )
    struct.pack_into("<I", page, 22, validator._ogg_crc(page))
    return bytes(page)


def _opus_stream(channels: int = 1, sample_rate: int = 48_000) -> bytes:
    head = (
        b"OpusHead"
        + bytes((1, channels))
        + struct.pack("<HIhB", 312, sample_rate, 0, 0)
    )
    vendor = b"testunit"
    tags = b"OpusTags" + struct.pack("<I", len(vendor)) + vendor + struct.pack("<I", 0)
    audio = b"\xf8\xff\xfe"
    return (
        _ogg_page(head, 0, 0x02, 0)
        + _ogg_page(tags, 1, 0, 0)
        + _ogg_page(audio, 2, 0x04, 48_312)
    )


class AudioStickerValidationTests(unittest.TestCase):
    def test_accepts_animated_webp(self):
        result = validator.inspect_webp(_animated_webp())
        self.assertTrue(result["animated"])
        self.assertEqual(result["frames"], 1)
        self.assertEqual(result["duration_seconds"], 1.0)
        self.assertEqual((result["width"], result["height"]), (1, 1))

    def test_rejects_static_webp(self):
        webp = bytearray(_animated_webp())
        webp[20] = 0
        with self.assertRaisesRegex(validator.ValidationError, "static"):
            validator.inspect_webp(bytes(webp))

    def test_accepts_mono_48khz_ogg_opus(self):
        result = validator.inspect_ogg_opus(_opus_stream())
        self.assertEqual(result["codec"], "opus")
        self.assertEqual(result["sample_rate"], 48_000)
        self.assertEqual(result["channels"], 1)
        self.assertEqual(result["duration_seconds"], 1.0)
        self.assertTrue(result["crc_valid"])

    def test_rejects_stereo_opus(self):
        with self.assertRaisesRegex(validator.ValidationError, "mono"):
            validator.inspect_ogg_opus(_opus_stream(channels=2))

    def test_rejects_wrong_opus_sample_rate(self):
        with self.assertRaisesRegex(validator.ValidationError, "48000"):
            validator.inspect_ogg_opus(_opus_stream(sample_rate=44_100))

    def test_rejects_corrupt_ogg_crc(self):
        stream = bytearray(_opus_stream())
        stream[30] ^= 0x01
        with self.assertRaisesRegex(validator.ValidationError, "CRC mismatch"):
            validator.inspect_ogg_opus(bytes(stream))


    def test_validate_pair_accepts_matching_media(self):
        with TemporaryDirectory() as directory:
            webp_path = Path(directory) / "sticker.webp"
            audio_path = Path(directory) / "audio.ogg"
            webp_path.write_bytes(_animated_webp())
            audio_path.write_bytes(_opus_stream())
            with patch.object(
                validator,
                "decode_with_ffmpeg",
                return_value={"decoded": False, "note": "mocked"},
            ):
                result = validator.validate_pair(webp_path, audio_path)
        self.assertTrue(result["valid"])
        self.assertEqual(result["webp"]["duration_seconds"], 1.0)
        self.assertEqual(result["audio"]["duration_seconds"], 1.0)

    def test_validate_pair_rejects_mismatched_media_durations(self):
        with TemporaryDirectory() as directory:
            webp_path = Path(directory) / "sticker.webp"
            audio_path = Path(directory) / "audio.ogg"
            webp_path.write_bytes(_animated_webp(duration_ms=3000))
            audio_path.write_bytes(_opus_stream())
            with patch.object(
                validator,
                "decode_with_ffmpeg",
                return_value={"decoded": False, "note": "mocked"},
            ):
                with self.assertRaisesRegex(validator.ValidationError, "durations differ"):
                    validator.validate_pair(webp_path, audio_path)

    def test_rejects_truncated_ogg(self):
        with self.assertRaises(validator.ValidationError):
            validator.inspect_ogg_opus(_opus_stream()[:-1])


if __name__ == "__main__":
    unittest.main()
