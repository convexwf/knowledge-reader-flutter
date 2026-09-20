import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:knowledge_reader/app/theme.dart';
import 'package:knowledge_reader/application/providers.dart';
import 'package:knowledge_reader/data/local/library_store.dart';
import 'package:knowledge_reader/features/reader/reader_outline_drawer.dart';
import 'package:knowledge_reader/main.dart';

/// On-device end-to-end test: configures the server, syncs the catalog,
/// downloads an offline package and opens it in the reader.
///
/// The default base URL assumes `adb reverse tcp:18765 tcp:18765`, which maps
/// the device's loopback port to the host's knowledge-ingest-server. Override
/// with `--dart-define=SERVER_BASE_URL=https://your-server` when needed.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const host = String.fromEnvironment(
    'SERVER_BASE_URL',
    defaultValue: 'http://127.0.0.1:18765',
  );
  const token = 'dev-token';
  final pageUrl =
      'https://example.com/android-smoke-${DateTime.now().millisecondsSinceEpoch}';
  final dio = Dio(
    BaseOptions(
      baseUrl: host,
      headers: {'authorization': 'Bearer $token'},
      validateStatus: (status) => status != null && status < 400,
    ),
  );

  testWidgets('reads collection members, translations and shared annotations', (
    tester,
  ) async {
    var serverReady = true;
    try {
      await dio.get<Map<String, dynamic>>('/api/health');
    } catch (_) {
      serverReady = false;
    }
    if (!serverReady) {
      markTestSkipped(
        'knowledge-ingest-server is not reachable from the emulator',
      );
      return;
    }

    final workspace = await Directory.systemTemp.createTemp(
      'reader-device-test-',
    );
    final store = await LibraryStore.open(
      rootOverride: Directory('${workspace.path}/library'),
      cacheOverride: Directory('${workspace.path}/cache'),
    );
    final fixtureIds = <String>[];
    String? collectionId;
    try {
      final saved = <Map<String, dynamic>>[];
      for (var index = 0; index < 2; index++) {
        final url = '$pageUrl/$index';
        final title = index == 0
            ? 'Android Smoke Article'
            : 'Android Smoke Followup';
        final result = await dio.post<Map<String, dynamic>>(
          '/api/collections/pages',
          data: {
            'inputMode': 'browser_html',
            'snapshot': {
              'pageUrl': url,
              'canonicalUrl': url,
              'pageTitle': title,
              'title': title,
              'html': _fixtureHtml
                  .replaceAll('Android Smoke Article', title)
                  .replaceAll(
                    'offline reader smoke fixture',
                    index == 0
                        ? 'offline reader smoke fixture'
                        : 'collection followup fixture',
                  ),
              'capturedAt': DateTime.now().toUtc().toIso8601String(),
              'meta': {'author': 'Emulator Writer'},
            },
            'collection': {
              'title': 'Android Smoke Collection',
              'rootUrl': pageUrl,
              'orderIndex': index,
              'collectionId': ?collectionId,
            },
          },
        );
        final row = result.data!;
        collectionId = (row['collection'] as Map)['collectionId'] as String;
        fixtureIds.add((row['status'] as Map)['itemId'] as String);
        saved.add(row);
      }
      final doc = saved.first['document'] as Map;
      final docId = doc['doc_id'] as String;
      final chapter = (doc['sections'] as List).cast<Map>().firstWhere(
        (section) =>
            (section['content'] as String?)?.contains(
              'offline reader smoke fixture',
            ) ==
            true,
      );
      final sectionId = chapter['section_id'] as String;
      await dio.put<dynamic>(
        '/api/documents/${Uri.encodeComponent(docId)}/translations/units',
        data: {
          'target_lang': 'zh-CN',
          'units': [
            {
              'section_ids': [sectionId],
              'markdown': '这是 Android 阅读器的测试译文。',
            },
          ],
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [libraryStoreProvider.overrideWith((_) async => store)],
          child: const KnowledgeReaderApp(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));

      // Configure the server.
      await waitFor(tester, find.byIcon(Icons.settings_outlined));
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await waitFor(tester, find.text('服务地址'));

      await tester.enterText(find.byType(TextField).at(0), host);
      await tester.enterText(find.byType(TextField).at(1), token);
      await tester.tap(find.text('保存并测试连接'));
      await waitFor(
        tester,
        find.textContaining('已连接'),
        timeout: const Duration(seconds: 30),
      );

      final sepia = find.text('护眼');
      await tester.ensureVisible(sepia);
      await tester.tap(sepia);
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(sepia)).colorScheme.surface,
        ReaderTheme.sepia.background,
      );

      // Back to the library and sync the catalog.
      await tester.pageBack();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byIcon(Icons.sync));
      await waitFor(
        tester,
        find.text('Android Smoke Article'),
        timeout: const Duration(seconds: 60),
      );

      // Open the first member through the collection and browse to the next.
      await tester.tap(find.byTooltip('合集'));
      await waitFor(tester, find.text('Android Smoke Collection'));
      await tester.tap(find.text('Android Smoke Collection'));
      final collectionArticle = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Android Smoke Article'),
      );
      await waitFor(tester, collectionArticle);
      await tester.tap(collectionArticle);
      final articleText = richTextContaining('offline reader smoke fixture');
      await waitFor(tester, articleText, timeout: const Duration(seconds: 120));
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      final articleTop = tester.getTopLeft(articleText.first).dy;
      await tester.tap(articleText.first);
      await waitFor(tester, find.byIcon(Icons.list_alt));
      expect(tester.getTopLeft(articleText.first).dy, closeTo(articleTop, 0.5));

      Future<void> openReaderTool(String label) async {
        await tester.tap(find.byTooltip(label));
      }

      await openReaderTool('目录');
      final outline = find.byType(ReaderOutlineDrawer);
      await waitFor(tester, outline);
      Navigator.of(tester.element(outline)).pop();
      await tester.pumpAndSettle();

      await openReaderTool('排版');
      await waitFor(tester, find.text('阅读排版'));
      expect(find.byType(Slider), findsNWidgets(2));
      Navigator.of(tester.element(find.text('阅读排版'))).pop();
      await tester.pumpAndSettle();

      await openReaderTool('合集');
      await waitFor(tester, find.text('下一篇'));
      await tester.tap(find.text('下一篇'));
      final followupText = richTextContaining('collection followup fixture');
      await waitFor(
        tester,
        followupText,
        timeout: const Duration(seconds: 120),
      );
      await tester.tap(followupText.first);
      await waitFor(tester, find.byIcon(Icons.list_alt));
      await openReaderTool('合集');
      await waitFor(tester, find.text('上一篇'));
      await tester.tap(find.text('上一篇'));
      await waitFor(tester, articleText);
      await tester.tap(articleText.first);
      await waitFor(tester, find.byIcon(Icons.list_alt));

      await openReaderTool('译文');
      await waitFor(tester, find.text('简体中文'));
      await tester.tap(find.text('简体中文'));
      await waitFor(tester, richTextContaining('这是 Android 阅读器的测试译文。'));

      // Long-press the source paragraph, then verify the shared mark on the server.
      await tester.longPress(articleText.first);
      await waitFor(tester, find.text('高亮'));
      await tester.tap(find.text('高亮').first);
      await waitFor(tester, find.text('已保存高亮，待同步'));
      await waitFor(tester, find.byIcon(Icons.edit_note));
      final markResponse = await dio.get<Map<String, dynamic>>(
        '/api/documents/${Uri.encodeComponent(docId)}/annotations',
      );
      final mark = (markResponse.data!['annotations'] as List).single as Map;
      expect(mark['type'], 'highlight');
      expect(mark['section_id'], sectionId);
      expect(mark['text_ref'], isNotEmpty);

      final markMenu = find.byTooltip('标注操作');
      await waitFor(tester, find.byIcon(Icons.edit_note));
      await tester.tap(find.byIcon(Icons.edit_note).first);
      await waitFor(tester, markMenu);
      await tester.pumpAndSettle();
      await tester.tap(markMenu);
      await waitFor(tester, find.text('编辑'));
      await tester.tap(find.text('编辑'));
      await waitFor(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), '测试高亮备注');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await waitFor(
        tester,
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.textContaining('测试高亮备注\nFlutter Reader'),
        ),
      );
      final edited = await dio.get<Map<String, dynamic>>(
        '/api/documents/${Uri.encodeComponent(docId)}/annotations',
      );
      expect(
        ((edited.data!['annotations'] as List).single as Map)['note'],
        '测试高亮备注',
      );
      await tester.pumpAndSettle();
      await tester.tap(markMenu);
      await waitFor(tester, find.text('删除'));
      await tester.tap(find.text('删除').last);
      await waitFor(tester, find.text('删除这条标注？'));
      await tester.tap(find.text('删除').last);
      await waitFor(tester, find.textContaining('暂无标注'));
      await tester.tap(find.byTooltip('关闭').last);
      await tester.pumpAndSettle();

      await tester.drag(articleText.first, const Offset(0, -32));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      await tester.tap(articleText.first);
      await waitFor(tester, find.byIcon(Icons.list_alt));

      // Open the app-bar window menu, create a list tab, then switch back to
      // the reader and swipe away the background list window.
      await tester.tap(find.byKey(const ValueKey('open-workspace-tabs')));
      await waitFor(tester, find.textContaining('离线阅读'));
      final initialWindowCount = find.byType(Dismissible).evaluate().length;
      expect(initialWindowCount, greaterThan(0));

      await tester.tap(find.byKey(const ValueKey('add-workspace-tab')));
      await waitFor(tester, find.text('知识库'));
      await tester.tap(find.byKey(const ValueKey('open-workspace-tabs')));
      await waitFor(tester, find.text('条目列表'));
      expect(find.byType(Dismissible), findsNWidgets(initialWindowCount + 1));
      expect(find.text('Android Smoke Article'), findsWidgets);

      await tester.tap(find.text('Android Smoke Article').last);
      await waitFor(tester, richTextContaining('offline reader smoke fixture'));
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      await tester.tap(
        richTextContaining('offline reader smoke fixture').first,
      );
      await waitFor(tester, find.byIcon(Icons.list_alt));

      await tester.tap(find.byKey(const ValueKey('open-workspace-tabs')));
      await waitFor(tester, find.text('条目列表'));
      final listTab = find.ancestor(
        of: find.text('条目列表').last,
        matching: find.byType(Dismissible),
      );
      await tester.drag(listTab, const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.byType(Dismissible), findsNWidgets(initialWindowCount));
      await tester.tap(find.byKey(const ValueKey('open-workspace-tabs')));
      await waitFor(tester, richTextContaining('offline reader smoke fixture'));
      await tester.tap(find.byKey(const ValueKey('open-workspace-tabs')));
      await tester.tap(find.byIcon(Icons.arrow_back));
      await waitFor(tester, find.byIcon(Icons.settings_outlined));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await workspace.delete(recursive: true);
      if (collectionId != null) {
        await dio.delete<void>(
          '/api/collections/${Uri.encodeComponent(collectionId)}',
        );
      }
      for (final id in fixtureIds) {
        await dio.delete<void>(
          '/api/items/${Uri.encodeComponent(id)}?mode=purge',
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}

Future<void> waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure('timed out waiting for $finder');
}

/// The reader renders paragraphs with `Text.rich`, so plain `Text.data` finders
/// never match body content; this finder inspects rendered spans instead.
Finder richTextContaining(String needle) => find.byWidgetPredicate((widget) {
  if (widget is RichText) return widget.text.toPlainText().contains(needle);
  if (widget is Text) {
    final text = widget.data ?? widget.textSpan?.toPlainText() ?? '';
    return text.contains(needle);
  }
  return false;
});

const _fixtureHtml = '''
<!doctype html>
<html lang="en">
  <head>
    <title>Android Smoke Article</title>
    <meta name="author" content="Emulator Writer">
  </head>
  <body>
    <article>
      <h1>Android Smoke Article</h1>
      <p>This paragraph proves the offline reader smoke fixture survives the full round trip from the Android client.</p>
      <p>A second paragraph keeps the parser above its minimum readable length so the fixture is saved as a parsed document.</p>
      <blockquote>Reader smoke fixture</blockquote>
      <ul><li>First point</li><li>Second point</li></ul>
    </article>
  </body>
</html>
''';
