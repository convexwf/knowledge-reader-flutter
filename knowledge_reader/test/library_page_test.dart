import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/application/providers.dart';
import 'package:knowledge_reader/data/local/library_store.dart';
import 'package:knowledge_reader/data/remote/server_client.dart';
import 'package:knowledge_reader/domain/model/catalog.dart';
import 'package:knowledge_reader/features/library/library_page.dart';

void main() {
  final now = DateTime.utc(2026, 9, 13, 12);

  CatalogItem item({
    required String itemId,
    required String title,
    String sourceType = 'url',
    String? sourceUrl,
    String? contentHash,
    int? packageBytes,
    int? sectionCount,
  }) {
    return CatalogItem(
      itemId: itemId,
      title: title,
      sourceType: sourceType,
      state: 'parsed',
      updatedAt: now,
      docId: 'doc-$itemId',
      contentHash: contentHash,
      packageBytes: packageBytes,
      sectionCount: sectionCount,
      sourceUrl: sourceUrl,
    );
  }

  Future<void> pumpLibrary(
    WidgetTester tester, {
    required List<CatalogItem> items,
    Map<String, LocalItemState> library = const {},
    Map<String, ReadingProgress> progress = const {},
    Map<String, DownloadState> downloads = const {},
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          serverConfigProvider.overrideWith(() => _FakeServerConfig()),
          catalogProvider.overrideWith(
            () => _FakeCatalog(
              CatalogState(
                snapshot: CatalogSnapshot(
                  schemaVersion: 2,
                  serverTime: now,
                  items: items,
                ),
              ),
            ),
          ),
          libraryIndexProvider.overrideWith(() => _FakeLibrary(library)),
          progressProvider.overrideWith(() => _FakeProgress(progress)),
          downloadProvider.overrideWith(() => _FakeDownloads(downloads)),
        ],
        child: const MaterialApp(home: LibraryPage(tabId: 'test')),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'surfaces local reading progress and keeps package metadata in details',
    (tester) async {
      await pumpLibrary(
        tester,
        items: [
          item(
            itemId: 'url:sha256:aaa',
            title: '正在读的文章',
            sourceUrl: 'https://example.com/post/1',
            contentHash: 'aaa',
            packageBytes: 2048,
            sectionCount: 10,
          ),
          item(
            itemId: 'epub:sha256:bbb',
            title: '需要更新的书',
            sourceType: 'epub',
            contentHash: 'bbb-new',
            packageBytes: 2097152,
            sectionCount: 4561,
          ),
          item(itemId: 'url:sha256:ccc', title: '还没下载的文章', contentHash: 'ccc'),
        ],
        library: {
          'url:sha256:aaa': LocalItemState(
            itemId: 'url:sha256:aaa',
            docId: 'doc-url:sha256:aaa',
            contentHash: 'aaa',
            installedAt: now,
            contentBytes: 2048,
            fileCount: 2,
          ),
          'epub:sha256:bbb': LocalItemState(
            itemId: 'epub:sha256:bbb',
            docId: 'doc-epub:sha256:bbb',
            contentHash: 'bbb-old',
            installedAt: now,
            contentBytes: 1400000,
            fileCount: 12,
          ),
        },
        progress: {
          'url:sha256:aaa': ReadingProgress(
            itemId: 'url:sha256:aaa',
            sectionId: 'section-5',
            offset: 0.5,
            updatedAt: now,
            sectionIndex: 4,
            sectionCount: 10,
          ),
        },
      );

      expect(find.text('本机已缓存'), findsOneWidget);
      expect(find.text('需更新'), findsOneWidget);
      expect(find.text('未下载'), findsOneWidget);
      expect(find.textContaining('example.com'), findsOneWidget);
      expect(find.textContaining('epub'), findsWidgets);
      expect(find.text('继续阅读'), findsOneWidget);
      expect(find.text('正在读的文章'), findsNWidgets(2));
      expect(find.textContaining('读到 45%'), findsOneWidget);
      expect(find.textContaining('2 MB'), findsNothing);
      await tester.longPress(find.text('需要更新的书'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('详情'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2 MB'), findsOneWidget);
      expect(find.textContaining('4561'), findsOneWidget);
    },
  );

  testWidgets('surfaces the download failure reason inline', (tester) async {
    await pumpLibrary(
      tester,
      items: [
        item(itemId: 'url:sha256:ddd', title: '下载失败的条目', contentHash: 'ddd'),
      ],
      downloads: {
        'url:sha256:ddd': const DownloadState(
          phase: DownloadPhase.failed,
          message: '无法连接到服务器',
        ),
      },
    );

    expect(find.text('无法连接到服务器'), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
  });

  testWidgets('announces packages removed by a server-side deletion', (
    tester,
  ) async {
    final catalog = _FakeCatalog(
      CatalogState(
        snapshot: CatalogSnapshot(
          schemaVersion: 2,
          serverTime: now,
          items: const [],
        ),
      ),
    );
    final container = ProviderContainer(
      overrides: [
        catalogProvider.overrideWith(() => catalog),
        libraryIndexProvider.overrideWith(() => _FakeLibrary(const {})),
        progressProvider.overrideWith(() => _FakeProgress(const {})),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: LibraryPage(tabId: 'test')),
      ),
    );
    await tester.pump();

    catalog.emit(
      CatalogState(
        snapshot: CatalogSnapshot(
          schemaVersion: 2,
          serverTime: now,
          items: const [],
        ),
        fromNetwork: true,
        prunedCount: 2,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('已清理 2 个服务端已删除的条目'), findsOneWidget);
  });
}

class _FakeCatalog extends CatalogNotifier {
  _FakeCatalog(this.current);

  CatalogState current;

  @override
  Future<CatalogState> build() async => current;

  void emit(CatalogState next) {
    current = next;
    state = AsyncData(next);
  }
}

class _FakeServerConfig extends ServerConfigNotifier {
  @override
  Future<ServerConfig> build() async =>
      const ServerConfig(baseUrl: '', token: '');
}

class _FakeLibrary extends LibraryIndexNotifier {
  _FakeLibrary(this.items);

  final Map<String, LocalItemState> items;

  @override
  Future<Map<String, LocalItemState>> build() async => items;
}

class _FakeProgress extends ProgressNotifier {
  _FakeProgress(this.items);

  final Map<String, ReadingProgress> items;

  @override
  Future<Map<String, ReadingProgress>> build() async => items;
}

class _FakeDownloads extends DownloadNotifier {
  _FakeDownloads(this.initial);

  final Map<String, DownloadState> initial;

  @override
  Map<String, DownloadState> build() => initial;
}
