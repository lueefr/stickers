import 'package:flutter/services.dart';

class WaNativeStatus {
  final String state;
  final bool loggedIn;
  final bool connected;
  final String? jid;
  final String? phone;
  final String? pairingCode;
  final String? lastError;

  const WaNativeStatus({
    this.state = 'disconnected',
    this.loggedIn = false,
    this.connected = false,
    this.jid,
    this.phone,
    this.pairingCode,
    this.lastError,
  });

  factory WaNativeStatus.fromMap(Map<dynamic, dynamic> map) {
    return WaNativeStatus(
      state: map['state'] as String? ?? 'disconnected',
      loggedIn: map['loggedIn'] as bool? ?? false,
      connected: map['connected'] as bool? ?? false,
      jid: map['jid'] as String?,
      phone: map['phone'] as String?,
      pairingCode: map['pairingCode'] as String?,
      lastError: map['lastError'] as String?,
    );
  }
}

class WaNativeService {
  static const MethodChannel _channel = MethodChannel('de.loicezt.stickers/methods');

  static PlatformException _error(Map<String, dynamic>? result, String fallback) {
    return PlatformException(
      code: 'WA_NATIVE_FAILED',
      message: result?['error'] as String? ?? fallback,
    );
  }

  static Future<WaNativeStatus> status() async {
    final result = await _channel.invokeMapMethod<String, dynamic>('waNativeStatus');
    return WaNativeStatus.fromMap(result ?? const <String, dynamic>{});
  }

  static Future<String> pairPhone(String phone) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'waNativePairPhone',
      <String, dynamic>{'phone': phone},
    );
    if (result == null || result['ok'] != true) {
      throw _error(result, 'Não foi possível gerar o código de vinculação.');
    }
    if (result['alreadyLoggedIn'] == true) return '';
    return result['code'] as String? ?? '';
  }

  static Future<void> sendSoundSticker({
    required String stickerPath,
    required String audioPath,
    required String packName,
    required String publisher,
    required List<String> emojis,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'waNativeSendSoundSticker',
      <String, dynamic>{
        'stickerPath': stickerPath,
        'audioPath': audioPath,
        'packName': packName,
        'publisher': publisher,
        'emojis': emojis,
        'targetPhone': '',
      },
    );
    if (result == null || result['ok'] != true) {
      throw _error(result, 'Não foi possível enviar a figurinha com áudio.');
    }
  }

  static Future<void> sendPlainSticker({
    required String stickerPath,
    required String packName,
    required String publisher,
    required List<String> emojis,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'waNativeSendPlainSticker',
      <String, dynamic>{
        'stickerPath': stickerPath,
        'packName': packName,
        'publisher': publisher,
        'emojis': emojis,
        'targetPhone': '',
      },
    );
    if (result == null || result['ok'] != true) {
      throw _error(result, 'Não foi possível enviar a figurinha.');
    }
  }

  static Future<void> logout() async {
    final result = await _channel.invokeMapMethod<String, dynamic>('waNativeLogout');
    if (result == null || result['ok'] != true) {
      throw _error(result, 'Não foi possível desvincular o WhatsApp.');
    }
  }

  static Future<bool> openWhatsApp() async {
    return await _channel.invokeMethod<bool>('openWhatsAppApp') ?? false;
  }
}
