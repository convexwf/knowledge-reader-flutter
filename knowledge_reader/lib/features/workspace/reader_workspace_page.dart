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
  ConsumerState<ReaderWorkspacePage> createState() =>
      _ReaderWorkspacePageState();
}

class _ReaderWorkspacePageState extends ConsumerState<ReaderWorkspacePage> {
  bool _initialItemHandled = false;
  bool _showTabOverview = false;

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

  void _addTab({bool closeOverview = false}) {
    final notifier = ref.read(readerTabsProvider.notifier);
    final added = notifier.addTab();
    if (!added && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('最多 5 个标签页，请先关闭一个')));
      return;
    }
    if (closeOverview && mounted) setState(() => _showTabOverview = false);
    unawaited(notifier.persistNow().catchError((_) {}));
  }

  void _closeTab(ReaderTab tab) {
    final notifier = ref.read(readerTabsProvider.notifier);
    notifier.closeTab(tab.id);
    unawaited(notifier.persistNow().catchError((_) {}));
  }

  void _selectTab(String tabId) {
    ref.read(readerTabsProvider.notifier).selectTab(tabId);
    setState(() => _showTabOverview = false);
  }

  void _closeOverview() => setState(() => _showTabOverview = false);

  @override
  Widget build(BuildContext context) {
    final asyncTabs = ref.watch(readerTabsProvider);
    final tabs = asyncTabs.value;
    return PopScope(
      canPop: !_showTabOverview,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _showTabOverview) _closeOverview();
      },
      child: Scaffold(
        body: SafeArea(
          child: asyncTabs.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(child: Text('标签页加载失败：$error')),
            data: (tabs) => _showTabOverview
                ? _TabOverview(
                    tabs: tabs,
                    onSelect: _selectTab,
                    onAdd: () => _addTab(closeOverview: true),
                    onClose: _closeTab,
                    onBack: _closeOverview,
                  )
                : _activePage(tabs),
          ),
        ),
        bottomNavigationBar: tabs != null && !_showTabOverview
            ? _WorkspaceToolbar(
                tabCount: tabs.tabs.length,
                onShowTabs: () => setState(() => _showTabOverview = true),
                onAddTab: _addTab,
              )
            : null,
      ),
    );
  }

  Widget _activePage(ReaderTabsState tabs) {
    final tab = tabs.activeTab;
    if (tab == null || !tab.isReader) {
      final listTab = tab ?? tabs.tabs.first;
      return LibraryPage(
        key: ValueKey('library-${listTab.id}'),
        tabId: listTab.id,
      );
    }
    return ReaderPage(
      key: ValueKey('reader-${tab.id}'),
      tabId: tab.id,
      item: tab.item!,
      contentHash: tab.contentHash,
      initialLocation: tab.locationItemId == tab.item!.itemId
          ? tab.location
          : null,
    );
  }
}

class _WorkspaceToolbar extends StatelessWidget {
  const _WorkspaceToolbar({
    required this.tabCount,
    required this.onShowTabs,
    required this.onAddTab,
  });

  final int tabCount;
  final VoidCallback onShowTabs;
  final VoidCallback onAddTab;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: 56,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(top: BorderSide(color: colors.outlineVariant)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  key: const ValueKey('open-tab-overview'),
                  tooltip: '标签页',
                  onPressed: onShowTabs,
                  icon: Badge(
                    label: Text('$tabCount'),
                    child: const Icon(Icons.tab_outlined),
                  ),
                ),
                IconButton(
                  key: const ValueKey('add-reader-tab'),
                  tooltip: tabCount >= maxReaderTabs ? '最多 5 个标签页' : '新建标签页',
                  onPressed: onAddTab,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabOverview extends StatelessWidget {
  const _TabOverview({
    required this.tabs,
    required this.onSelect,
    required this.onAdd,
    required this.onClose,
    required this.onBack,
  });

  final ReaderTabsState tabs;
  final ValueChanged<String> onSelect;
  final VoidCallback onAdd;
  final ValueChanged<ReaderTab> onClose;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final canAdd = tabs.tabs.length < maxReaderTabs;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back),
          onPressed: onBack,
        ),
        title: Text('标签页 ${tabs.tabs.length}/$maxReaderTabs'),
      ),
      body: GridView.builder(
        key: const ValueKey('tab-overview-grid'),
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisExtent: 176,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        itemCount: tabs.tabs.length + (canAdd ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= tabs.tabs.length) return _NewTabCard(onTap: onAdd);
          final tab = tabs.tabs[index];
          return _ReaderTabCard(
            key: ValueKey('reader-tab-${tab.id}'),
            tab: tab,
            isActive: tab.id == tabs.activeTabId,
            onTap: () => onSelect(tab.id),
            onClose: () => onClose(tab),
          );
        },
      ),
    );
  }
}

class _ReaderTabCard extends StatelessWidget {
  const _ReaderTabCard({
    super.key,
    required this.tab,
    required this.isActive,
    required this.onTap,
    required this.onClose,
  });

  final ReaderTab tab;
  final bool isActive;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      color: isActive ? colors.secondaryContainer : colors.surfaceContainer,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    tab.isReader
                        ? Icons.menu_book_outlined
                        : Icons.library_books_outlined,
                    color: isActive
                        ? colors.onSecondaryContainer
                        : colors.onSurfaceVariant,
                  ),
                  const Spacer(),
                  if (isActive)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        '当前',
                        style: Theme.of(context).textTheme.labelSmall
                            ?.copyWith(color: colors.onSecondaryContainer),
                      ),
                    ),
                  IconButton(
                    key: ValueKey('close-reader-tab-${tab.id}'),
                    tooltip: '关闭标签页',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: onClose,
                  ),
                ],
              ),
              const Spacer(),
              Text(
                tab.isReader ? tab.label : '条目列表',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: isActive
                      ? colors.onSecondaryContainer
                      : colors.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tab.isReader ? '阅读器' : '知识库',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: isActive
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NewTabCard extends StatelessWidget {
  const _NewTabCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      color: colors.surfaceContainerLowest,
      child: InkWell(
        key: const ValueKey('new-tab-card'),
        onTap: onTap,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_circle_outline, size: 32, color: colors.primary),
              const SizedBox(height: 8),
              const Text('新建标签页'),
            ],
          ),
        ),
      ),
    );
  }
}
