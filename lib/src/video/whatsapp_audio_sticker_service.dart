import 'package:flutter/services.dart';

class WhatsAppAudioStickerService {
  WhatsAppAudioStickerService._();

  static final instance = WhatsAppAudioStickerService._();
  static const _channel = MethodChannel('de.loicezt.stickers/methods');

  Future<String> connect() async {
    return await _channel.invokeMethod<String>('whatsappConnect') ?? 'disconnected';
  }

  Future<String> pairPhone(String phone) async {
    final code = await _channel.invokeMethod<String>(
      'whatsappPairPhone',
      {'phone': phone},
    );
    if (code == null || code.isEmpty) {
      throw StateError('WhatsApp did not return a pairing code');
    }
    return code;
  }

  Future<String> status() async {
    return await _channel.invokeMethod<String>('whatsappStatus') ?? 'disconnected';
  }

  Future<int> encodeAudioOpus({
    required String inputFile,
    required String outputFile,
    int startTimeUs = 0,
    int endTimeUs = 0,
  }) async {
    final duration = await _channel.invokeMethod<int>(
      'encodeAudioOpus',
      {
        'inputFile': inputFile,
        'outputFile': outputFile,
        'startTimeUs': startTimeUs,
        'endTimeUs': endTimeUs,
      },
    );
    if (duration == null || duration < 1) {
      throw StateError('The audio encoder did not return a valid duration');
    }
    return duration;
  }

  Future<void> sendAudioSticker({
    required String recipient,
    required String webpPath,
    required String audioPath,
    required int durationSeconds,
    String emoji = '',
    int width = 512,
    int height = 512,
  }) async {
    await _channel.invokeMethod<void>(
      'whatsappSendAudioSticker',
      {
        'recipient': recipient,
        'webpPath': webpPath,
        'audioPath': audioPath,
        'durationSeconds': durationSeconds,
        'emoji': emoji,
        'width': width,
        'height': height,
      },
    );
  }

  Future<String> disconnect() async {
    return await _channel.invokeMethod<String>('whatsappDisconnect') ?? 'disconnected';
  }

  Future<String> logout() async {
    return await _channel.invokeMethod<String>('whatsappLogout') ?? 'disconnected';
  }
}
