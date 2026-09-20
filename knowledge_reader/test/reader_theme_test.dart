import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/app/theme.dart';

double contrast(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return (max(a, b) + 0.05) / (min(a, b) + 0.05);
}

void main() {
  test('light and dark library and reading surfaces keep text legible', () {
    for (final theme in [ReaderTheme.light, ReaderTheme.dark]) {
      final app = buildAppTheme(theme);
      final colors = app.colorScheme;
      expect(colors.surface, theme.background);
      expect(
        contrast(colors.onSurface, colors.surfaceContainerLowest),
        greaterThan(7),
      );
      expect(
        contrast(colors.onSurfaceVariant, colors.surfaceContainerLowest),
        greaterThan(4.5),
      );
      expect(
        contrast(colors.onPrimaryContainer, colors.primaryContainer),
        greaterThan(4.5),
      );
    }
  });

  test(
    'sepia keeps paper, secondary text and both text highlights readable',
    () {
      const theme = ReaderTheme.sepia;
      final app = buildAppTheme(theme);

      expect(app.colorScheme.surface, theme.background);
      expect(
        theme.background.computeLuminance(),
        lessThan(const Color(0xFFF6EEDC).computeLuminance()),
      );
      expect(contrast(theme.foreground, theme.background), greaterThan(7));
      expect(
        contrast(theme.muted, app.colorScheme.surfaceContainerHighest),
        greaterThan(4.5),
      );
      expect(
        contrast(theme.foreground, theme.annotationBackground!),
        greaterThan(4.5),
      );
      expect(
        contrast(theme.foreground, app.textSelectionTheme.selectionColor!),
        greaterThan(4.5),
      );
    },
  );
}
