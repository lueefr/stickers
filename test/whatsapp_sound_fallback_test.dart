import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stickers/src/data/sticker.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/util.dart';

void main() {
  group('shouldOfferWhatsappSoundlessRetry', () {
    final error = PlatformException(
      code: 'error',
      message: 'handleStickerPackPreviewResult/failed',
    );

    test('offers a soundless retry when a sound-enabled pack is rejected', () {
      final pack = StickerPack(
        'test',
        'test',
        'test',
        [Sticker('/tmp/sticker.webp', ['😀'], soundSource: '/tmp/sound.m4a')],
        '1',
        true,
      );

      expect(shouldOfferWhatsappSoundlessRetry(error, pack), isTrue);
    });

    test('does not offer a soundless retry when the pack has no sounds', () {
      final pack = StickerPack(
        'test',
        'test',
        'test',
        [Sticker('/tmp/sticker.webp', ['😀'])],
        '1',
        true,
      );

      expect(shouldOfferWhatsappSoundlessRetry(error, pack), isFalse);
    });

    test('does not offer a soundless retry for unrelated WhatsApp errors', () {
      final pack = StickerPack(
        'test',
        'test',
        'test',
        [Sticker('/tmp/sticker.webp', ['😀'], soundSource: '/tmp/sound.m4a')],
        '1',
        true,
      );

      expect(
        shouldOfferWhatsappSoundlessRetry(
          PlatformException(code: 'error', message: 'already_added'),
          pack,
        ),
        isFalse,
      );
    });

    test('matches the validation error without depending on letter case', () {
      final pack = StickerPack(
        'test',
        'test',
        'test',
        [Sticker('/tmp/sticker.webp', ['😀'], soundSource: '/tmp/sound.m4a')],
        '1',
        true,
      );

      expect(
        shouldOfferWhatsappSoundlessRetry(
          PlatformException(code: 'error', message: 'HANDLESTICKERPACKPREVIEWRESULT/FAILED'),
          pack,
        ),
        isTrue,
      );
    });
  });
}
