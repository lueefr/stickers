import 'dart:io';

import 'package:flutter/services.dart';

/// Validates, converts and previews audio files accepted by WhatsApp sticker sounds.
class StickerAudioService {
  static const MethodChannel _channel = MethodChannel('de.loicezt.stickers/audio');

  static Future<Duration> validate(String path) async {
    final milliseconds = await _channel.invokeMethod<int>('validate', {'path': path});
    if (milliseconds == null || milliseconds <= 0) {
      throw const FormatException('Não foi possível determinar a duração do áudio.');
    }
    return Duration(milliseconds: milliseconds);
  }

  /// Extracts audio from a video or audio file and encodes it for official
  /// WhatsApp sticker packs. Ogg/Opus is preferred; validated AAC/M4A is the
  /// compatibility fallback when the device cannot encode Opus. The selected
  /// interval is capped at WhatsApp's 10-second sound limit.
  static Future<String?> extractAudioSource({
    required String inputPath,
    required String outputPath,
    required Duration start,
    required Duration end,
  }) async {
    final outputBasePath = outputPath.replaceFirst(RegExp(r'\.[^./]+$'), '');
    final output = await _channel.invokeMethod<String?>('encodeOfficialStickerSound', {
      'inputPath': inputPath,
      'outputBasePath': outputBasePath,
      'startMs': start.inMilliseconds,
      'endMs': end.inMilliseconds,
    });
    if (output == null) return null;
    await validate(output);
    return output;
  }

  /// Backward-compatible name used by the original video-to-sticker flow.
  static Future<String?> extractVideoSound({
    required String inputPath,
    required String outputPath,
    required Duration start,
    required Duration end,
  }) {
    return extractAudioSource(
      inputPath: inputPath,
      outputPath: outputPath,
      start: start,
      end: end,
    );
  }

  /// Imports audio or video and keeps at most the first ten seconds.
  static Future<String?> importAudioFile({
    required String inputPath,
    required String outputPath,
  }) {
    return extractAudioSource(
      inputPath: inputPath,
      outputPath: outputPath,
      start: Duration.zero,
      end: const Duration(seconds: 10),
    );
  }

  /// Creates a preview-only MP4 with the video and its sticker sound on one
  /// media timeline so a single VideoPlayer can keep both tracks synchronized.
  static Future<String> mergeVideoAndSound({
    required String videoPath,
    required String soundPath,
    required String outputPath,
  }) async {
    final output = await _channel.invokeMethod<String>('mergeVideoAndSound', {
      'videoPath': videoPath,
      'soundPath': soundPath,
      'outputPath': outputPath,
    });
    if (output == null || output.isEmpty) {
      throw const FormatException('Não foi possível preparar a prévia com áudio.');
    }
    return output;
  }

  static Future<void> play(String path) async {
    await _channel.invokeMethod<void>('play', {'path': path});
  }

  static Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  static Future<bool> exists(String? path) async {
    if (path == null) return false;
    return File(path).exists();
  }
}
