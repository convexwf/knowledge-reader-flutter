import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/providers.dart';
import '../../application/reader_tabs.dart';
import '../../data/local/library_store.dart';
import '../../data/remote/server_client.dart';
import '../../domain/model/catalog.dart';
import '../collections/collection_browser.dart';

/// How a catalog entry relates to what is stored on this device.
enum LocalContentState { notDownloaded, upToDate, needsUpdate }

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key, required this.tabId, this.tabSwitcher});

  final String tabId;
  final Widget? tabSwitcher;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(catalogProvider);
    final library = ref.watch(libraryIndexProvider).value ?? const {};
    final progress = ref.watch(progressProvider).value ?? const {};
    final downloads = ref.watch(downloadProvider);
    final isSyncing = catalog.value?.isSyncing ?? false;

    // A fresh catalog may have removed local packages; refresh the local index
    // and tell the user instead of letting rows silently disappear.
    ref.listen(catalogProvider, (previous, next) {
      final state = next.value;
      if (state == null || state.prunedCount == 0) return;
      ref.read(libraryIndexProvider.notifier).refresh();
      ref.read(progressProvider.notifier).refresh();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已清理 ${state.prunedCount} 个服务端已删除的条目')),
      );
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('知识库'),
        actions: [
          IconButton(
            tooltip: '合集',
            icon: const Icon(Icons.collections_bookmark_outlined),
            onPressed: () =>
                browseCollections(context, ref, tabId: widget.tabId),
          ),
          IconButton(
            tooltip: '同步目录',
            icon: isSyncing
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
            onPressed: isSyncing ? null : () => _sync(context, ref),
          ),
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.push('/settings'),
          ),
          if (widget.tabSwitcher != null) widget.tabSwitcher!,
        ],
      ),
      body: catalog.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            _message(context, ref, _friendlyError(error), isError: true),
        data: (state) {
          if (!state.hasSnapshot) {
            final Widget content = state.isSyncing || state.syncError == null
                ? const Center(child: CircularProgressIndicator())
                : _message(
                    context,
                    ref,
                    state.syncError!,
                    isError: state.syncError == '尚未配置服务器',
                    buttonText: state.syncError == '尚未配置服务器' ? null : '重试',
                  );
            return Column(
              children: [
                if (state.isOffline) _offlineIndicator(context),
                Expanded(child: content),
              ],
            );
          }
          final items = state.snapshot.items;
          CatalogItem? recent;
          ReadingProgress? recentProgress;
          for (final item in items) {
            final reading = progress[item.itemId];
            if (!library.containsKey(item.itemId) ||
                reading?.sectionId == null ||
                reading!.fraction == 1) {
              continue;
            }
            if (recentProgress == null ||
                reading.updatedAt.isAfter(recentProgress.updatedAt)) {
              recent = item;
              recentProgress = reading;
            }
          }
          final continueItem = recent;
          return Column(
            children: [
              if (state.isOffline) _offlineIndicator(context),
              Expanded(
                child: items.isEmpty
                    ? _message(context, ref, '目录为空，先同步一次')
                    : RefreshIndicator(
                        onRefresh: () => _sync(context, ref),
                        child: ListView.builder(
                          key: PageStorageKey<String>(
                            'library-${widget.tabId}',
                          ),
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(
                            _shelfMargin(context),
                            14,
                            _shelfMargin(context),
                            24,
                          ),
                          itemCount:
                              items.length + (continueItem == null ? 1 : 2),
                          itemBuilder: (context, index) {
                            if (continueItem != null && index == 0) {
                              return _continueReading(
                                continueItem,
                                library[continueItem.itemId]!,
                                recentProgress!,
                              );
                            }
                            final row = index - (continueItem == null ? 1 : 2);
                            if (row < 0) {
                              return _shelfHeader(context, items.length);
                            }
                            final item = items[row];
                            return _tile(
                              context,
                              ref,
                              item,
                              library[item.itemId],
                              progress[item.itemId],
                              downloads[item.itemId],
                              first: row == 0,
                              last: row == items.length - 1,
                            );
                          },
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  double _shelfMargin(BuildContext context) =>
      ((MediaQuery.sizeOf(context).width - 780) / 2).clamp(
        16.0,
        double.infinity,
      );

  Widget _shelfHeader(BuildContext context, int count) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 12),
      child: Row(
        children: [
          Expanded(child: Text('全部条目', style: theme.textTheme.titleMedium)),
          Text(
            '$count 篇',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _offlineIndicator(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _shelfMargin(context),
        4,
        _shelfMargin(context),
        2,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 17,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Flexible(child: Text('离线', style: theme.textTheme.labelMedium)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _continueReading(
    CatalogItem item,
    LocalItemState local,
    ReadingProgress reading,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const radius = BorderRadius.all(Radius.circular(20));
    final foreground = colors.onPrimaryContainer;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Material(
        color: colors.primaryContainer,
        shape: RoundedRectangleBorder(borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(ref, item, local),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 15, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 18,
                      color: foreground,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '继续阅读',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: foreground,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 20,
                      color: foreground,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  item.title.isEmpty ? item.itemId : item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: foreground,
                    height: 1.25,
                  ),
                ),
                if (reading.fraction case final fraction?) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: LinearProgressIndicator(
                          value: fraction,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(8),
                          color: foreground,
                          backgroundColor: foreground.withValues(alpha: 0.17),
                          semanticsLabel: '文章阅读进度',
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        '${(fraction * 100).round()}%',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: foreground,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    WidgetRef ref,
    CatalogItem item,
    LocalItemState? local,
    ReadingProgress? reading,
    DownloadState? download, {
    required bool first,
    required bool last,
  }) {
    final state = _localState(item, local);
    final active = download?.isActive ?? false;
    final failed = download?.hasFailed ?? false;

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progressText = _progressText(reading);
    final installing = download?.phase == DownloadPhase.installing;
    final radius = BorderRadius.vertical(
      top: first ? const Radius.circular(16) : Radius.zero,
      bottom: last ? const Radius.circular(16) : Radius.zero,
    );

    return Material(
      color: colors.surfaceContainerLowest,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => _open(ref, item, local),
            onLongPress: () => _showActions(context, ref, item, local),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 11, 6, 11),
              child: Row(
                children: [
                  _sourceIcon(item, colors),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title.isEmpty ? item.itemId : item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [item.sourceLabel, ?progressText].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 4),
                        if (active) ...[
                          LinearProgressIndicator(
                            value: installing ? null : download?.progress,
                            minHeight: 3,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            installing ? '正在解压并校验…' : '正在下载…',
                            style: theme.textTheme.labelSmall,
                          ),
                        ] else if (failed)
                          Text(
                            download?.message ?? '下载失败',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.error,
                            ),
                          )
                        else
                          _StateChip(state: state),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 48,
                    child: Center(child: _trailing(ref, item, state, download)),
                  ),
                ],
              ),
            ),
          ),
          if (!last) const Divider(height: 1, indent: 62, endIndent: 12),
        ],
      ),
    );
  }

  Widget _sourceIcon(CatalogItem item, ColorScheme colors) {
    final icon = switch (item.sourceType.toLowerCase()) {
      'epub' => Icons.menu_book_outlined,
      'pdf' => Icons.picture_as_pdf_outlined,
      _ => Icons.article_outlined,
    };
    return Container(
      height: 38,
      width: 38,
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: colors.primary, size: 19),
    );
  }

  /// Syncs the catalog, waits for the local reconciliation to finish and tells
  /// the user when server-side deletions removed local packages.
  Future<void> _sync(BuildContext context, WidgetRef ref) async {
    await ref.read(catalogProvider.future);
    await ref.read(catalogProvider.notifier).sync();
    await ref.read(libraryIndexProvider.notifier).refresh();
    await ref.read(progressProvider.notifier).refresh();
  }

  Widget _trailing(
    WidgetRef ref,
    CatalogItem item,
    LocalContentState state,
    DownloadState? download,
  ) {
    if (download?.phase == DownloadPhase.downloading) {
      return IconButton(
        tooltip: '取消下载',
        icon: const Icon(Icons.close),
        onPressed: () =>
            ref.read(downloadProvider.notifier).cancel(item.itemId),
      );
    }
    if (download?.phase == DownloadPhase.installing) {
      return const Padding(
        padding: EdgeInsets.all(14),
        child: SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (download?.hasFailed ?? false) {
      return IconButton(
        tooltip: '下载失败，点击重试',
        icon: const Icon(Icons.refresh, color: Colors.redAccent),
        onPressed: () => ref.read(downloadProvider.notifier).download(item),
      );
    }
    switch (state) {
      case LocalContentState.upToDate:
        return Tooltip(
          message: '本机已缓存，可离线阅读',
          child: Icon(
            Icons.offline_pin_outlined,
            size: 21,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
      case LocalContentState.needsUpdate:
        return IconButton(
          tooltip: '内容已更新，点击下载新版本',
          icon: Icon(
            Icons.sync_problem,
            color: Theme.of(context).colorScheme.primary,
          ),
          onPressed: () => ref.read(downloadProvider.notifier).download(item),
        );
      case LocalContentState.notDownloaded:
        return IconButton(
          tooltip: '下载离线包',
          icon: const Icon(Icons.download_outlined),
          onPressed: () => ref.read(downloadProvider.notifier).download(item),
        );
    }
  }

  Future<void> _open(
    WidgetRef ref,
    CatalogItem item,
    LocalItemState? local,
  ) async {
    final tabs = ref.read(readerTabsProvider.notifier);
    if (local != null) {
      tabs.openItem(widget.tabId, item, local.contentHash);
      return;
    }
    final download = ref.read(downloadProvider.notifier);
    final installed = await download.download(item);
    if (installed == null) return; // 失败时行内已经显示原因
    tabs.openItem(widget.tabId, item, installed.contentHash);
  }

  Future<void> _showActions(
    BuildContext context,
    WidgetRef ref,
    CatalogItem item,
    LocalItemState? local,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final tabs = ref.read(readerTabsProvider.notifier);
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('打开'),
              subtitle: local == null ? const Text('需要先下载离线包') : null,
              enabled: local != null,
              onTap: () {
                Navigator.of(sheetContext).pop();
                final hash = local?.contentHash;
                if (hash != null) tabs.openItem(widget.tabId, item, hash);
              },
            ),
            ListTile(
              leading: const Icon(Icons.refresh),
              title: Text(local == null ? '下载离线包' : '重新下载'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                ref.read(downloadProvider.notifier).download(item);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除离线包'),
              enabled: local != null && !tabs.isItemOpen(item.itemId),
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final store = await ref.read(libraryStoreProvider.future);
                await store.removeItem(item.itemId);
                ref.invalidate(libraryIndexProvider);
              },
            ),
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('复制链接'),
              enabled: item.sourceUrl != null,
              onTap: () async {
                Navigator.of(sheetContext).pop();
                await Clipboard.setData(ClipboardData(text: item.sourceUrl!));
                messenger.showSnackBar(const SnackBar(content: Text('链接已复制')));
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('详情'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _showDetails(context, item, local);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showDetails(
    BuildContext context,
    CatalogItem item,
    LocalItemState? local,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('条目详情'),
        content: SingleChildScrollView(
          child: Text(
            [
              '标题：${item.title}',
              '来源：${item.sourceUrl ?? item.sourceType}',
              'itemId：${item.itemId}',
              'docId：${item.docId ?? '—'}',
              '服务端指纹：${item.contentHash ?? '—'}',
              '本地指纹：${local?.contentHash ?? '未下载'}',
              '包大小：${item.packageBytes == null ? '—' : _formatBytes(item.packageBytes!)}',
              if (item.sectionCount != null) '小节：${item.sectionCount}',
              '更新时间：${_formatDate(item.parsedAt ?? item.updatedAt)}',
            ].join('\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _message(
    BuildContext context,
    WidgetRef ref,
    String text, {
    bool isError = false,
    String? buttonText,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: isError ? Colors.redAccent : null),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: () => isError
                  ? context.push('/settings/server')
                  : ref.read(catalogProvider.notifier).sync(),
              child: Text(buttonText ?? (isError ? '配置服务器' : '同步目录')),
            ),
          ],
        ),
      ),
    );
  }
}

LocalContentState _localState(CatalogItem item, LocalItemState? local) {
  if (local == null) return LocalContentState.notDownloaded;
  if (item.contentHash != null && local.contentHash != item.contentHash) {
    return LocalContentState.needsUpdate;
  }
  return LocalContentState.upToDate;
}

class _StateChip extends StatelessWidget {
  const _StateChip({required this.state});

  final LocalContentState state;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (label, color) = switch (state) {
      LocalContentState.upToDate => ('本机已缓存', colors.onSurfaceVariant),
      LocalContentState.needsUpdate => ('需更新', colors.primary),
      LocalContentState.notDownloaded => ('未下载', colors.onSurfaceVariant),
    };
    return Text(
      label,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
    );
  }
}

String? _progressText(ReadingProgress? progress) {
  final fraction = progress?.fraction;
  if (fraction == null || fraction < 0.01) return null;
  final percent = (fraction * 100).clamp(1, 100).round();
  final when = progress == null
      ? ''
      : ' · ${_formatRelative(progress.updatedAt)}';
  return '读到 $percent%$when';
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    final megabytes = bytes / (1024 * 1024);
    final text = megabytes >= 10 || megabytes == megabytes.roundToDouble()
        ? megabytes.round().toString()
        : megabytes.toStringAsFixed(1);
    return '$text MB';
  }
  return '${(bytes / 1024).round()} KB';
}

String _formatRelative(DateTime value) {
  final diff = DateTime.now().toUtc().difference(value);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  return _formatDate(value);
}

String _formatDate(DateTime value) {
  final local = value.toLocal();
  String two(int number) => number < 10 ? '0$number' : '$number';
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

/// Surfaces the server's own message instead of the raw exception string.
String _friendlyError(Object error) {
  if (error is ServerException) return error.message;
  return '$error';
}
