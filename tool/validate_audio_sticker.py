#!/usr/bin/env python3
"""Validate an exported animated WebP + Ogg/Opus sound-sticker pair."""

from __future__ import annotations

import argparse
import json
import shutil
import struct
import subprocess
import sys
from pathlib import Path


MAX_MEDIA_BYTES = 1_000_000
MAX_AUDIO_SECONDS = 10.0
OPUS_RATE = 48_000


class ValidationError(ValueError):
    pass


def _ogg_crc(data: bytes) -> int:
    crc = 0
    for value in data:
        crc ^= value << 24
        for _ in range(8):
            crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if crc & 0x80000000 else (crc << 1) & 0xFFFFFFFF
    return crc


def inspect_webp(data: bytes) -> dict[str, int | bool]:
    if len(data) < 12 or data[:4] != b"RIFF" or data[8:12] != b"WEBP":
        raise ValidationError("sticker is not a RIFF/WebP file")
    if struct.unpack_from("<I", data, 4)[0] != len(data) - 8:
        raise ValidationError("WebP RIFF length does not match the file size")

    chunks: list[tuple[bytes, bytes]] = []
    offset = 12
    while offset < len(data):
        if offset + 8 > len(data):
            raise ValidationError("truncated WebP chunk header")
        tag = data[offset:offset + 4]
        size = struct.unpack_from("<I", data, offset + 4)[0]
        start = offset + 8
        end = start + size
        if end > len(data):
            raise ValidationError(f"WebP chunk {tag!r} extends past end of file")
        chunks.append((tag, data[start:end]))
        offset = end + (size & 1)

    extended = next((payload for tag, payload in chunks if tag == b"VP8X"), None)
    if extended is None or len(extended) < 10:
        raise ValidationError("WebP must contain a valid VP8X extended header")
    animated = bool(extended[0] & 0x02)
    if not animated:
        raise ValidationError("WebP is static; the sound-sticker requires animated WebP")
    if not any(tag == b"ANIM" for tag, _ in chunks):
        raise ValidationError("animated WebP is missing its ANIM chunk")
    frame_chunks = [payload for tag, payload in chunks if tag == b"ANMF"]
    if not frame_chunks:
        raise ValidationError("animated WebP contains no ANMF frame")
    if any(len(frame) < 16 for frame in frame_chunks):
        raise ValidationError("animated WebP contains a truncated ANMF frame header")
    duration_ms = sum(int.from_bytes(frame[12:15], "little") for frame in frame_chunks)
    if duration_ms <= 0 or duration_ms > (MAX_AUDIO_SECONDS + 0.1) * 1000:
        raise ValidationError(f"invalid animated WebP duration: {duration_ms} ms")

    width = int.from_bytes(extended[4:7], "little") + 1
    height = int.from_bytes(extended[7:10], "little") + 1
    if not (1 <= width <= 1024 and 1 <= height <= 1024):
        raise ValidationError(f"invalid sticker dimensions: {width}x{height}")
    return {
        "animated": animated,
        "width": width,
        "height": height,
        "frames": len(frame_chunks),
        "duration_seconds": round(duration_ms / 1000, 3),
    }


def inspect_ogg_opus(data: bytes) -> dict[str, int | float | bool]:
    if len(data) < 27 or data[:4] != b"OggS":
        raise ValidationError("audio is not an Ogg bitstream")
    packets: list[bytes] = []
    packet = bytearray()
    offset = 0
    serial: int | None = None
    expected_sequence = 0
    final_granule = 0
    saw_bos = False
    saw_eos = False

    while offset < len(data):
        if offset + 27 > len(data) or data[offset:offset + 4] != b"OggS":
            raise ValidationError("truncated or invalid Ogg page header")
        if data[offset + 4] != 0:
            raise ValidationError("unsupported Ogg bitstream version")
        flags = data[offset + 5]
        granule = struct.unpack_from("<Q", data, offset + 6)[0]
        page_serial, sequence, stored_crc = struct.unpack_from("<III", data, offset + 14)
        segment_count = data[offset + 26]
        table_start = offset + 27
        table_end = table_start + segment_count
        if table_end > len(data):
            raise ValidationError("truncated Ogg segment table")
        lacing = data[table_start:table_end]
        body_size = sum(lacing)
        page_end = table_end + body_size
        if page_end > len(data):
            raise ValidationError("truncated Ogg page body")

        page = bytearray(data[offset:page_end])
        page[22:26] = b"\x00\x00\x00\x00"
        if _ogg_crc(page) != stored_crc:
            raise ValidationError(f"Ogg CRC mismatch on page {sequence}")
        if serial is None:
            serial = page_serial
            saw_bos = bool(flags & 0x02)
            if not saw_bos:
                raise ValidationError("first Ogg page is missing the BOS flag")
        elif page_serial != serial:
            raise ValidationError("multiple Ogg logical streams are not supported")
        if sequence != expected_sequence:
            raise ValidationError(f"Ogg page sequence gap: expected {expected_sequence}, got {sequence}")
        expected_sequence += 1
        if bool(flags & 0x01) != bool(packet):
            raise ValidationError("Ogg packet continuation flag is inconsistent")

        cursor = table_end
        for segment_size in lacing:
            packet.extend(data[cursor:cursor + segment_size])
            cursor += segment_size
            if segment_size < 255:
                packets.append(bytes(packet))
                packet.clear()

        if granule != 0xFFFFFFFFFFFFFFFF:
            final_granule = granule
        if flags & 0x04:
            saw_eos = True
            if page_end != len(data):
                raise ValidationError("data follows the Ogg EOS page")
        offset = page_end

    if packet:
        raise ValidationError("Ogg stream ends in an incomplete packet")
    if not saw_eos:
        raise ValidationError("Ogg stream is missing its EOS page")
    if len(packets) < 3:
        raise ValidationError("Ogg stream must contain OpusHead, OpusTags and audio packets")
    if not packets[0].startswith(b"OpusHead") or len(packets[0]) < 19:
        raise ValidationError("Ogg stream does not start with a valid OpusHead packet")
    if not packets[1].startswith(b"OpusTags") or len(packets[1]) < 16:
        raise ValidationError("Ogg stream is missing its OpusTags packet")

    head = packets[0]
    version = head[8]
    channels = head[9]
    pre_skip = struct.unpack_from("<H", head, 10)[0]
    sample_rate = struct.unpack_from("<I", head, 12)[0]
    mapping_family = head[18]
    if version > 15:
        raise ValidationError(f"unsupported OpusHead version: {version}")
    if channels != 1:
        raise ValidationError(f"Opus audio must be mono; found {channels} channels")
    if sample_rate != OPUS_RATE:
        raise ValidationError(f"Opus input sample rate must be 48000 Hz; found {sample_rate}")
    if mapping_family != 0:
        raise ValidationError(f"mono Opus must use mapping family 0; found {mapping_family}")
    if final_granule <= pre_skip:
        raise ValidationError("Ogg Opus stream has no playable audio samples")

    duration = (final_granule - pre_skip) / OPUS_RATE
    if duration > MAX_AUDIO_SECONDS + 0.1:
        raise ValidationError(f"audio duration exceeds {MAX_AUDIO_SECONDS:.0f} seconds: {duration:.3f}s")
    return {
        "codec": "opus",
        "sample_rate": sample_rate,
        "channels": channels,
        "duration_seconds": round(duration, 3),
        "packet_count": len(packets),
        "ogg_pages": expected_sequence,
        "crc_valid": True,
        "eos": saw_eos,
    }


