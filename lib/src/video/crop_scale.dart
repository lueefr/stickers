import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'common.dart';


class CropAndScaleService {
  static const _methodChannel = MethodChannel('de.loicezt.stickers/methods');
  static const _eventChannel = EventChannel('de.loicezt.stickers/progress_trim');

  // A stream controller to expose a single, unified progress stream
  final _progressController = StreamController<Progress>.broadcast();
  late final StreamSubscription<dynamic> _nativeSubscription;
  Stream<Progress> get progressStream => _progressController.stream;

  CropAndScaleService() {
    // Listen to the native event channel as soon as the service is created
    _nativeSubscription = _eventChannel.receiveBroadcastStream().listen(_onProgress, onError: _onError);
  }

  void _onProgress(dynamic data) {
    if (data is Map) {
      final status = Status.fromName(data['status'] as String?);

      final progress = Progress(
        status: status,
        progress: (data['progress'] as num?)?.toDouble() ?? 0.0,
        currentFrame: data['currentFrame'] as int? ?? 0,
        totalFrames: data['totalFrames'] as int? ?? 0,
      );
      if (!_progressController.isClosed) _progressController.add(progress);
    }
  }

  void _onError(Object error) {
    debugPrint("Error on EventChannel: $error");
    if (!_progressController.isClosed) _progressController.add(Progress(status: Status.failed));
  }

  Future<void> start({
    required String inputFile,
    required String outputFile,
    required Duration start,
    required Duration end,
    int rotationDegrees = 0,
    bool cropToSquare = true,
    bool stretchToSquare = false,
  }) async {
    await _methodChannel.invokeMethod<void>('startTrim', {
        'inputFile': inputFile,
        'outputFile': outputFile,
        'startTimeUs': start.inMicroseconds.toString(),
        'endTimeUs': end.inMicroseconds.toString(),
        'rotationDegrees': rotationDegrees.toString(),
        'cropToSquare': cropToSquare.toString(),
        'stretchToSquare': stretchToSquare.toString(),
      });
  }

  Future<void> cancel() async {
    try {
      await _methodChannel.invokeMethod('cancelTrim');
    } on PlatformException catch (e) {
      debugPrint("Failed to cancel transcoding: '${e.message}'.");
    }
  }

  void dispose() {
    _nativeSubscription.cancel();
    _progressController.close();
  }
}
