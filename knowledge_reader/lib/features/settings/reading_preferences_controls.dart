import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../application/providers.dart';

class ReadingPreferencesControls extends ConsumerWidget {
  const ReadingPreferencesControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences =
        ref.watch(preferencesProvider).value ?? const ReaderPreferences();
    final controller = ref.read(preferencesProvider.notifier);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('阅读排版', style: theme.textTheme.titleLarge),
        const SizedBox(height: 12),
        SegmentedButton<ReaderTheme>(
          segments: [
            for (final option in ReaderTheme.values)
              ButtonSegment(
                value: option,
                icon: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: option.background,
                    border: Border.all(color: colors.outline),
                  ),
                  child: const SizedBox.square(dimension: 12),
                ),
                label: Text(option.label),
              ),
          ],
          selected: {preferences.theme},
          onSelectionChanged: (selection) =>
              controller.save(preferences.copyWith(theme: selection.first)),
        ),
        const SizedBox(height: 12),
        DecoratedBox(
          decoration: BoxDecoration(
            color: preferences.theme.background,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Text(
              '读到喜欢的一段，可以留下标注。下次打开，会从上次的位置继续。',
              style: TextStyle(
                color: preferences.theme.foreground,
                fontSize: 17 * preferences.fontScale,
                height: preferences.lineHeight,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text('字号 · ${(17 * preferences.fontScale).round()} sp'),
        Slider(
          value: preferences.fontScale,
          min: 0.8,
          max: 1.6,
          divisions: 16,
          label: preferences.fontScale.toStringAsFixed(1),
          onChanged: (value) =>
              controller.save(preferences.copyWith(fontScale: value)),
        ),
        Text('行距 · ${preferences.lineHeight.toStringAsFixed(1)} 倍'),
        Slider(
          value: preferences.lineHeight,
          min: 1.2,
          max: 2.2,
          divisions: 10,
          label: preferences.lineHeight.toStringAsFixed(1),
          onChanged: (value) =>
              controller.save(preferences.copyWith(lineHeight: value)),
        ),
      ],
    );
  }
}
