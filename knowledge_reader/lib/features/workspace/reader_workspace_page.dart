import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers.dart';
import '../../application/reader_tabs.dart';
import '../library/library_page.dart';
import '../reader/reader_page.dart';

class ReaderWorkspacePage extends ConsumerStatefulWidget {
  const ReaderWorkspacePage({super.key, this.initialItemId});

  final String? initialItemId;

  @override
  ConsumerState<ReaderWorkspacePage> createState() => _ReaderWorkspacePageState();
}

class _ReaderWorkspacePageState extends ConsumerState<ReaderWorkspacePage> {
  bool _initialItemHandled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_initialize()));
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
    final item = ref.read(catalogProvider).value?.snapshot.items.where((entry) => entry.itemId == itemId).firstOrNull;
    if (item == null) return;
    final library = await ref.read(libraryIndexProvider.future);
    final local = library[itemId];
    if (local == null || !mounted) return;
    final tabs = await ref.read(readerTabsProvider.future);
    ref.read(readerTabsProvider.notifier).openItem(tabs.activeTabId, item, local.contentHash);
    _initialItemHandled = true;
  }

  void _addTab() {
    final added = ref.read(readerTabsProvider.notifier).addTab();
    if (!added && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('最多 5 个标签页，请先关闭一个')),
      );
      return;
    }
    unawaited(ref.read(readerTabsProvider.notifier).persistNow().catchError((_) {}));
  }

  void _closeTab(ReaderTab tab) {
    final notifier = ref.read(readerTabsProvider.notifier);
    notifier.closeTab(tab.id);
    unawaited(notifier.persistNow().catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    final asyncTabs = ref.watch(readerTabsProvider);
    return Scaffold(
      body: SafeArea(
        child: asyncTabs.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(child: Text('标签页加载失败：$error')),
          data: (tabs) => Column(
            children: [
              _TabStrip(
                tabs: tabs,
                onSelect: ref.read(readerTabsProvider.notifier).selectTab,
                onAdd: _addTab,
                onClose: _closeTab,
              ),
              const Divider(height: 1),
              Expanded(child: _activePage(tabs)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _activePage(ReaderTabsState tabs) {
    final tab = tabs.activeTab;
    if (tab == null || !tab.isReader) {
      final listTab = tab ?? tabs.tabs.first;
      return LibraryPage(key: ValueKey('library-${listTab.id}'), tabId: listTab.id);
    }
    return ReaderPage(
      key: ValueKey('reader-${tab.id}'),
      tabId: tab.id,
      item: tab.item!,
      contentHash: tab.contentHash,
      initialLocation: tab.locationItemId == tab.item!.itemId ? tab.location : null,
    );
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({required this.tabs, required this.onSelect, required this.onAdd, required this.onClose});

  final ReaderTabsState tabs;
  final ValueChanged<String> onSelect;
  final VoidCallback onAdd;
  final ValueChanged<ReaderTab> onClose;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              itemCount: tabs.tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final tab = tabs.tabs[index];
                final selected = tab.id == tabs.activeTabId;
                final colors = Theme.of(context).colorScheme;
                return Material(
                  color: selected ? colors.secondaryContainer : colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => onSelect(tab.id),
                    child: SizedBox(
                      width: 164,
                      child: Row(
                        children: [
                          const SizedBox(width: 10),
                          Icon(tab.isReader ? Icons.menu_book_outlined : Icons.library_books_outlined, size: 17),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(tab.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          IconButton(
                            tooltip: '关闭标签页',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 32, height: 36),
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () => onClose(tab),
                          ),
                          const SizedBox(width: 3),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            tooltip: tabs.tabs.length >= maxReaderTabs ? '最多 5 个标签页' : '新建标签页',
            onPressed: onAdd,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }
}
