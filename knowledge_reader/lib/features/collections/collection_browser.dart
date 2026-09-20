import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers.dart';
import '../../application/reader_content_providers.dart';
import '../../application/reader_tabs.dart';
import '../../data/remote/server_client.dart';
import '../../domain/model/catalog.dart';
import '../../domain/model/reader_content.dart';

Future<void> browseCollections(
  BuildContext context,
  WidgetRef ref, {
  required String tabId,
  String? currentItemId,
}) async {
  final snackbars = ScaffoldMessenger.of(context);
  final selected = await showModalBottomSheet<CatalogItem>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.85,
      child: _CollectionBrowser(currentItemId: currentItemId),
    ),
  );
  if (selected == null || !context.mounted) return;

  final tabs = ref.read(readerTabsProvider.notifier);
  final downloader = ref.read(downloadProvider.notifier);
  final local = (await ref.read(libraryIndexProvider.future))[selected.itemId];
  if (!context.mounted) return;
  if (local != null) {
    tabs.openItem(tabId, selected, local.contentHash);
    return;
  }
  snackbars.showSnackBar(SnackBar(content: Text('正在下载《${selected.title}》')));
  final installed = await downloader.download(selected);
  if (!context.mounted) return;
  if (installed != null) {
    snackbars.hideCurrentSnackBar();
    tabs.openItem(tabId, selected, installed.contentHash);
  } else {
    final reason = ref.read(downloadProvider)[selected.itemId]?.message;
    snackbars
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(reason ?? '下载失败，请重试')));
  }
}

class _CollectionBrowser extends ConsumerStatefulWidget {
  const _CollectionBrowser({this.currentItemId});

  final String? currentItemId;

  @override
  ConsumerState<_CollectionBrowser> createState() => _CollectionBrowserState();
}

class _CollectionBrowserState extends ConsumerState<_CollectionBrowser> {
  String? _collectionId;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(collectionsProvider);
    final current = widget.currentItemId;
    final collections = state.value
        ?.where(
          (entry) =>
              current == null ||
              entry.members.any((member) => member.itemId == current),
        )
        .toList();
    final selected = collections
        ?.where(
          (entry) =>
              entry.id == _collectionId ||
              collections.length == 1 && current != null,
        )
        .firstOrNull;

    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: _collectionId != null
            ? BackButton(onPressed: () => setState(() => _collectionId = null))
            : IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
        title: Text(selected?.title ?? '合集'),
        actions: [
          IconButton(
            tooltip: '刷新合集',
            onPressed: state.isLoading
                ? null
                : () => ref.invalidate(collectionsProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Text(error is ServerException ? error.message : '无法加载合集'),
        ),
        data: (_) {
          if (selected != null) return _members(selected);
          final rows = collections ?? const [];
          if (rows.isEmpty) {
            return Center(child: Text(current == null ? '暂无合集' : '本文不属于任何合集'));
          }
          return ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: rows.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final entry = rows[index];
              return ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                tileColor: colors.surfaceContainerLow,
                leading: Icon(
                  Icons.collections_bookmark_outlined,
                  color: colors.primary,
                ),
                title: Text(entry.title),
                subtitle: Text('${entry.members.length} 篇'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() => _collectionId = entry.id),
              );
            },
          );
        },
      ),
    );
  }

  Widget _members(ReaderCollection collection) {
    final items = {
      for (final item
          in ref.watch(catalogProvider).value?.snapshot.items ??
              const <CatalogItem>[])
        item.itemId: item,
    };
    final current = widget.currentItemId;
    final members = collection.members;
    final currentIndex = members.indexWhere(
      (member) => member.itemId == current,
    );
    final readable = members
        .where((member) => items[member.itemId]?.isParsed == true)
        .toList();
    final readableIndex = readable.indexWhere(
      (member) => member.itemId == current,
    );
    final theme = Theme.of(context);
    return Column(
      children: [
        if (currentIndex >= 0)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(
              '第 ${currentIndex + 1} / ${members.length} 篇',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (currentIndex >= 0 && readableIndex >= 0)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              OutlinedButton(
                onPressed: readableIndex > 0
                    ? () => Navigator.pop(
                        context,
                        items[readable[readableIndex - 1].itemId],
                      )
                    : null,
                child: const Text('上一篇'),
              ),
              OutlinedButton(
                onPressed: readableIndex + 1 < readable.length
                    ? () => Navigator.pop(
                        context,
                        items[readable[readableIndex + 1].itemId],
                      )
                    : null,
                child: const Text('下一篇'),
              ),
            ],
          ),
        Expanded(
          child: members.isEmpty
              ? const Center(child: Text('合集为空'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  itemCount: members.length,
                  itemBuilder: (context, index) {
                    final member = members[index];
                    final item = items[member.itemId];
                    final isCurrent = member.itemId == current;
                    return Padding(
                      padding: EdgeInsets.only(
                        left: member.depth.clamp(0, 4) * 12.0,
                        bottom: 4,
                      ),
                      child: ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        selectedTileColor: theme.colorScheme.secondaryContainer,
                        selectedColor: theme.colorScheme.onSecondaryContainer,
                        selected: isCurrent,
                        title: Text(item?.title ?? '目录中暂无此条目'),
                        subtitle: isCurrent ? const Text('正在阅读') : null,
                        enabled: item?.isParsed == true,
                        onTap: isCurrent || item?.isParsed != true
                            ? null
                            : () => Navigator.pop(context, item),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
