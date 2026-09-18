import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/domain/model/document.dart';
import 'package:knowledge_reader/features/reader/section_widgets.dart';

const source = 'flowchart LR\n  A --> B';
const lightAssetId = '1111111111111111.svg';
const darkAssetId = '2222222222222222.svg';

void main() {
  late Directory workspace;
  late File svgFile;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('reader-mermaid-');
    svgFile = File('${workspace.path}/$darkAssetId');
    await svgFile.writeAsString('''
<svg xmlns="http://www.w3.org/2000/svg" width="140" height="40" viewBox="0 0 140 40">
  <rect x="1" y="1" width="138" height="38" fill="#eef6ff" stroke="#0969da"/>
  <text x="70" y="25" text-anchor="middle" font-size="14" fill="#1f2328">A → B</text>
</svg>
''');
  });

  tearDown(() async {
    if (await workspace.exists()) await workspace.delete(recursive: true);
  });

  testWidgets('renders the selected local SVG and leaves source collapsed', (
    tester,
  ) async {
    final section = _section(
      sourceHash: sha256.convert(utf8.encode(source)).toString(),
    );
    final resolved = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SectionView(
            section: section,
            baseStyle: const TextStyle(color: Colors.black, fontSize: 16),
            headingIndex: 1,
            darkDiagrams: true,
            assetPathResolver: (assetId) {
              resolved.add(assetId);
              return svgFile.path;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(resolved, [darkAssetId]);
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.text('Mermaid 源码'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);

    await tester.tap(find.text('Mermaid 源码'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
  });

  testWidgets('falls back to Mermaid source when the source hash is stale', (
    tester,
  ) async {
    final section = _section(sourceHash: List.filled(64, '0').join());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SectionView(
            section: section,
            baseStyle: const TextStyle(color: Colors.black, fontSize: 16),
            headingIndex: 1,
            assetPathResolver: (_) => svgFile.path,
          ),
        ),
      ),
    );

    expect(find.byType(SvgPicture), findsNothing);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text(source), findsOneWidget);
  });
}

DocumentSection _section({required String sourceHash}) =>
    DocumentSection.fromJson({
      'type': 'code',
      'section_id': 'code-1',
      'language': 'Mermaid',
      'content': source,
      'rendered_diagram': {
        'renderer': 'mermaid',
        'renderer_version': '12.2.0',
        'render_config_version': 1,
        'source_hash': sourceHash,
        'light_asset_id': lightAssetId,
        'dark_asset_id': darkAssetId,
      },
    });
