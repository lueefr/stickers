import 'package:whatsapp_stickers_plus/whatsapp_stickers.dart';

class Sticker {
  String source;
  String? soundSource;
  String? accessibilityText;

  List<String> emojis;

  Sticker(this.source, this.emojis, {this.soundSource, this.accessibilityText});

  Map<String, dynamic> toJson() {
    return {
      "source": source,
      "emojis": emojis,
      "soundSource": soundSource,
      "accessibilityText": accessibilityText,
    };
  }

  factory Sticker.fromJson(Map<String, dynamic> json) {
    return Sticker(
      json["source"],
      (json["emojis"] as List<dynamic>).map<String>((e) => e as String).toList(),
      soundSource: json["soundSource"] as String?,
      accessibilityText: json["accessibilityText"] as String?,
    );
  }

  WhatsappStickerImage getWhatsappStickerImage() {
    return WhatsappStickerImage.fromFile(source);
  }
}
