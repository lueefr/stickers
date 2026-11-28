import 'package:flutter/material.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/video/common.dart';

class AnimatedFitSelector extends StatelessWidget {
  final AnimatedFit fitMode;
  final ValueChanged<AnimatedFit> onChanged;

  const AnimatedFitSelector({
    required this.fitMode,
    required this.onChanged,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<AnimatedFit>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(
            value: AnimatedFit.fill,
            label: Text(l10n.cropFillShort),
            icon: const Icon(Icons.crop_square),
          ),
          ButtonSegment(
            value: AnimatedFit.fit,
            label: Text(l10n.cropFitShort),
            icon: const Icon(Icons.fit_screen),
          ),
          ButtonSegment(
            value: AnimatedFit.stretch,
            label: Text(l10n.stretchShort),
            icon: const Icon(Icons.aspect_ratio),
          ),
        ],
        selected: {fitMode},
        onSelectionChanged: (values) => onChanged(values.first),
      ),
    );
  }
}
