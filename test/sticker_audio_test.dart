import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stickers/src/video/sticker_audio.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('de.loicezt.stickers/audio');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('validates a supported sound and returns its duration', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'validate');
      expect((call.arguments as Map)['path'], '/tmp/voice.opus');
      return 4200;
    });

    final duration = await StickerAudioService.validate('/tmp/voice.opus');
    expect(duration, const Duration(milliseconds: 4200));
  });

  test('imports audio and video sources using the ten-second sticker window', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'extractVideoSound') return '/tmp/imported.m4a';
      if (call.method == 'validate') return 9900;
      return null;
    });

    final output = await StickerAudioService.importAudioFile(
      inputPath: '/tmp/source.mp3',
      outputPath: '/tmp/imported.m4a',
    );

    expect(output, '/tmp/imported.m4a');
    expect(calls.map((call) => call.method), ['extractVideoSound', 'validate']);
    final arguments = calls.first.arguments as Map;
    expect(arguments['inputPath'], '/tmp/source.mp3');
    expect(arguments['outputPath'], '/tmp/imported.m4a');
    expect(arguments['startTimeUs'], 0);
    expect(arguments['endTimeUs'], 10000000);
  });

  test('muxes preview video and sound through one native media timeline', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'mergeVideoAndSound') return '/tmp/preview_with_sound.mp4';
      return null;
    });

    final output = await StickerAudioService.mergeVideoAndSound(
      videoPath: '/tmp/sticker_video.mp4',
      soundPath: '/tmp/sticker_sound.m4a',
      outputPath: '/tmp/preview_with_sound.mp4',
    );

    expect(output, '/tmp/preview_with_sound.mp4');
    expect(calls, hasLength(1));
    expect(calls.single.method, 'mergeVideoAndSound');
    expect(calls.single.arguments, {
      'videoPath': '/tmp/sticker_video.mp4',
      'soundPath': '/tmp/sticker_sound.m4a',
      'outputPath': '/tmp/preview_with_sound.mp4',
    });
  });

  test('video sound extraction uses the same selected trim window', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'extractVideoSound') return '/tmp/trimmed.m4a';
      if (call.method == 'validate') return 3800;
      return null;
    });

    final output = await StickerAudioService.extractVideoSound(
      inputPath: '/tmp/source.mp4',
      outputPath: '/tmp/trimmed.m4a',
      start: const Duration(seconds: 3),
      end: const Duration(seconds: 7),
    );

    expect(output, '/tmp/trimmed.m4a');
    expect(calls.map((call) => call.method), ['extractVideoSound', 'validate']);
    final arguments = calls.first.arguments as Map;
    expect(arguments['startTimeUs'], 3000000);
    expect(arguments['endTimeUs'], 7000000);
  });
}
