import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_editor/image_editor.dart' hide ImageSource;
import 'package:image_picker/image_picker.dart';
import 'package:matrix_gesture_detector/matrix_gesture_detector.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/checker_painter.dart';
import 'package:stickers/src/constants.dart';
import 'package:stickers/src/data/load_store.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/dialogs/confirm_leave_dialog.dart';
import 'package:stickers/src/dialogs/edit_text_dialog.dart';
import 'package:stickers/src/dialogs/error_dialog.dart';
import 'package:stickers/src/dialogs/eyedropper_dialog.dart';
import 'package:stickers/src/globals.dart';
import 'package:stickers/src/pages/crop_page.dart';
import 'package:stickers/src/pages/default_page.dart';
import 'package:stickers/src/video/common.dart';
import 'package:stickers/src/video/overlay_encode.dart';
import 'package:stickers/src/video/sticker_audio.dart';
import 'package:stickers/src/widgets/draw_layer.dart';
import 'package:stickers/src/widgets/image_layer.dart';
import 'package:stickers/src/widgets/text_layer.dart';
import 'package:vector_math/vector_math_64.dart' hide Colors;
import 'package:video_player/video_player.dart';

class EditPage extends StatefulWidget {
  /// Path of the temporary image to edit
  final String imagePath;
  final StickerPack pack;
  final int index;

  const EditPage(
    this.pack,
    this.index,
    this.imagePath,
    this.mediaType, {
    super.key,
    this.popCount = 2,
    this.soundPath,
    this.replaceSound = false,
    this.previewVideoPath,
  });

  static const routeName = "/edit";

  final MediaType mediaType;
  final int popCount;
  final String? soundPath;
  final bool replaceSound;
  final String? previewVideoPath;

  @override
  State<EditPage> createState() => _EditPageState();
}

class _EditPageState extends State<EditPage> {
  late final File _source;
  Size imageSize = const Size(0, 0);
  bool _drawing = false;
  Color _brushColor = Colors.white;
  double _brushSize = 15;
  Offset _brushPos = Offset(0, 0);

  final Curve _curve = Curves.ease;
  final List<UndoEntry> _undo = [];
  final double maxWidth = 200;
  final ValueNotifier<String?> _exportMessage = ValueNotifier<String?>(null);
  final ValueNotifier<double?> _exportProgress = ValueNotifier<double?>(null);
  // Built once: recreating this on every brush stroke would churn the image
  // cache and drop frames while drawing.
  Widget? _basePicture;

  /// The sticker is 512x512 as opposed to the canvas, which is why we need a scale factor
  double scaleFactor = 0;
  final List<EditorLayer> _layers = [];

  Object? _currentTransformLayer;

