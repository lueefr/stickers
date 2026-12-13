import 'dart:io';

import 'package:flutter/services.dart';

/// Validates and previews audio files accepted by WhatsApp sticker sounds.
class StickerAudioService {
  static const MethodChannel _channel = MethodChannel('de.loicezt.stickers/audio');

  static Future<Duration> validate(String path) async {
    final milliseconds = await _channel.invokeMethod<int>('validate', {'path': path});
    if (milliseconds == null || milliseconds <= 0) {
      throw const FormatException('Não foi possível determinar a duração do áudio.');
    }
    return Duration(milliseconds: milliseconds);
  }

  /// Extracts the source video's audio into a trimmed AAC/M4A file.
  ///
  /// Returns null for silent videos or audio tracks that Android cannot remux
  /// without re-encoding.
  static Future<String?> extractVideoSound({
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
