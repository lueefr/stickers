import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:stickers/src/constants.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/video/common.dart';

class AnimatedWebPCropService {
  static const _methodChannel = MethodChannel('de.loicezt.stickers/methods');

  Future<Uint8List> transform({
    required String inputFile,
    required double rotationDegrees,
    Rect? cropRect,
    bool stretchToSquare = false,
  }) async {
    await ensureMediaCacheDir();
    const qualities = [70.0, 55.0, 40.0, 25.0];

    for (var attempt = 0; attempt < qualities.length; attempt++) {
      final outputFile =
          '$mediaCacheDir/animated_crop_${DateTime.now().microsecondsSinceEpoch}_$attempt.webp';
      await _methodChannel.invokeMethod<int>('transformAnimatedWebP', {
        'inputFile': inputFile,
        'outputFile': outputFile,
        'hasCropRect': cropRect != null,
        'cropLeft': cropRect?.left ?? 0.0,
        'cropTop': cropRect?.top ?? 0.0,
        'cropRight': cropRect?.right ?? 0.0,
        'cropBottom': cropRect?.bottom ?? 0.0,
        'rotationDegrees': rotationDegrees,
        'stretchToSquare': stretchToSquare,
        'quality': qualities[attempt],
      });

      final output = File(outputFile);
      if (!await output.exists()) {
        throw StateError('Animated WebP transformation produced no file');
      }
      final data = await output.readAsBytes();
      if (data.lengthInBytes <= maxAnimatedStickerBytes) return data;
      await output.delete();
    }

    throw StateError('The edited animated sticker still exceeds 500 KiB');
  }
}
