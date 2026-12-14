import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/constants.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/dialogs/error_dialog.dart';
import 'package:stickers/src/pages/crop_page.dart';
import 'package:stickers/src/pages/default_page.dart';
import 'package:stickers/src/video/common.dart';
import 'package:stickers/src/video/crop_scale.dart';
import 'package:stickers/src/video/sticker_audio.dart';
import 'package:stickers/src/widgets/animated_fit_selector.dart';
import 'package:video_player/video_player.dart';

class VideoCropPage extends StatefulWidget {
  final StickerPack pack;
  final int index;
  final String imagePath;

  const VideoCropPage({
    required this.pack,
    required this.index,
    required this.imagePath,
    super.key,
  });

  static const routeName = "/crop_video";

  @override
  State<VideoCropPage> createState() => _VideoCropPageState();
}

class _VideoCropPageState extends State<VideoCropPage> {
  late final VideoPlayerController _controller;
  final ValueNotifier<double> _buttonOpacity = ValueNotifier<double>(1);
  final ValueNotifier<RangeValues> _rangeNotifier = ValueNotifier<RangeValues>(RangeValues(0, 1));
  final ValueNotifier<bool> _editingNotifier = ValueNotifier<bool>(false);

  bool _ready = false;
  bool _exporting = false;
  bool _includeVideoSound = defaultTargetPlatform == TargetPlatform.android;
  int _rotationDegrees = 0;
  AnimatedFit _fitMode = AnimatedFit.fill;
  RangeValues _range = RangeValues(0, 1);
  Duration _seekTarget = Duration.zero;
  bool _editing = false;
  bool _previewShouldPlay = false;
  bool _loopSeekPending = false;
  Future<void>? _seekOperation;
  final CropAndScaleService service = CropAndScaleService();

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(
      File(widget.imagePath),
      // Texture composition avoids the extra platform-view layer while the
      // trim controls are being dragged. It also matches the editor preview.
      viewType: VideoViewType.textureView,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _controller.setVolume(0);
    _controller.addListener(_videoListener);
    _initializeVideo();
  }

