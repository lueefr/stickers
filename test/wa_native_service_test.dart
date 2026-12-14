import 'package:flutter_test/flutter_test.dart';
import 'package:stickers/src/whatsapp/wa_native_service.dart';

void main() {
  group('WaNativeStatus', () {
    test('parses an authenticated linked session', () {
      final status = WaNativeStatus.fromMap({
        'state': 'connected',
        'loggedIn': true,
        'connected': true,
        'jid': '5511999999999@s.whatsapp.net',
        'phone': '5511999999999',
      });

      expect(status.state, 'connected');
      expect(status.loggedIn, isTrue);
      expect(status.connected, isTrue);
      expect(status.phone, '5511999999999');
    });

    test('uses safe defaults for a new unlinked session', () {
      final status = WaNativeStatus.fromMap(const {});

      expect(status.state, 'disconnected');
      expect(status.loggedIn, isFalse);
      expect(status.connected, isFalse);
      expect(status.pairingCode, isNull);
      expect(status.lastError, isNull);
    });
  });
}