  @override
  void initState() {
    super.initState();
    _source = File(widget.imagePath);
    _soundChanged = widget.replaceSound || widget.soundPath != null;
    _soundPath = widget.replaceSound
        ? widget.soundPath
        : widget.soundPath ??
            (widget.index >= 0 && widget.index < widget.pack.stickers.length
                ? widget.pack.stickers[widget.index].soundSource
                : null);
    _previewSourceHasSound = widget.previewVideoPath != null;
    if (widget.mediaType == MediaType.video) {
      final controller = VideoPlayerController.file(
        File(widget.previewVideoPath ?? widget.imagePath),
        viewType: VideoViewType.textureView,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      _controller = controller;
      controller.setLooping(true);
      controller.setVolume(_previewSourceHasSound && _soundPath != null ? 1 : 0);
      _soundPlaying = _previewSourceHasSound && _soundPath != null;
      controller.initialize().then((_) async {
        if (!mounted) return;
        await controller.play();
        if (_soundPath != null && !_previewSourceHasSound) {
          try {
            await _replaceVideoPreview(_soundPath, playSound: true);
            _soundPlaying = true;
          } on Exception catch (error) {
            debugPrint("Could not prepare synchronized sticker sound preview: $error");
          }
        }
        if (mounted) setState(() {});
      });
    } else {
      // The editor canvas is at most 512 logical pixels. Decoding the source at
      // its camera resolution wastes memory and makes the first frame compete
      // with the gesture UI; export still uses the original file below.
      _basePicture = Image.file(
        _source,
        fit: BoxFit.fill,
        cacheWidth: 1024,
        cacheHeight: 1024,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
      );
    }
    //_sticker = _pack.stickers[widget.index];
  }

  final GlobalKey _rbKey = GlobalKey();
  final GlobalKey _overlayKey = GlobalKey();
  bool _exporting = false;
  String? _soundPath;
  bool _soundChanged = false;
  bool _soundPlaying = false;
  bool _previewSourceHasSound = false;
  VideoPlayerController? _controller;

  @override
  void dispose() {
    _controller?.dispose();
    _controller = null;
    unawaited(StickerAudioService.stop().catchError((_) {}));
    _exportMessage.dispose();
    _exportProgress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        bool shouldPop = await showDialog<bool>(
              context: context,
              builder: (builderContext) => ConfirmLeaveDialog(),
            ) ??
            false;
        if (shouldPop && context.mounted) Navigator.of(context).pop();
      },
      child: DefaultActivity(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          title: Text(AppLocalizations.of(context)!.editYourSticker),
        ),
        child: SafeArea(
          child: LayoutBuilder(builder: (context, constraints) {
            final isHorizontal = constraints.maxWidth > constraints.maxHeight;
            // Two rows hold all `colors.length` swatches; the widest row has
            // `columns` buttons, each of which adds 4px of padding.
            final int columns = (colors.length + 1) ~/ 2;
            final double buttonSize = isHorizontal
                ? (min(constraints.maxHeight - 48, 500 - 12) - 4 * columns) / columns
                : (min(constraints.maxWidth - 48, 500) - 4 * columns) / columns;

            final colorButtons = AnimatedCrossFade(
                sizeCurve: _curve,
                firstCurve: _curve,
                secondCurve: _curve,
                firstChild: Container(),
                secondChild: _BrushControls(
                  buttonSize: buttonSize,
                  columns: columns,
                  initialColor: _brushColor,
                  initialSize: _brushSize,
                  onColorChanged: (c) => _brushColor = c,
                  onSizeChanged: (s) => _brushSize = s,
                  onPickCustomColor: _pickCustomColor,
                ),
                crossFadeState: _drawing ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                duration: const Duration(milliseconds: 200));

            final drawButton = AnimatedCrossFade(
                firstChild: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () {
                        setState(() {
                          _drawing = true;
                        });
                      },
                      label: Text(AppLocalizations.of(context)!.draw),
                      icon: const Icon(Icons.draw),
                    ),
                  ],
                ),
                secondChild: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Theme(
                      data: ThemeData(
                        colorScheme:
                            ColorScheme.fromSeed(seedColor: Colors.green, brightness: Theme.of(context).brightness),
                      ),
                      child: FilledButton.icon(
                        onPressed: () {
                          setState(() {
                            _drawing = false;
                          });
                        },
                        label: Text(AppLocalizations.of(context)!.done),
                        icon: const Icon(Icons.check),
                      ),
                    ),
                  ],
                ),
                crossFadeState: _drawing ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                duration: const Duration(milliseconds: 200));

            var editButtons = Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        _drawing = false;
                        final text = EditorTextLayerData(
                          text: EditorText(
                            outlineWidth: 10,
                            outlineColor: Colors.transparent,
                            text: "",
                            transform: Matrix4.identity(),
                            fontSize: 40,
                            textColor: Colors.white,
                          ),
                        );
                        _layers.add(TextLayer(
                          text,
                          rbKey: _rbKey,
                          onDelete: (layer) {
                            _layers.remove(layer);
                            if (_currentTransformLayer == layer) _currentTransformLayer = null;
                            setState(() {});
                          },
                        ));

                        setState(() {});
                      },
                      label: Text(AppLocalizations.of(context)!.addText),
                      icon: const Icon(Icons.format_size),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _addImageLayer,
                      label: Text("Add image"),
                      icon: const Icon(Icons.add_photo_alternate),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: drawButton,
                  ),
                ],
              ),
            );

            final videoController = _controller;
            final imageDisplay = Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(24)),
              clipBehavior: Clip.antiAlias,
              child: RepaintBoundary(
                key: _rbKey,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      color: Colors.black,
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: CustomPaint(
                          painter: CheckerPainter(context, sizeCallback: (size) {
                            if (imageSize != size) {
                              imageSize = size;
                              scaleFactor = size.width / 512;
                              if (size.aspectRatio != 1) {
                                // That should never happen
                                debugPrint("Aspect ratio of sticker should be 1");
                              }
                              WidgetsBinding.instance.addPostFrameCallback(
                                (timeStamp) => setState(() {}),
                              );
                            }
                          }),
                          child: MatrixGestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onGestureStart: onGestureStart,
                            onMatrixUpdate: (_, translationDeltaMatrix, scaleDeltaMatrix, rotationDeltaMatrix) =>
                                onMatrixUpdate(translationDeltaMatrix, scaleDeltaMatrix, rotationDeltaMatrix),
child: Stack(children: [
if (widget.mediaType == MediaType.picture)
Positioned.fill(
child: _basePicture!,
)
else if (videoController != null)
                                Center(
                                  child: AspectRatio(
                                    aspectRatio: videoController.value.aspectRatio,
                                    child: VideoPlayer(videoController),
                                  ),
                                ),
                              Positioned.fill(
                                child: RepaintBoundary(
                                  key: _overlayKey,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: _layers
                                        .map(
                                          (e) => Positioned.fill(
                                            child: e,
                                          ),
                                        )
                                        .toList(),
                                  ),
                                ),
                              ),
                              Positioned.fill(
                                child: ValueListenableBuilder<String?>(
                                  valueListenable: _exportMessage,
                                  builder: (context, message, _) {
                                    if (message == null) return const SizedBox.shrink();
                                    return Container(
                                      color: Theme.of(context).colorScheme.surface.withAlpha(200),
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        crossAxisAlignment: CrossAxisAlignment.center,
                                        children: [
                                          Text(
                                            AppLocalizations.of(context)!.exporting,
                                            style: Theme.of(context).textTheme.displaySmall,
                                          ),
                                          const SizedBox(height: 12),
                                          SizedBox(
                                            height: 64,
                                            width: 64,
                                            child: ValueListenableBuilder<double?>(
                                              valueListenable: _exportProgress,
                                              builder: (context, progress, _) => CircularProgressIndicator(
                                                value: progress,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            message,
                                            textAlign: TextAlign.center,
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              )
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );

            final undoButtons = AnimatedCrossFade(
              sizeCurve: _curve,
              firstCurve: _curve,
              secondCurve: _curve,
              firstChild: Container(),
              secondChild: Padding(
                padding: isHorizontal ? EdgeInsets.zero : const EdgeInsets.only(top: 12),
                child: Row(children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _layers
                              .whereType<DrawLayer>()
                              .where((layer) => layer.painter.strokes.isNotEmpty)
                              .isEmpty
                          ? null
                          : () {
                              final layer =
                                  _layers.whereType<DrawLayer>().lastWhere((layer) => layer.painter.strokes.isNotEmpty);
                              _undo.add(UndoEntry(layer.painter.removeLastStroke(), layer.painter));
                              setState(() {});
                            },
                      label: Text(AppLocalizations.of(context)!.undo),
                      icon: const Icon(Icons.undo),
                    ),
                  ),
                  const SizedBox(
                    width: 12,
                  ),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _undo.isEmpty
                          ? null
                          : () {
                              setState(() {
                                final entry = _undo.removeLast();
                                           entry.painter.addStroke(entry.stroke);
                              });
                            },
                      label: Text(AppLocalizations.of(context)!.redo),
                      icon: const Icon(Icons.redo),
                    ),
                  ),
                ]),
              ),
              crossFadeState: _drawing ? CrossFadeState.showSecond : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
            );

            final soundControls = defaultTargetPlatform == TargetPlatform.android
                ? Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.volume_up),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text("Som da figurinha"),
                          Text(
                            _soundPath == null
                                ? "No sound attached"
                                : File(_soundPath!).uri.pathSegments.last,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (_soundPath != null)
                      IconButton(
                        tooltip: _soundPlaying ? "Parar prévia" : "Reproduzir prévia",
                        onPressed: _exporting ? null : _toggleSoundPreview,
                        icon: Icon(_soundPlaying ? Icons.stop : Icons.play_arrow),
                      ),
                    IconButton(
                      tooltip: _soundPath == null ? "Adicionar áudio ou vídeo" : "Substituir áudio ou vídeo",
                      onPressed: _exporting ? null : _pickSound,
                      icon: const Icon(Icons.audio_file),
                    ),
                    if (_soundPath != null)
                      IconButton(
                        tooltip: "Remove audio",
                        onPressed: _exporting ? null : _removeSound,
                        icon: const Icon(Icons.delete_outline),
                      ),
                  ],
                ),
              ),
            )
                : const SizedBox.shrink();

            var doneButton = FilledButton.icon(
              icon: const Icon(Icons.done),
              onPressed: _exporting
                  ? null
                  : () async {
                      await onDone(context);
                    },
              label: Text(AppLocalizations.of(context)!.addToPack),
            );
            if (isHorizontal) {
              final double halfWidth = min(constraints.maxHeight - 16, min(500, constraints.maxWidth / 2 - 16));
              return Padding(
                padding: const EdgeInsets.all(8.0),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1024),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: halfWidth),
                          child: imageDisplay,
                        ),
                        const SizedBox(
                          width: 12,
                        ),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: halfWidth),
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  editButtons,
                                  colorButtons,
                                  undoButtons,
                                  soundControls,
                                  if (_drawing) const SizedBox(height: 12),
                                  doneButton,
                                ],
                              ),
                            ),
                          ),
                        )
                      ],
                    ),
                  ),
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.all(12.0),
              child: Center(
                child: SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 512),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        editButtons,
                        colorButtons,
                        imageDisplay,
                        undoButtons,
                        const SizedBox(height: 12),
                        soundControls,
                        const SizedBox(height: 12),
                        doneButton,
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  Future<void> _pickSound() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const [
          "opus", "m4a", "aac", "mp3", "wav", "ogg", "oga", "flac", "amr", "3gp",
          "mp4", "m4v", "mov", "mkv", "webm", "avi",
        ],
      );
      final inputPath = file?.path;
      if (inputPath == null) return;

      final extension = inputPath.split('.').last.toLowerCase();
      final String soundPath;
      if (extension == "m4a") {
        await StickerAudioService.validate(inputPath);
        soundPath = inputPath;
      } else {
        await ensureMediaCacheDir();
        final outputPath =
            "$mediaCacheDir/imported_sound_${DateTime.now().millisecondsSinceEpoch}.m4a";
        soundPath = await StickerAudioService.importAudioFile(
              inputPath: inputPath,
              outputPath: outputPath,
            ) ??
            (throw const FormatException(
              "Nenhuma faixa de áudio compatível foi encontrada no arquivo selecionado.",
            ));
      }

      await StickerAudioService.stop();
      if (!mounted) return;
      var previewReady = widget.mediaType != MediaType.video;
      if (widget.mediaType == MediaType.video) {
        try {
          await _replaceVideoPreview(soundPath, playSound: true);
          previewReady = true;
        } on Exception catch (error) {
          // Keep the selected sound attached even when the optional preview file
          // cannot be muxed on this device.
          debugPrint("Could not prepare synchronized sticker preview: $error");
          await _controller?.setVolume(0);
          _previewSourceHasSound = false;
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (context) => ErrorDialog(
                title: "Áudio anexado; prévia indisponível",
                message:
                    "O áudio será salvo na figurinha, mas não foi possível preparar a prévia sincronizada neste dispositivo.\n\n$error",
              ),
            );
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _soundPath = soundPath;
        _soundChanged = true;
        _soundPlaying = widget.mediaType == MediaType.video && previewReady;
      });
      final duration = await StickerAudioService.validate(soundPath);
      debugPrint("Selected sticker audio: ${duration.inMilliseconds}ms");
    } on Exception catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => ErrorDialog(
          title: "Áudio da figurinha inválido",
          message: error.toString(),
        ),
      );
    }
  }

  Future<void> _toggleSoundPreview() async {
    final path = _soundPath;
    if (path == null) return;
    try {
      final controller = _controller;
      if (controller != null) {
        if (_soundPlaying) {
          await controller.setVolume(0);
          if (mounted) setState(() => _soundPlaying = false);
        } else {
          if (!_previewSourceHasSound) {
            await _replaceVideoPreview(path, playSound: true);
          } else {
            await controller.setVolume(1);
            if (!controller.value.isPlaying) await controller.play();
          }
          if (mounted) setState(() => _soundPlaying = true);
        }
        return;
      }

      if (_soundPlaying) {
        await StickerAudioService.stop();
        if (mounted) setState(() => _soundPlaying = false);
      } else {
        await StickerAudioService.play(path);
        if (mounted) setState(() => _soundPlaying = true);
      }
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() => _soundPlaying = false);
      await showDialog<void>(
        context: context,
        builder: (context) => ErrorDialog(
          title: "Falha ao reproduzir áudio",
          message: error.toString(),
        ),
      );
    }
  }

  Future<void> _replaceVideoPreview(
    String? soundPath, {
    required bool playSound,
  }) async {
    if (widget.mediaType != MediaType.video) return;
    final previous = _controller;
    if (previous == null) return;

    final wasPlaying = previous.value.isPlaying;

    final String sourcePath;
    if (soundPath == null) {
      sourcePath = _source.path;
    } else {
      await ensureMediaCacheDir();
      var previewSoundPath = soundPath;
      if (!soundPath.toLowerCase().endsWith(".m4a")) {
        previewSoundPath = await StickerAudioService.importAudioFile(
              inputPath: soundPath,
              outputPath:
                  "$mediaCacheDir/preview_sound_${DateTime.now().millisecondsSinceEpoch}.m4a",
            ) ??
            (throw const FormatException(
              "Não foi possível converter o áudio para a prévia.",
            ));
      }
      sourcePath = await StickerAudioService.mergeVideoAndSound(
        videoPath: _source.path,
        soundPath: previewSoundPath,
        outputPath:
            "$mediaCacheDir/preview_${DateTime.now().millisecondsSinceEpoch}.mp4",
      );
    }

    // Keep the current preview playing while the replacement MP4 is prepared.
    // Only pause it once the synchronized source is ready to be switched in.
    final position = previous.value.position;
    await previous.pause();
    final next = VideoPlayerController.file(
      File(sourcePath),
      viewType: VideoViewType.textureView,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    var installed = false;
    try {
      await next.initialize();
      await next.setLooping(true);
      await next.setVolume(playSound ? 1 : 0);
      if (position < next.value.duration) await next.seekTo(position);
      if (!mounted) {
        await next.dispose();
        if (wasPlaying && previous.value.isInitialized) await previous.play();
        return;
      }
      setState(() {
        _controller = next;
        _previewSourceHasSound = soundPath != null;
      });
      installed = true;
      await previous.dispose();
      if (wasPlaying || playSound) await next.play();
    } catch (_) {
      if (installed) {
        if (wasPlaying && next.value.isInitialized) await next.play();
      } else {
        await next.dispose();
        if (wasPlaying && previous.value.isInitialized) await previous.play();
      }
      rethrow;
    }
  }

  Future<void> _removeSound() async {
    await StickerAudioService.stop();
    if (_controller != null) await _controller!.setVolume(0);
    if (!mounted) return;
    setState(() {
      _soundPath = null;
      _soundChanged = true;
      _soundPlaying = false;
      _previewSourceHasSound = false;
    });
  }

  Future<void> onDone(BuildContext context) async {
    setState(() {
      _exporting = true;
    });
    try {
      final overlay = await _renderOverlay();
      final option = ImageEditorOption();
      option.addOption(MixImageOption(
        target: MemoryImageSource(overlay),
        x: 0,
        y: 0,
        width: 512,
        height: 512,
      ));
      option.outputFormat = const OutputFormat.webp_lossy();

      final Uint8List data;
      if (widget.mediaType == MediaType.picture) {
        data = (await ImageEditor.editFileImage(file: _source, imageEditorOption: option))!;
      } else {
        if (!context.mounted) return;
        data = await exportAnimatedSticker(overlay, context);
      }
      await addToPack(
        widget.pack,
        widget.index,
        data,
        soundPath: _soundPath,
        replaceSound: _soundChanged,
      );
      if (!context.mounted) return;
      for (var i = 0; i < widget.popCount && Navigator.of(context).canPop(); i++) {
        Navigator.of(context).pop();
      }
    } on Exception catch (e) {
      if (mounted) {
        showDialog(
            context: context,
            builder: (context) {
              return ErrorDialog(
                title: AppLocalizations.of(context)!.couldntExportSticker,
                message: AppLocalizations.of(context)!.errorMessage + e.toString(),
              );
            });
      }
    } finally {
      _exportMessage.value = null;
      _exportProgress.value = null;
      if (mounted) {
        setState(() {
          _exporting = false;
        });
      }
    }
    return;
  }

  Future<Uint8List> _renderOverlay() async {
    await WidgetsBinding.instance.endOfFrame;
    final boundary = _overlayKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final pixelRatio = 512 / boundary.size.width;
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError("Não foi possível gerar o PNG de sobreposição.");
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } finally {
      image.dispose();
    }
  }

  Future<Uint8List> exportAnimatedSticker(Uint8List overlayPng, BuildContext context) async {
    final service = OverlayAndEncodeService();
    // The cache directory can be wiped by the OS at any time without the app
    // restarting, so make sure it is there before writing into it.
    await ensureMediaCacheDir();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final overlayFile = File("$mediaCacheDir/overlay_$stamp.png");
    await overlayFile.writeAsBytes(overlayPng, flush: true);
    final output = File("$mediaCacheDir/exported_$stamp.webp");
    Stopwatch sw = Stopwatch()..start();
    Uint8List? data;
    double quality = 60;
    int fps = 24;
    String? lastError;

    try {
      for (int attempt = 0; attempt < 3; attempt++) {
        if (context.mounted) {
          switch (attempt) {
            case 0:
              _exportMessage.value = AppLocalizations.of(context)!.firstAttempt;
            case 1:
              _exportMessage.value = AppLocalizations.of(context)!.secondAttempt;
            case 2:
              _exportMessage.value = AppLocalizations.of(context)!.thirdAttempt;
          }
        }
        var config = WebPConfig(
          lossless: false,
          quality: quality,
          alphaCompression: 1,
          method: 4,
        );
        // Listen before the native call so a quick failure cannot be missed.
        final completion = Completer<Progress>();
        final subscription = service.progressStream.listen((update) {
          if (update.status == Status.running) {
            _exportProgress.value = update.progress;
          } else if ((update.status == Status.success || update.status == Status.failed ||
                  update.status == Status.cancelled) &&
              !completion.isCompleted) {
            completion.complete(update);
          }
        });
        late final Progress result;
        try {
          await service.start(
              videoFile: _source.path, overlayFile: overlayFile.path, outputFile: output.path, config: config, fps: fps);
          result = await completion.future.timeout(const Duration(minutes: 3));
        } finally {
          await subscription.cancel();
        }
        if (result.status != Status.success) {
          lastError = result.error ?? lastError;
          debugPrint(
            "Export attempt ${attempt + 1} ended with ${result.status.name}: ${result.error ?? "no native error detail"}",
          );
          quality -= 20;
          fps = max(1, (fps / 2).round());
          continue;
        }
        debugPrint("Exported WebP in ${sw.elapsedMilliseconds}ms");
        if (!await output.exists() || await output.length() == 0) {
          throw StateError('Animated WebP encoder produced no output');
        }
        data = await output.readAsBytes();
        debugPrint("Output size: ${data.lengthInBytes / 1024}kiB");
        if (data.lengthInBytes / 1024 < 500) {
          break;
        } else {
          debugPrint("Result is ${data.lengthInBytes / 500 / 1024} times too big");
          if (data.lengthInBytes / 1024 > 550) {
            // If the sticker is really too large, the only solution is to drop frames
            fps = (fps / (data.lengthInBytes / 1024) * 550).round();
          }
          quality -= 20;
          // The frame rate must never reach zero: the native encoder computes the
          // frame interval as 1000000 / fps, and a zero aborts the conversion.
          if (fps < 1) fps = 1;
          debugPrint("New configuration: q=$quality fps=$fps");
        }
      }
      if (data == null) {
        throw Exception(
          lastError == null
              ? "The video could not be converted to a sticker"
              : "The video could not be converted to a sticker: $lastError",
        );
      }
      if (data.lengthInBytes / 1024 > 500) {
        if (!context.mounted) throw Exception();
        Navigator.of(context).pop();
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(AppLocalizations.of(context)!.stickerTooLarge),
            content: Text(AppLocalizations.of(context)!.stickerTooLargeMsg),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                },
                child: Text(
                  AppLocalizations.of(context)!.ok,
                ),
              )
            ],
          ),
        );
        throw Exception("Sticker too large");
      }
      return data;
    } finally {
      service.dispose();
    }
  }

  void onMatrixUpdate(Matrix4 translationDeltaMatrix, Matrix4 scaleDeltaMatrix, Matrix4 rotationDeltaMatrix) {
    if (_drawing) {
      _brushPos = Offset(_brushPos.dx + translationDeltaMatrix.row0.w, _brushPos.dy + translationDeltaMatrix.row1.w);
      final layer = _layers.lastOrNull;
      // The painter repaints itself through its repaint notifier, so drawing
      // doesn't rebuild the whole editor page on every pointer move.
      if (layer is DrawLayer) layer.painter.addPoint(_brushPos / scaleFactor);
      return;
    }

    final layer = _currentTransformLayer;
    final transform = _transformOf(layer);
    if (transform == null) return;

    // If we just use matrix here it breaks when switching between layers.
    var newTransform = transform;
    newTransform = translationDeltaMatrix * newTransform;
    newTransform = scaleDeltaMatrix * newTransform;
    newTransform = rotationDeltaMatrix * newTransform;
    _updateLayer(layer, newTransform);
    return;
  }

  void onGestureStart(Offset focalPoint) {
    if (_drawing) {
      _undo.clear();
      _brushPos = focalPoint;
      if (_layers.lastOrNull is! DrawLayer) {
        _layers.add(DrawLayer()..painter.scaleFactor = scaleFactor);
      }
      final painter = (_layers.last as DrawLayer).painter;
      painter.scaleFactor = scaleFactor;
      painter.addStroke(Stroke(_brushColor, _brushSize));
      setState(() {});
      return;
    }
    double minDistance = double.infinity;
    _currentTransformLayer = null;
    for (final layer in _layers) {
      final transform = _transformOf(layer);
      if (transform == null) continue;
      Vector4 center = Vector4(scaleFactor * 256, scaleFactor * 256, 1, 1);
      center.applyMatrix4(transform);
      Offset position = Offset(center.x, center.y);
      Offset delta = position - focalPoint;
      if (minDistance > delta.distanceSquared) {
        minDistance = delta.distanceSquared;
        _currentTransformLayer = layer;
      }
    }
    return;
  }

  Matrix4? _transformOf(Object? layer) {
    if (layer is TextLayer) return layer.text.transform;
    if (layer is ImageStickerLayer) return layer.image.transform;
    return null;
  }

  void _updateLayer(Object? layer, Matrix4 transform) {
    if (layer is TextLayer) {
      layer.update(transform);
    } else if (layer is ImageStickerLayer) {
      layer.update(transform);
    }
  }

  Future<void> _addImageLayer() async {
    setState(() {
      _drawing = false;
    });
    final image = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (image == null) return;
    final layer = ImageStickerLayer(
      EditorImageLayerData(
        source: image.path,
        transform: Matrix4.identity(),
      ),
      onDelete: (layer) {
        _layers.remove(layer);
        if (_currentTransformLayer == layer) _currentTransformLayer = null;
        setState(() {});
      },
    );
    _layers.add(layer);
    _currentTransformLayer = layer;
    setState(() {});
  }

  Future<Color?> _pickCustomColor() {
    final renderObject = _rbKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return Future.value(null);
    return showDialog<Color>(context: context, builder: (context) => EyedropperDialog(renderObject));
  }
}