  Future<void> _initializeVideo() async {
    try {
      await _controller.initialize();
      if (!mounted) return;
      // A sticker that lasts longer than WhatsApp's limit makes the pack it
      // belongs to impossible to add, so the trimmer starts on a window that
      // can still become a sticker.
      final range = RangeValues(0, initialTrimEndFraction(_controller.value.duration));
      await _controller.setVolume(_includeVideoSound ? 1 : 0);
      setState(() {
        _ready = true;
        _range = range;
      });
      _rangeNotifier.value = range;
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => ErrorDialog(
          title: AppLocalizations.of(context)!.couldntLoadVideo,
          message: e.toString(),
        ),
      );
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    }
  }

  void _videoListener() {
    if (_editing || !_ready || !_previewShouldPlay || _loopSeekPending) return;
    // The same player carries both tracks, so seeking the selected video
    // window also restarts its audio at the same timestamp.
    if (_controller.value.position >= _controller.value.duration * _range.end) {
      _loopSeekPending = true;
      unawaited(_loopSelectedWindow());
    }
  }

  Future<void> _loopSelectedWindow() async {
    try {
      await _controller.pause();
      await _requestSeek(_controller.value.duration * _range.start);
      if (mounted && _previewShouldPlay && !_editing) {
        await _controller.play();
      }
    } on Exception catch (error) {
      debugPrint("Could not loop selected video preview: $error");
      _previewShouldPlay = false;
    } finally {
      _loopSeekPending = false;
    }
  }

  void _pausePreview() {
    _previewShouldPlay = false;
    unawaited(_controller.pause());
  }

  @override
  void dispose() {
    // Dispose the controllers before super.dispose() so pending video
    // callbacks can no longer hit setState() on a disposed State.
    _previewShouldPlay = false;
    _controller.removeListener(_videoListener);
    _controller.dispose();
    _buttonOpacity.dispose();
    _rangeNotifier.dispose();
    _editingNotifier.dispose();
    service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultActivity(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.trimVideo),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Container(
                // The clip and empty BoxDecoration is intentional, sometimes the done button doesn't appear otherwise
                // See: https://github.com/lolocomotive/stickers/issues/1
                clipBehavior: Clip.antiAlias,
                decoration: const BoxDecoration(),
                child: Stack(
                  children: [
                    Center(
                      child: _ready
                          ? Padding(
                              padding: const EdgeInsets.all(16),
                              child: AspectRatio(
                                aspectRatio: 1,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                    border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: FittedBox(
                                      fit: switch (_fitMode) {
                                        AnimatedFit.fill => BoxFit.cover,
                                        AnimatedFit.fit => BoxFit.contain,
                                        AnimatedFit.stretch => BoxFit.fill,
                                      },
                                      clipBehavior: Clip.hardEdge,
                                      child: RotatedBox(
                                        quarterTurns: ((_rotationDegrees ~/ 90) % 4 + 4) % 4,
                                        child: SizedBox(
                                          width: _controller.value.size.width,
                                          height: _controller.value.size.height,
                                          child: VideoPlayer(_controller),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            )
                          : const CircularProgressIndicator(),
                    ),
                    if (_ready)
                      Center(
                        child: ValueListenableBuilder<VideoPlayerValue>(
                          valueListenable: _controller,
                          builder: (context, value, _) {
                            final button = value.isPlaying
                                ? IconButton(
                                    onPressed: _pausePreview,
                                    icon: const Icon(
                                      Icons.pause,
                                      color: Colors.white,
                                      shadows: [Shadow(color: Colors.black, blurRadius: 32)],
                                    ),
                                    iconSize: 100,
                                  )
                                : IconButton(
                                    onPressed: _play,
                                    icon: const Icon(
                                      Icons.play_arrow,
                                      color: Colors.white,
                                      shadows: [Shadow(color: Colors.black, blurRadius: 32)],
                                    ),
                                    iconSize: 100,
                                  );
                            return ValueListenableBuilder<double>(
                              valueListenable: _buttonOpacity,
                              builder: (context, opacity, _) => value.isPlaying
                                  ? AnimatedOpacity(
                                      opacity: opacity,
                                      duration: const Duration(milliseconds: 300),
                                      child: button,
                                    )
                                  : button,
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: "Rotate left",
                        onPressed: () => setState(() {
                          _rotationDegrees = (_rotationDegrees - 90) % 360;
                        }),
                        icon: const Icon(Icons.rotate_left),
                      ),
                      IconButton(
                        tooltip: "Rotate right",
                        onPressed: () => setState(() {
                          _rotationDegrees = (_rotationDegrees + 90) % 360;
                        }),
                        icon: const Icon(Icons.rotate_right),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: AnimatedFitSelector(
                    fitMode: _fitMode,
                    onChanged: (value) => setState(() => _fitMode = value),
                  ),
                ),
                if (defaultTargetPlatform == TargetPlatform.android)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          "Áudio da figurinha",
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment<bool>(
                              value: false,
                              icon: Icon(Icons.volume_off),
                              label: Text("Vídeo sem som"),
                            ),
                            ButtonSegment<bool>(
                              value: true,
                              icon: Icon(Icons.volume_up),
                              label: Text("Vídeo com som"),
                            ),
                          ],
                          selected: {_includeVideoSound},
                          onSelectionChanged: _exporting
                              ? null
                              : (selection) {
                                  final includeSound = selection.first;
                                  setState(() => _includeVideoSound = includeSound);
                                  unawaited(_controller.setVolume(includeSound ? 1 : 0));
                                },
                        ),
                      ],
                    ),
                  ),
                Stack(
                  children: [
                    // Range changes are isolated from the video preview. The
                    // old implementation rebuilt the platform view for every
                    // pointer event, which made trimming visibly stutter.
                    ValueListenableBuilder<RangeValues>(
                      valueListenable: _rangeNotifier,
                      builder: (context, range, _) => RangeSlider(
                        values: range,
                        labels: RangeLabels(
                          _formatTime(_controller.value.duration * range.start),
                          _formatTime(_controller.value.duration * range.end),
                        ),
                        onChangeStart: (_) {
                          _previewShouldPlay = false;
                          _controller.pause();
                          _editing = true;
                          _editingNotifier.value = true;
                        },
                        onChanged: _onRangeChanged,
                        onChangeEnd: (_) => _finishRangeEdit(),
                      ),
                    ),
                    ValueListenableBuilder<VideoPlayerValue>(
                      valueListenable: _controller,
                      builder: (context, value, _) => ValueListenableBuilder<bool>(
                        valueListenable: _editingNotifier,
                        builder: (context, editing, _) {
                          if (editing || !_ready) return const SizedBox.shrink();
                          final durationMs = value.duration.inMilliseconds;
                          if (durationMs <= 0) return const SizedBox.shrink();
                          final progress =
                              (value.position.inMilliseconds / durationMs).clamp(0.0, 1.0);
                          return IgnorePointer(
                            child: Slider(
                              thumbColor: Theme.of(context).colorScheme.onSurface,
                              activeColor: Colors.transparent,
                              inactiveColor: Colors.transparent,
                              value: progress,
                              onChanged: (_) {},
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
                if (_ready)
                  ValueListenableBuilder<RangeValues>(
                    valueListenable: _rangeNotifier,
                    builder: (context, range, _) => Text(
                      '${_formatTime(_controller.value.duration * range.start)} – '
                      '${_formatTime(_controller.value.duration * range.end)} '
                      '(${_formatTime(_controller.value.duration * (range.end - range.start))})',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                if (_ready && _controller.value.duration.inMilliseconds > maxAnimatedStickerDurationMs)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(
                      AppLocalizations.of(context)!
                          .animatedStickerDurationLimit(maxAnimatedStickerDurationMs ~/ 1000),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 16),
                  child: FilledButton(
                    clipBehavior: Clip.antiAlias,
                    style: ButtonStyle(
                      padding: WidgetStateProperty.all(EdgeInsets.zero),
                    ),
                    onPressed: _exporting ? null : doCrop,
                    child: Column(
                      children: [
                        const SizedBox(height: 8),
                        Text(AppLocalizations.of(context)!.done),
                        const SizedBox(height: 8),
                        if (_exporting)
                          StreamBuilder<Progress>(
                            stream: service.progressStream,
                            builder: (context, asyncSnapshot) => LinearProgressIndicator(
                              value: asyncSnapshot.data?.progress,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _onRangeChanged(RangeValues values) {
    // WhatsApp refuses an animated sticker longer than ten seconds, so the
    // window can never be longer than that: the dragged handle stops at the
    // limit instead of producing a sticker that cannot be used.
    final clamped = clampAnimatedTrimWindow(
      start: values.start,
      end: values.end,
      videoDuration: _controller.value.duration,
      movedEnd: values.end != _range.end,
    );
    final range = RangeValues(clamped.start, clamped.end);
    final Duration seekTarget;
    if (_range.start != range.start) {
      seekTarget = _controller.value.duration * range.start;
    } else if (_range.end != range.end) {
      seekTarget = _controller.value.duration * range.end;
    } else {
      return;
    }
    unawaited(_requestSeek(seekTarget));
    _range = range;
    _rangeNotifier.value = range;
  }

  void _finishRangeEdit() {
    // Rewind to the selected beginning instead of seeking before the selection
    // when its ending is shorter than a second.
    final seek = _requestSeek(_controller.value.duration * _range.start);
    _editing = false;
    _editingNotifier.value = false;
    unawaited(seek.then((_) {
      if (mounted) _play();
    }));
  }

  String _formatTime(Duration value) {
    final totalSeconds = value.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Future<void> _requestSeek(Duration time) {
    _seekTarget = time;
    final active = _seekOperation;
    if (active != null) return active;

    final operation = _seekLatestTarget();
    late final Future<void> tracked;
    tracked = operation.whenComplete(() {
      if (identical(_seekOperation, tracked)) _seekOperation = null;
    });
    _seekOperation = tracked;
    return tracked;
  }

  Future<void> _seekLatestTarget() async {
    try {
      while (true) {
        final target = _seekTarget;
        await _controller.seekTo(target);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_seekTarget == target) return;
      }
    } on Exception catch (error) {
      debugPrint("Could not seek video preview: $error");
    }
  }

  void _play() {
    _previewShouldPlay = true;
    unawaited(_controller.play());
    _buttonOpacity.value = 1;
    Future<void>.delayed(const Duration(seconds: 1)).then((_) {
      if (!mounted) return;
      _buttonOpacity.value = 0;
    });
  }

  Future<void> doCrop() async {
    if (!_ready || _exporting) return;
    setState(() => _exporting = true);
    try {
      _controller.pause();
      // The cache directory can be wiped by the OS at any time without the app
      // restarting, so make sure it is there before writing into it.
      await ensureMediaCacheDir();
      final output = "$mediaCacheDir/import_${DateTime.now().millisecondsSinceEpoch}.mp4";
      // Safety net for a window that was restored from the slider state: a
      // sticker longer than WhatsApp's limit would be refused with the whole
      // pack, so only the allowed part is transcoded.
      final videoDuration = _controller.value.duration;
      final start = videoDuration * _range.start;
      final end = start + clampAnimatedDuration(videoDuration * _range.end - start);
      // Attach before starting the native job: fast failures otherwise race
      // with the broadcast stream and leave the editor waiting forever.
      final completion = Completer<Progress>();
      final subscription = service.progressStream.listen((update) {
        if ((update.status == Status.success || update.status == Status.failed ||
                update.status == Status.cancelled) &&
            !completion.isCompleted) {
          completion.complete(update);
        }
      });
      try {
        await service.start(
          inputFile: widget.imagePath,
          outputFile: output,
          start: start,
          end: end,
          rotationDegrees: _rotationDegrees,
          cropToSquare: _fitMode == AnimatedFit.fill,
          stretchToSquare: _fitMode == AnimatedFit.stretch,
        );
        final result = await completion.future.timeout(const Duration(minutes: 3));
        if (result.status != Status.success) {
          throw StateError('Video transcoding ended with ${result.status.name}');
        }
        if (!await File(output).exists() || await File(output).length() == 0) {
          throw StateError('Video transcoding produced no output');
        }
      } finally {
        await subscription.cancel();
      }
      String? soundPath;
      if (_includeVideoSound) {
        try {
          soundPath = await StickerAudioService.extractVideoSound(
            inputPath: widget.imagePath,
            outputPath: "$mediaCacheDir/sound_${DateTime.now().millisecondsSinceEpoch}.m4a",
            start: start,
            end: end,
          );
          if (soundPath == null && mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => ErrorDialog(
                title: "Nenhuma faixa de áudio encontrada",
                message:
                    "O vídeo selecionado não possui uma faixa de áudio compatível. A figurinha animada será criada sem som. Você ainda poderá anexar um arquivo de áudio ou outro vídeo no editor.",
              ),
            );
          }
        } on Exception catch (error) {
          // Audio conversion must never prevent the visual sticker from being created.
          debugPrint("Could not extract sticker sound: $error");
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => ErrorDialog(
                title: "Não foi possível extrair o áudio do vídeo",
                message:
                    "A figurinha animada será criada sem som. Você ainda poderá anexar um arquivo de áudio ou outro vídeo no editor.\n\n$error",
              ),
            );
          }
        }
      }
      String? previewVideoPath;
      if (soundPath != null) {
        try {
          previewVideoPath = await StickerAudioService.mergeVideoAndSound(
            videoPath: output,
            soundPath: soundPath,
            outputPath: "$mediaCacheDir/preview_${DateTime.now().millisecondsSinceEpoch}.mp4",
          );
        } on Exception catch (error) {
          debugPrint("Could not prepare synchronized sticker preview: $error");
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => ErrorDialog(
                title: "Não foi possível sincronizar a prévia",
                message:
                    "O áudio foi extraído e será anexado à figurinha, mas a prévia combinada não pôde ser preparada.\n\n$error",
              ),
            );
          }
        }
      }
      if (!mounted) return;
      Navigator.of(context).pushNamed(
        "/edit",
        arguments: EditArguments(
          pack: widget.pack,
          index: widget.index,
          mediaPath: output,
          type: MediaType.video,
          soundPath: soundPath,
          replaceSound: true,
          previewVideoPath: previewVideoPath,
        ),
      );
    } on Exception catch (e) {
      debugPrint('Could not trim video: $e');
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => ErrorDialog(
            title: AppLocalizations.of(context)!.trimFailed,
            message: '${AppLocalizations.of(context)!.trimFailedMsg}\n\n$e',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }
}
