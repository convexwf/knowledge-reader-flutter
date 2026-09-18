import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers.dart';
import '../../application/reader_tabs.dart';
import '../library/library_page.dart';
import '../reader/reader_page.dart';
import 'workspace_tab_menu.dart';

class ReaderWorkspacePage extends ConsumerStatefulWidget {
  const ReaderWorkspacePage({super.key, this.initialItemId});

  final String? initialItemId;

  @override
  ConsumerState<ReaderWorkspacePage> createState() =>
      _ReaderWorkspacePageState();
}

class _ReaderWorkspacePageState extends ConsumerState<ReaderWorkspacePage> {
  bool _initialItemHandled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_initialize()),
    );
  }

  Future<void> _initialize() async {
    try {
      await ref.read(readerTabsProvider.future);
      await ref.read(serverConfigProvider.future);
      await ref.read(catalogProvider.future);
      await _openInitialItemIfCached();
      await ref.read(catalogProvider.notifier).sync();
      await _openInitialItemIfCached();
    } catch (_) {
      // Cached data and the list remain usable if initialization or sync fails.
    }
  }

  Future<void> _openInitialItemIfCached() async {
    final itemId = widget.initialItemId;
    if (_initialItemHandled || itemId == null) return;
    final item = ref
        .read(catalogProvider)
        .value
        ?.snapshot
        .items
        .where((entry) => entry.itemId == itemId)
        .firstOrNull;
    if (item == null) return;
    final library = await ref.read(libraryIndexProvider.future);
    final local = library[itemId];
    if (local == null || !mounted) return;
    final tabs = await ref.read(readerTabsProvider.future);
    ref
        .read(readerTabsProvider.notifier)
        .openItem(tabs.activeTabId, item, local.contentHash);
    _initialItemHandled = true;
  }

  void _addTab() {
    final notifier = ref.read(readerTabsProvider.notifier);
    if (!notifier.addTab()) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('最多 5 个标签页，请先关闭一个')));
      }
      return;
    }
    unawaited(notifier.persistNow().catchError((_) {}));
  }

  void _closeTab(ReaderTab tab) {
    final notifier = ref.read(readerTabsProvider.notifier);
    notifier.closeTab(tab.id);
    unawaited(notifier.persistNow().catchError((_) {}));
  }

  void _selectTab(String tabId) {
    ref.read(readerTabsProvider.notifier).selectTab(tabId);
  }

  @override
  Widget build(BuildContext context) {
    final asyncTabs = ref.watch(readerTabsProvider);
    return Scaffold(
      body: SafeArea(
        child: asyncTabs.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(child: Text('标签页加载失败：$error')),
          data: _activePage,
        ),
      ),
    );
  }

  Widget _activePage(ReaderTabsState tabs) {
    final tabSwitcher = WorkspaceTabMenu(
      tabs: tabs,
      onSelect: _selectTab,
      onAdd: _addTab,
      onClose: _closeTab,
    );
    final tab = tabs.activeTab;
    if (tab == null || !tab.isReader) {
      final listTab = tab ?? tabs.tabs.first;
      return LibraryPage(
        key: ValueKey('library-${listTab.id}'),
        tabId: listTab.id,
        tabSwitcher: tabSwitcher,
      );
    }
    return ReaderPage(
      key: ValueKey((tab.id, tab.item!.itemId, tab.contentHash)),
      tabId: tab.id,
      item: tab.item!,
      contentHash: tab.contentHash,
      initialLocation: tab.locationItemId == tab.item!.itemId
          ? tab.location
          : null,
      tabSwitcher: tabSwitcher,
    );
  }
}
