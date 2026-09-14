import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/application/reader_tabs.dart';
import 'package:knowledge_reader/application/storage_providers.dart';
import 'package:knowledge_reader/data/local/library_store.dart';
import 'package:knowledge_reader/domain/model/catalog.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory workspace;
  late LibraryStore store;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('reader-tabs-');
    store = await LibraryStore.open(
      rootOverride: Directory(p.join(workspace.path, 'support')),
      cacheOverride: Directory(p.join(workspace.path, 'cache')),
    );
  });

  tearDown(() async {
    if (await workspace.exists()) {
      await workspace.delete(recursive: true);
    }
  });

  ProviderContainer createContainer() => ProviderContainer(
    overrides: [libraryStoreProvider.overrideWith((ref) async => store)],
  );

  test('limits the workspace to five tabs', () async {
    final container = createContainer();
    addTearDown(container.dispose);
    final notifier = container.read(readerTabsProvider.notifier);
    await container.read(readerTabsProvider.future);

    for (var i = 1; i < maxReaderTabs; i++) {
      expect(notifier.addTab(), isTrue);
    }
    expect(notifier.addTab(), isFalse);

    final state = container.read(readerTabsProvider).value!;
    expect(state.tabs, hasLength(maxReaderTabs));
    expect(state.activeTab, isNotNull);
    expect(state.activeTab!.isReader, isFalse);
    await notifier.persistNow();
  });

  test(
    'closing tabs selects the left neighbor and keeps one library tab',
    () async {
      final container = createContainer();
      addTearDown(container.dispose);
      final notifier = container.read(readerTabsProvider.notifier);
      final initial = await container.read(readerTabsProvider.future);

      notifier.addTab();
      final second = container.read(readerTabsProvider).value!.activeTabId;
      notifier.addTab();
      final third = container.read(readerTabsProvider).value!.activeTabId;

      notifier.closeTab(third);
      expect(container.read(readerTabsProvider).value!.activeTabId, second);
      notifier.closeTab(second);
      notifier.closeTab(initial.activeTabId);

      final finalState = container.read(readerTabsProvider).value!;
      expect(finalState.tabs, hasLength(1));
      expect(finalState.activeTab, isNotNull);
      expect(finalState.activeTab!.isReader, isFalse);
      await notifier.persistNow();
    },
  );

  test(
    'reopening an item selects its existing tab instead of duplicating it',
    () async {
      final container = createContainer();
      addTearDown(container.dispose);
      final notifier = container.read(readerTabsProvider.notifier);
      final initial = await container.read(readerTabsProvider.future);
      final article = _item('article-1');

      expect(notifier.openItem(initial.activeTabId, article, 'hash-1'), isTrue);
      expect(notifier.addTab(), isTrue);
      final secondTabId = container.read(readerTabsProvider).value!.activeTabId;

      expect(notifier.openItem(secondTabId, article, 'hash-1'), isFalse);

      final state = container.read(readerTabsProvider).value!;
      expect(state.tabs, hasLength(2));
      expect(state.activeTabId, initial.activeTabId);
      expect(
        state.tabs.where((tab) => tab.item?.itemId == article.itemId),
        hasLength(1),
      );
      await notifier.persistNow();
    },
  );

  test('restores the active reader and its location from disk', () async {
    final container = createContainer();
    final notifier = container.read(readerTabsProvider.notifier);
    final initial = await container.read(readerTabsProvider.future);
    final article = _item('article-2');
    notifier.openItem(initial.activeTabId, article, 'hash-2');
    notifier.updateLocation(
      initial.activeTabId,
      article.itemId,
      const ReaderLocation(
        sectionIndex: 3,
        sectionId: 'section-3',
        alignment: 0.4,
      ),
    );
    await notifier.persistNow();
    container.dispose();

    final restoredContainer = createContainer();
    addTearDown(restoredContainer.dispose);
    final restored = await restoredContainer.read(readerTabsProvider.future);

    expect(restored.activeTabId, initial.activeTabId);
    expect(restored.activeTab?.item?.itemId, article.itemId);
    expect(restored.activeTab?.contentHash, 'hash-2');
    expect(restored.activeTab?.location?.sectionIndex, 3);
    expect(restored.activeTab?.location?.sectionId, 'section-3');
    expect(restored.activeTab?.location?.alignment, 0.4);
  });
}

CatalogItem _item(String itemId) => CatalogItem(
  itemId: itemId,
  title: itemId,
  sourceType: 'url',
  state: 'parsed',
  updatedAt: DateTime.utc(2026, 10, 14),
);