def decode_with_ffmpeg(audio_path: Path, required: bool) -> dict[str, bool | str]:
    ffmpeg = shutil.which("ffmpeg")
    ffprobe = shutil.which("ffprobe")
    if not ffmpeg or not ffprobe:
        if required:
            raise ValidationError("ffmpeg and ffprobe are required; install the ffmpeg package")
        return {"decoded": False, "note": "FFmpeg not installed; container structure was checked, audio decoding was not"}

    probe = subprocess.run(
        [
            ffprobe, "-v", "error", "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,sample_rate,channels",
            "-of", "json", str(audio_path),
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if probe.returncode:
        raise ValidationError("ffprobe rejected the Ogg/Opus file: " + probe.stderr.strip())
    try:
        streams = json.loads(probe.stdout).get("streams", [])
        stream = streams[0]
    except (ValueError, IndexError, KeyError, TypeError):
        raise ValidationError("ffprobe found no audio stream") from None
    if stream.get("codec_name") != "opus":
        raise ValidationError(f"FFmpeg detected {stream.get('codec_name')!r}, not Opus")
    if stream.get("sample_rate") != str(OPUS_RATE) or stream.get("channels") != 1:
        raise ValidationError("FFmpeg did not detect mono 48 kHz Opus")

    decoded = subprocess.run(
        [ffmpeg, "-v", "error", "-i", str(audio_path), "-f", "null", "-"],
        capture_output=True,
        text=True,
        check=False,
    )
    if decoded.returncode:
        raise ValidationError("FFmpeg could not decode the complete audio: " + decoded.stderr.strip())
    return {"decoded": True, "decoder": "FFmpeg/libopus"}


def validate_pair(webp_path: Path, audio_path: Path, require_decode: bool = False) -> dict:
    for path, label in ((webp_path, "WebP"), (audio_path, "audio")):
        if not path.is_file():
            raise ValidationError(f"{label} file does not exist: {path}")
        if path.stat().st_size <= 0 or path.stat().st_size > MAX_MEDIA_BYTES:
            raise ValidationError(f"{label} must be between 1 byte and {MAX_MEDIA_BYTES} bytes")

    webp_info = inspect_webp(webp_path.read_bytes())
    audio_info = inspect_ogg_opus(audio_path.read_bytes())
    duration_delta = abs(webp_info["duration_seconds"] - audio_info["duration_seconds"])
    duration_tolerance = max(1.0, audio_info["duration_seconds"] * 0.2)
    if duration_delta > duration_tolerance:
        raise ValidationError(
            "animated WebP and Opus durations differ too much: "
            f"{webp_info['duration_seconds']:.3f}s vs {audio_info['duration_seconds']:.3f}s"
        )
    decode_info = decode_with_ffmpeg(audio_path, require_decode)
    return {
        "valid": True,
        "webp": {"bytes": webp_path.stat().st_size, **webp_info},
        "audio": {"bytes": audio_path.stat().st_size, **audio_info, **decode_info},
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check animated WebP + mono 48 kHz Ogg/Opus files before WhatsApp sound-sticker testing."
    )
    parser.add_argument("webp", type=Path, help="animated WebP exported by the app")
    parser.add_argument("audio", type=Path, help="Ogg/Opus audio exported by the app")
    parser.add_argument(
        "--require-decode",
        action="store_true",
        help="fail unless FFmpeg/libopus fully decodes the audio",
    )
    args = parser.parse_args()
    try:
        result = validate_pair(args.webp, args.audio, args.require_decode)
    except (OSError, ValidationError) as error:
        print(json.dumps({"valid": False, "error": str(error)}, indent=2), file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