/// Brush color + size controls.
///
/// A separate widget with its own [State] so dragging the size slider or
/// tapping a color only rebuilds these controls instead of the whole editor
/// page (canvas, video, layers) on every change.
class _BrushControls extends StatefulWidget {
  final double buttonSize;
  final int columns;
  final Color initialColor;
  final double initialSize;
  final ValueChanged<Color> onColorChanged;
  final ValueChanged<double> onSizeChanged;
  final Future<Color?> Function() onPickCustomColor;

  const _BrushControls({
    required this.buttonSize,
    required this.columns,
    required this.initialColor,
    required this.initialSize,
    required this.onColorChanged,
    required this.onSizeChanged,
    required this.onPickCustomColor,
  });

  @override
  State<_BrushControls> createState() => _BrushControlsState();
}

class _BrushControlsState extends State<_BrushControls> {
  late Color _color;
  late double _size;

  @override
  void initState() {
    super.initState();
    _color = widget.initialColor;
    _size = widget.initialSize;
  }

  Future<void> _setColor(Color c) async {
    if (c == Colors.transparent) {
      final picked = await widget.onPickCustomColor();
      if (picked == null) return;
      c = picked;
    }
    setState(() => _color = c);
    widget.onColorChanged(c);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: colors.getRange(0, widget.columns).map((c) {
            return ColorButton(
              c,
              size: widget.buttonSize,
              onTap: () => _setColor(c),
              active: c == _color,
            );
          }).toList(),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: colors
              .getRange(widget.columns, colors.length)
              .map((c) => ColorButton(
                    c,
                    size: widget.buttonSize,
                    onTap: () => _setColor(c),
                    active: c == _color,
                  ))
              .toList(),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Container(
                decoration: BoxDecoration(color: _color, borderRadius: BorderRadius.circular(10)),
                height: 7,
                width: 7,
              ),
              Expanded(
                child: Slider(
                    activeColor: _color,
                    min: 7,
                    max: 150,
                    value: _size,
                    onChanged: (value) {
                      setState(() => _size = value);
                      widget.onSizeChanged(value);
                    }),
              ),
              Container(
                decoration: BoxDecoration(color: _color, borderRadius: BorderRadius.circular(25)),
                height: 25,
                width: 25,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class UndoEntry {
  final Stroke stroke;
  final DrawingPainter painter;

  UndoEntry(this.stroke, this.painter);
}

abstract class EditorLayer extends Widget {
  const EditorLayer({super.key});
}
