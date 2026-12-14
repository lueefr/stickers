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

  /// Extracts an audio track from a video or converts an audio file to AAC/M4A.
  ///
  /// The selected interval is preserved and capped at WhatsApp's 10-second
  /// sticker-sound limit. The native implementation decodes unsupported source
  /// codecs and re-encodes them as AAC instead of silently dropping the sound.
  static Future<String?> extractAudioSource({
    required String inputPath,
    required String outputPath,
    required Duration start,
    required Duration end,
  }) async {
    final output = await _channel.invokeMethod<String?>('extractVideoSound', {
      'inputPath': inputPath,
      'outputPath': outputPath,
      'startTimeUs': start.inMicroseconds,
      'endTimeUs': end.inMicroseconds,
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

  /// Imports an audio or video file, keeping at most its first ten seconds.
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
