import 'package:flutter/services.dart';

import 'exceptions.dart';

class WhatsappStickers {
  static const MethodChannel _channel = MethodChannel('whatsapp_stickers_plus');

  final List<Map<String, dynamic>> _stickers = [];

  final String identifier;
  final String name;
  final String publisher;
  final WhatsappStickerImage trayImageFileName;
  final bool animatedStickerPack;
  String? publisherWebsite;
  String? privacyPolicyWebsite;
  String? licenseAgreementWebsite;
  String imageDataVersion;

  WhatsappStickers({
    required this.identifier,
    required this.name,
    required this.publisher,
    required this.trayImageFileName,
    this.publisherWebsite,
    this.privacyPolicyWebsite,
    this.licenseAgreementWebsite,
    this.imageDataVersion = "1",
    this.animatedStickerPack = false,
  });

  /// Removes the pack with [identifier] from the packs exposed to WhatsApp.
  /// Returns whether it was there.
  static Future<bool> removeStickerPack(String identifier) async {
    return await _channel.invokeMethod<bool>('removeStickerPack', {'identifier': identifier}) ?? false;
  }

  /// Removes every pack whose identifier isn't in [identifiers] from the packs
  /// exposed to WhatsApp. Returns whether any pack was removed.
  static Future<bool> retainStickerPacks(Iterable<String> identifiers) async {
    return await _channel.invokeMethod<bool>('retainStickerPacks', {'identifiers': identifiers.toList()}) ?? false;
  }

  void addSticker(WhatsappStickerImage image, List<String> emojis, {WhatsappStickerSound? sound, String? accessibilityText}) {
    final sticker = <String, dynamic>{"path": image.path, "emojis": emojis};
    if (sound != null) sticker["sound"] = sound.path;
    if (accessibilityText != null && accessibilityText.isNotEmpty) {
      sticker["accessibilityText"] = accessibilityText;
    }
    _stickers.add(sticker);
  }

  Future<void> sendToWhatsApp() async {
    try {
      final payload = <String, dynamic>{};
      payload['identifier'] = identifier;
      payload['name'] = name;
      payload['publisher'] = publisher;
      payload['trayImageFileName'] = trayImageFileName.path;
      payload['publisherWebsite'] = publisherWebsite;
      payload['privacyPolicyWebsite'] = privacyPolicyWebsite;
      payload['licenseAgreementWebsite'] = licenseAgreementWebsite;
      payload['imageDataVersion'] = imageDataVersion;
      payload['stickers'] = _stickers;
      payload['animatedStickerPack'] = animatedStickerPack;
      await _channel.invokeMethod('sendToWhatsApp', payload);
    } on PlatformException catch (e) {
      switch (e.code.toUpperCase()) {
        case WhatsappStickersFileNotFoundException.code:
          throw WhatsappStickersFileNotFoundException(e.message);
        case WhatsappStickersNumOutsideAllowableRangeException.code:
          throw WhatsappStickersNumOutsideAllowableRangeException(e.message);
        case WhatsappStickersUnsupportedImageFormatException.code:
          throw WhatsappStickersUnsupportedImageFormatException(e.message);
        case WhatsappStickersImageTooBigException.code:
          throw WhatsappStickersImageTooBigException(e.message);
        case WhatsappStickersIncorrectImageSizeException.code:
          throw WhatsappStickersIncorrectImageSizeException(e.message);
        case WhatsappStickersAnimatedImagesNotSupportedException.code:
          throw WhatsappStickersAnimatedImagesNotSupportedException(e.message);
        case WhatsappStickersTooManyEmojisException.code:
          throw WhatsappStickersTooManyEmojisException(e.message);
        case WhatsappStickersEmptyStringException.code:
          throw WhatsappStickersEmptyStringException(e.message);
        case WhatsappStickersStringTooLongException.code:
          throw WhatsappStickersStringTooLongException(e.message);
        case WhatsappStickersAlreadyAddedException.code:
          throw WhatsappStickersAlreadyAddedException(e.message);
        case WhatsappStickersCancelledException.code:
          throw WhatsappStickersCancelledException(e.message);
        default:
          rethrow;
      }
    }
  }
}

class WhatsappStickerImage {
  final String path;

  WhatsappStickerImage._internal(this.path);

  factory WhatsappStickerImage.fromAsset(String asset) {
    return WhatsappStickerImage._internal('assets://$asset');
  }

  factory WhatsappStickerImage.fromFile(String file) {
    return WhatsappStickerImage._internal('file://$file');
  }
}


/// An optional sound file associated with a sticker.
class WhatsappStickerSound {
  final String path;

  WhatsappStickerSound._internal(this.path);

  factory WhatsappStickerSound.fromFile(String file) {
    return WhatsappStickerSound._internal('file://$file');
  }
}
