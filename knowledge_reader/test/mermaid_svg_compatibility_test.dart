import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const fixtures = [
    'flowchart-light.svg',
    'flowchart-dark.svg',
    'sequence-light.svg',
    'sequence-dark.svg',
    'class-light.svg',
    'class-dark.svg',
    'er-light.svg',
    'er-dark.svg',
    'wide-light.svg',
    'wide-dark.svg',
  ];

  for (final fixture in fixtures) {
    testWidgets('flutter_svg renders Mermaid $fixture', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SvgPicture.file(
              File(
                '${Directory.current.path}/test/fixtures/mermaid_svg/$fixture',
              ),
              width: 640,
              height: 480,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SvgPicture), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
