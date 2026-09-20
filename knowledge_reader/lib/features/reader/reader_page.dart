import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme.dart';
import '../../application/providers.dart';
import '../../application/reader_content_providers.dart';
import '../../application/reader_tabs.dart';
import '../../data/local/library_store.dart';
import '../../data/remote/server_client.dart';
import '../../domain/model/catalog.dart';
import '../../domain/model/document.dart';
import '../../domain/model/reader_content.dart';
import '../collections/collection_browser.dart';
import '../settings/reading_preferences_controls.dart';
import 'inline_text.dart';
import 'reader_annotations.dart';
import 'reader_outline_drawer.dart';
import 'section_widgets.dart';

class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({
    super.key,
    required this.tabId,
    required this.item,
    this.tabSwitcher,
    this.contentHash,
    this.initialLocation,
  });

  final String tabId;
  final CatalogItem item;
  final Widget? tabSwitcher;
  final String? contentHash;
  final ReaderLocation? initialLocation;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage> {
  final _itemScrollController = ItemScrollController();
  final _positionsListener = ItemPositionsListener.create();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  Timer? _progressTimer;
  Timer? _locationTimer;
  ReaderLocation? _pendingLocation;
  ReaderState? _currentReaderState;
  late final ReaderNotifier _readerNotifier;
  late final ReaderTabsNotifier _readerTabsNotifier;
  bool _hasUserInteractedWithPosition = false;
  bool _isShowingProgressConflict = false;
  bool _showReaderControls = false;
  String? _translationLanguage;
  int? _tapPointer;
  Offset? _tapStartPosition;
  Duration? _tapStartTime;
  bool _tapBecameScroll = false;

  @override
  void initState() {
    super.initState();
    _readerNotifier = ref.read(readerProvider.notifier);
    _readerTabsNotifier = ref.read(readerTabsProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openItem());
    _positionsListener.itemPositions.addListener(_scheduleProgressSave);
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    _locationTimer?.cancel();
    unawaited(_saveProgress());
    final pendingLocation = _pendingLocation;
    if (pendingLocation != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _readerTabsNotifier.updateLocation(
          widget.tabId,
          widget.item.itemId,
          pendingLocation,
        );
      });
    }
    _positionsListener.itemPositions.removeListener(_scheduleProgressSave);
    super.dispose();
  }

  Future<void> _openItem() async {
    if (!mounted) return;
    await ref
        .read(readerProvider.notifier)
        .open(widget.item, contentHash: widget.contentHash);
  }

  void _noteReaderPositionInteraction() {
    if (_hasUserInteractedWithPosition) return;
    _hasUserInteractedWithPosition = true;
    ref.read(readerProvider.notifier).noteReaderPositionInteraction();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_tapPointer != null) return;
    _tapPointer = event.pointer;
    _tapStartPosition = event.position;
    _tapStartTime = event.timeStamp;
    _tapBecameScroll = false;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _tapPointer || _tapBecameScroll) return;
    final start = _tapStartPosition;
    if (start != null && (event.position - start).distance > kTouchSlop) {
      _tapBecameScroll = true;
      _setReaderControlsVisible(false);
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _tapPointer) return;
    final started = _tapStartTime;
    if (!_tapBecameScroll &&
        started != null &&
        event.timeStamp - started < kLongPressTimeout) {
      _setReaderControlsVisible(!_showReaderControls);
    }
    _resetTapTracking();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _tapPointer) _resetTapTracking();
  }

  void _resetTapTracking() {
    _tapPointer = null;
    _tapStartPosition = null;
    _tapStartTime = null;
    _tapBecameScroll = false;
  }

  void _setReaderControlsVisible(bool visible) {
    if (!mounted || _showReaderControls == visible) return;
    setState(() => _showReaderControls = visible);
  }

  void _scheduleProgressSave() {
    _progressTimer?.cancel();
    final state = ref.read(readerProvider).value;
    final document = state?.document;
    final positions = _positionsListener.itemPositions.value;
    if (state?.item.itemId == widget.item.itemId &&
        document != null &&
        positions.isNotEmpty) {
      final first = positions.reduce((a, b) => a.index <= b.index ? a : b);
      final sectionIndex = first.index - 1;
      final sectionId = sectionIndex < 0
          ? null
          : document.sections[sectionIndex].sectionId ??
                document.sections[sectionIndex].anchorId;
      _pendingLocation = ReaderLocation(
        sectionIndex: sectionIndex,
        sectionId: sectionId,
        alignment: first.itemLeadingEdge.clamp(0, 1).toDouble(),
      );
      _locationTimer ??= Timer(
        const Duration(milliseconds: 250),
        _commitPendingLocation,
      );
    }
    _progressTimer = Timer(const Duration(seconds: 2), _saveProgress);
  }

  Future<void> _saveProgress() async {
    final state = _currentReaderState;
    final document = state?.document;
    if (state?.item.itemId != widget.item.itemId || document == null) return;
    final positions = _positionsListener.itemPositions.value;
    if (positions.isEmpty) return;
    final first = positions.reduce((a, b) => a.index <= b.index ? a : b);
    final sectionIndex = first.index - 1;
    if (sectionIndex < 0 || sectionIndex >= document.sections.length) return;
    final section = document.sections[sectionIndex];
    final sectionId =
        section.sectionId ?? section.anchorId ?? 'index-$sectionIndex';
    try {
      final conflict = await _readerNotifier.saveProgress(
        widget.item.itemId,
        state!.sessionId,
        sectionId,
        first.itemLeadingEdge.clamp(0, 1).toDouble(),
        sectionIndex: sectionIndex,
        sectionCount: document.sections.length,
      );
      if (conflict != null && mounted) await _showProgressConflict(conflict);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('阅读进度保存失败')));
      }
    }
  }

  Future<void> _showProgressConflict(ReaderProgressConflict conflict) async {
    if (_isShowingProgressConflict) return;
    _isShowingProgressConflict = true;
    try {
      final keepLocal = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('阅读进度冲突'),
          content: Text(
            '本机位置：${_positionLabel(conflict.localProgress.sectionId)}\n'
            '服务器位置：${_positionLabel(conflict.remoteProgress?.sectionId)}\n\n'
            '选择要继续使用的位置。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('采用服务器位置'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('保留本机位置'),
            ),
          ],
        ),
      );
      if (keepLocal == null || !mounted) return;
      final nextConflict = await ref
          .read(readerProvider.notifier)
          .resolveProgressConflict(conflict, keepLocal: keepLocal);
      if (nextConflict != null && mounted) {
        _isShowingProgressConflict = false;
        await _showProgressConflict(nextConflict);
      } else if (!keepLocal && mounted) {
        _scrollToSection(conflict.remoteProgress?.sectionId);
      }
    } on ServerException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      _isShowingProgressConflict = false;
    }
  }

  String _positionLabel(String? sectionId) {
    if (sectionId == null) return '文档开头';
    final readerState = ref.read(readerProvider).value;
    final outlineEntry = readerState?.outline?.entries
        .where((entry) => entry.target == sectionId)
        .firstOrNull;
    if (outlineEntry != null) return '${outlineEntry.title}（$sectionId）';
    final section = readerState?.document?.sections
        .where(
          (entry) =>
              entry.sectionId == sectionId || entry.anchorId == sectionId,
        )
        .firstOrNull;
    final title = section?.content?.trim();
    if (title == null || title.isEmpty) return sectionId;
    final shortTitle = title.length > 48 ? '${title.substring(0, 48)}…' : title;
    return '$shortTitle（$sectionId）';
  }

  void _scrollToSection(String? sectionId) {
    final document = ref.read(readerProvider).value?.document;
    if (document == null) return;
    final sectionIndex = sectionId == null
        ? -1
        : document.sections.indexWhere(
            (section) =>
                section.sectionId == sectionId || section.anchorId == sectionId,
          );
    final listIndex = sectionIndex < 0 ? 0 : sectionIndex + 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_itemScrollController.isAttached) return;
      _itemScrollController.scrollTo(
        index: listIndex,
        duration: const Duration(milliseconds: 260),
      );
    });
  }

  void _returnToLibrary() {
    _progressTimer?.cancel();
    _commitPendingLocation();
    final tabs = _readerTabsNotifier;
    tabs.showLibrary(widget.tabId);
    unawaited(tabs.persistNow().catchError((_) {}));
  }

  void _commitPendingLocation() {
    _locationTimer?.cancel();
    _locationTimer = null;
    final location = _pendingLocation;
    _pendingLocation = null;
    if (location == null) return;
    _readerTabsNotifier.updateLocation(
      widget.tabId,
      widget.item.itemId,
      location,
    );
  }

  void _showAnnotations(KnowledgeDocument document, {String? sectionId}) {
    final visible =
        _positionsListener.itemPositions.value
            .map((position) => position.index - 1)
            .where((index) => index >= 0 && index < document.sections.length)
            .toList()
          ..sort();
    final section = document.sections.elementAtOrNull(visible.firstOrNull ?? 0);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.85,
        child: ReaderAnnotationsSheet(
          itemId: widget.item.itemId,
          docId: document.docId,
          currentSectionId: sectionId ?? section?.sectionId,
          focusSectionId: sectionId,
          onJump: (id) {
            if (!mounted) return;
            _noteReaderPositionInteraction();
            _scrollToSection(id);
          },
        ),
      ),
    );
  }

  Future<void> _chooseTranslation() async {
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('译文语言'),
        children: [
          for (final entry in const {
            '': '仅显示原文',
            'zh-CN': '简体中文',
            'zh-TW': '繁體中文',
            'en': 'English',
            'ja': '日本語',
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, entry.key),
              child: Text(entry.value),
            ),
        ],
      ),
    );
    if (mounted && result != null) {
      setState(() => _translationLanguage = result.isEmpty ? null : result);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<ReaderState?>>(readerProvider, (previous, next) {
      final previousState = previous?.value;
      final nextState = next.value;
      final conflict = nextState?.progressConflict;
      if (nextState?.item.itemId == widget.item.itemId &&
          conflict != null &&
          conflict.localProgress.itemId == widget.item.itemId &&
          previousState?.progressConflict != conflict) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_showProgressConflict(conflict));
        });
      }

      if (previousState?.document != null &&
          previousState?.item.itemId == widget.item.itemId &&
          previousState?.progressConflict == null &&
          nextState?.item.itemId == widget.item.itemId &&
          nextState?.document?.docId == previousState?.document?.docId &&
          nextState?.item.itemId == previousState?.item.itemId &&
          nextState?.progress?.sectionId !=
              previousState?.progress?.sectionId &&
          !_hasUserInteractedWithPosition) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_hasUserInteractedWithPosition) {
            _scrollToSection(nextState?.progress?.sectionId);
          }
        });
      }
    });
    final preferences =
        ref.watch(preferencesProvider).value ?? const ReaderPreferences();
    final state = ref.watch(readerProvider);
    final readerState = state.value;
    final currentReaderState = readerState?.item.itemId == widget.item.itemId
        ? readerState
        : null;
    _currentReaderState = currentReaderState;
    final theme = preferences.theme;
    final baseStyle = TextStyle(
      color: theme.foreground,
      fontSize: 17 * preferences.fontScale,
      height: preferences.lineHeight,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _returnToLibrary();
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: theme.background,
        endDrawer:
            currentReaderState?.document == null ||
                currentReaderState?.outline == null
            ? null
            : ReaderOutlineDrawer(
                document: currentReaderState!.document!,
                outline: currentReaderState.outline!,
                readerTheme: theme,
                onSelect: (index) {
                  _noteReaderPositionInteraction();
                  Navigator.of(context).pop();
                  _itemScrollController.scrollTo(
                    index: index,
                    duration: const Duration(milliseconds: 260),
                  );
                },
              ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handlePointerDown,
              onPointerMove: _handlePointerMove,
              onPointerUp: _handlePointerUp,
              onPointerCancel: _handlePointerCancel,
              child: switch (state) {
                AsyncLoading() => const Center(
                  child: CircularProgressIndicator(),
                ),
                AsyncError(:final error) => _message('加载失败：$error'),
                _ when currentReaderState == null => const Center(
                  child: CircularProgressIndicator(),
                ),
                _ when currentReaderState.document == null => _message(
                  currentReaderState.warning ?? '没有可显示的内容',
                ),
                _ => _document(currentReaderState, baseStyle, preferences),
              },
            ),
            if (_showReaderControls) ...[
              Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: AppBar(
                    primary: false,
                    automaticallyImplyLeading: false,
                    leading: IconButton(
                      tooltip: '返回列表',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: _returnToLibrary,
                    ),
                    title: Text(
                      currentReaderState?.item.title ?? widget.item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    actions: [?widget.tabSwitcher],
                  ),
                ),
              ),
              if (currentReaderState?.document case final document?)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: _readerTools(
                    document,
                    hasOutline: currentReaderState!.outline != null,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _readerTools(KnowledgeDocument document, {required bool hasOutline}) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Material(
          color: colors.surfaceContainerLowest,
          elevation: 4,
          shadowColor: Colors.black.withValues(alpha: 0.16),
          shape: RoundedRectangleBorder(
            side: BorderSide(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
            child: Row(
              children: [
                _tool(
                  '目录',
                  Icons.list_alt,
                  hasOutline
                      ? () => _scaffoldKey.currentState?.openEndDrawer()
                      : null,
                ),
                _tool(
                  '译文',
                  Icons.translate_outlined,
                  _chooseTranslation,
                  active: _translationLanguage != null,
                ),
                _tool(
                  '标注',
                  Icons.edit_note_outlined,
                  () => _showAnnotations(document),
                ),
                _tool(
                  '合集',
                  Icons.collections_bookmark_outlined,
                  () => browseCollections(
                    context,
                    ref,
                    tabId: widget.tabId,
                    currentItemId: widget.item.itemId,
                  ),
                ),
                _tool(
                  '排版',
                  Icons.format_size,
                  () => _showReadingAppearance(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tool(
    String label,
    IconData icon,
    VoidCallback? action, {
    bool active = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: TextButton(
          onPressed: action,
          style: TextButton.styleFrom(
            foregroundColor: active
                ? colors.onPrimaryContainer
                : colors.onSurfaceVariant,
            backgroundColor: active ? colors.primaryContainer : null,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22),
              const SizedBox(height: 2),
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _document(
    ReaderState state,
    TextStyle baseStyle,
    ReaderPreferences preferences,
  ) {
    final document = state.document!;
    final resolver = _assetResolver(state);
    final marksBySection = <String, List<ReaderAnnotation>>{};
    final marks =
        ref.watch(annotationsProvider(document.docId)).value ??
        const <ReaderAnnotation>[];
    for (final mark in marks) {
      if (!mark.orphaned) (marksBySection[mark.sectionId] ??= []).add(mark);
    }
    final language = _translationLanguage;
    final translationKey = language == null
        ? null
        : (docId: document.docId, language: language);
    final translation = translationKey == null
        ? null
        : ref.watch(translationProvider(translationKey));
    final byAnchor =
        translation?.value?.byAnchor ?? const <String, List<TranslationPart>>{};
    final translationVisible =
        byAnchor.isNotEmpty &&
        document.sections.indexed.any(
          (entry) => byAnchor.containsKey(
            ReaderTranslation.sectionKey(entry.$2, entry.$1),
          ),
        );
    final savedLocation = widget.initialLocation;
    final restoreIndex = _restoreLocationIndex(
      document,
      state.progress,
      savedLocation,
    );

    return Column(
      children: [
        if (translationKey != null && !translationVisible)
          ListTile(
            dense: true,
            title: Text(
              translation!.isLoading
                  ? '正在加载译文…'
                  : translation.hasError
                  ? '译文加载失败'
                  : '暂无此语言的译文',
              style: baseStyle.copyWith(fontSize: 13),
            ),
            trailing: translation.hasError
                ? TextButton(
                    onPressed: () =>
                        ref.invalidate(translationProvider(translationKey)),
                    child: const Text('重试'),
                  )
                : IconButton(
                    tooltip: '关闭译文',
                    onPressed: () =>
                        setState(() => _translationLanguage = null),
                    icon: const Icon(Icons.close),
                  ),
          ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is UserScrollNotification &&
                  notification.direction != ScrollDirection.idle) {
                _noteReaderPositionInteraction();
                _setReaderControlsVisible(false);
              }
              return false;
            },
            child: ScrollablePositionedList.builder(
              itemScrollController: _itemScrollController,
              itemPositionsListener: _positionsListener,
              initialScrollIndex: restoreIndex,
              initialAlignment: savedLocation?.alignment ?? 0,
              padding: EdgeInsets.fromLTRB(
                _readingMargin(context),
                20,
                _readingMargin(context),
                88,
              ),
              itemCount: document.sections.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) return _header(document, baseStyle, state);
                final section = document.sections[index - 1];
                final sectionId = section.sectionId;
                final sectionMarks =
                    marksBySection[sectionId] ?? const <ReaderAnnotation>[];
                final source = SectionView(
                  section: section,
                  baseStyle: baseStyle,
                  headingIndex: index,
                  onLinkTap: _openLink,
                  assetPathResolver: resolver,
                  darkDiagrams: preferences.theme == ReaderTheme.dark,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (sectionId == null)
                      source
                    else
                      ReaderHighlights(
                        background: preferences.theme.annotationBackground,
                        quotes: sectionMarks
                            .map((mark) => mark.quote)
                            .nonNulls
                            .toList(),
                        child: AnnotationSelection(
                          onMark: (type, quote) => createReaderAnnotation(
                            this.context,
                            ref,
                            itemId: widget.item.itemId,
                            docId: document.docId,
                            sectionId: sectionId,
                            type: type,
                            quote: quote,
                          ),
                          child: source,
                        ),
                      ),
                    if (sectionMarks.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () =>
                              _showAnnotations(document, sectionId: sectionId),
                          icon: const Icon(Icons.edit_note),
                          label: Text(
                            sectionMarks
                                .map((mark) => annotationLabel(mark.type))
                                .toSet()
                                .join(' · '),
                          ),
                        ),
                      ),
                    for (final part
                        in byAnchor[ReaderTranslation.sectionKey(
                              section,
                              index - 1,
                            )] ??
                            const <TranslationPart>[])
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              color: baseStyle.color!.withValues(alpha: 0.25),
                              width: 2,
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.only(
                            left: 14,
                            right: 12,
                            top: 10,
                            bottom: 12,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                part.stale ? '译文 · 原文已更新' : '译文',
                                style: baseStyle.copyWith(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              for (final block in part.blocks)
                                SectionView(
                                  section: block,
                                  baseStyle: baseStyle,
                                  headingIndex: index,
                                  onLinkTap: _openLink,
                                  assetPathResolver: resolver,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  int _restoreIndex(KnowledgeDocument document, ReadingProgress? progress) {
    final sectionId = progress?.sectionId;
    if (sectionId == null) return 0;
    final index = document.sections.indexWhere(
      (section) =>
          section.sectionId == sectionId || section.anchorId == sectionId,
    );
    return index < 0 ? 0 : index + 1;
  }

  int _restoreLocationIndex(
    KnowledgeDocument document,
    ReadingProgress? progress,
    ReaderLocation? location,
  ) {
    if (location == null) return _restoreIndex(document, progress);
    final sectionId = location.sectionId;
    if (sectionId != null) {
      final index = document.sections.indexWhere(
        (section) =>
            section.sectionId == sectionId || section.anchorId == sectionId,
      );
      if (index >= 0) return index + 1;
      return _restoreIndex(document, progress);
    }
    return (location.sectionIndex + 1)
        .clamp(0, document.sections.length)
        .toInt();
  }

  AssetPathResolver _assetResolver(ReaderState state) {
    final itemId = state.item.itemId;
    final contentHash =
        state.contentHash ??
        (ref.read(libraryIndexProvider).value ?? const {})[itemId]?.contentHash;
    final store = ref.read(libraryStoreProvider).value;
    if (contentHash == null || store == null) return (_) => null;
    return (assetId) => store.assetFile(itemId, contentHash, assetId).path;
  }

  double _readingMargin(BuildContext context) =>
      ((MediaQuery.sizeOf(context).width - 660) / 2).clamp(
        22.0,
        double.infinity,
      );

  Widget _header(
    KnowledgeDocument document,
    TextStyle baseStyle,
    ReaderState state,
  ) {
    final meta = document.meta;
    final source = meta.sourceUrl;
    final uri = source == null ? null : Uri.tryParse(source);
    final host = uri == null || uri.host.isEmpty ? null : uri.host;
    final colors = Theme.of(context).colorScheme;
    final metaStyle = baseStyle.copyWith(
      color: colors.onSurfaceVariant,
      fontSize: 13,
      height: 1.4,
    );
    return Padding(
      // Give the title clearance under the top controls without moving the
      // document when the controls are toggled.
      padding: const EdgeInsets.only(top: 44, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            meta.title.isEmpty ? state.item.title : meta.title,
            style: baseStyle.copyWith(
              fontSize: baseStyle.fontSize! * 1.85,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
          if (meta.authors.isNotEmpty || host != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (meta.authors.isNotEmpty)
                  Text(meta.authors.join('、'), style: metaStyle),
                if (host != null && source != null)
                  TextButton.icon(
                    onPressed: () => _openLink(source),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.primary,
                      backgroundColor: colors.surfaceContainer,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 14),
                    label: Text(
                      host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 18),
          const Divider(height: 1),
        ],
      ),
    );
  }

  Future<void> _openLink(String href) async {
    if (href.startsWith('#')) {
      final document = ref.read(readerProvider).value?.document;
      if (document == null) return;
      final target = document.sections.indexWhere(
        (section) =>
            section.anchorId == href.substring(1) ||
            section.sectionId == href.substring(1),
      );
      if (target >= 0) {
        _noteReaderPositionInteraction();
        _itemScrollController.scrollTo(
          index: target + 1,
          duration: const Duration(milliseconds: 260),
        );
      }
      return;
    }
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https' || scheme == 'mailto') {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  void _showReadingAppearance(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: ReadingPreferencesControls(),
        ),
      ),
    );
  }
}
