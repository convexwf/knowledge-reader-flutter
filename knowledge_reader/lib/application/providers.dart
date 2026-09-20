import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/theme.dart';
import '../data/local/library_store.dart';
import '../data/remote/server_client.dart';
import '../domain/model/catalog.dart';
import '../domain/model/document.dart';
import 'reader_tabs.dart';
import 'storage_providers.dart';

export 'storage_providers.dart' show libraryStoreProvider;

const _configKey = 'server_config';
const _preferencesKey = 'reader_preferences';

/// Keeps failure messages readable inside a list row.
String _shortError(Object error) {
  final text = error is ServerException ? error.message : '$error';
  return text.length > 160 ? '${text.substring(0, 160)}…' : text;
}

final secureStorageProvider = Provider<FlutterSecureStorage>(
  (ref) => const FlutterSecureStorage(),
);

class ServerConfigNotifier extends AsyncNotifier<ServerConfig> {
  /// Build-time defaults so debug builds can ship pre-configured, e.g.
  /// `flutter build apk --debug --dart-define=SERVER_BASE_URL=http://127.0.0.1:18765`.
  static const _defaultBaseUrl = String.fromEnvironment('SERVER_BASE_URL');
  static const _defaultToken = String.fromEnvironment(
    'SERVER_TOKEN',
    defaultValue: 'dev-token',
  );
  static const _overrideStoredConfig = bool.fromEnvironment(
    'SERVER_CONFIG_OVERRIDE',
  );

  @override
  Future<ServerConfig> build() async {
    final storage = ref.read(secureStorageProvider);
    if (_overrideStoredConfig && _defaultBaseUrl.isNotEmpty) {
      return ServerConfig(baseUrl: _defaultBaseUrl, token: _defaultToken);
    }

    final raw = await storage.read(key: _configKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final stored = ServerConfig.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
        if (stored.isConfigured) return stored;
      } catch (_) {
        // Fall through to the build-time default.
      }
    }
    if (_defaultBaseUrl.isNotEmpty) {
      final fallback = ServerConfig(
        baseUrl: _defaultBaseUrl,
        token: _defaultToken,
      );
      await storage.write(
        key: _configKey,
        value: jsonEncode(fallback.toJson()),
      );
      return fallback;
    }
    return const ServerConfig(baseUrl: '', token: '');
  }

  Future<void> save(ServerConfig config) async {
    await ref
        .read(secureStorageProvider)
        .write(key: _configKey, value: jsonEncode(config.toJson()));
    state = AsyncData(config);
    // The catalog watches the derived ServerClient, so the new configuration
    // propagates automatically; invalidating it here would create a cycle.
  }
}

final serverConfigProvider =
    AsyncNotifierProvider<ServerConfigNotifier, ServerConfig>(
      ServerConfigNotifier.new,
    );

Provider<ServerClient?> serverClientProvider = Provider<ServerClient?>((ref) {
  final config = ref.watch(serverConfigProvider).value;
  if (config == null || !config.isConfigured) return null;
  return ServerClient(config: config);
});

/// Catalog snapshot plus the ETag needed for the next conditional request.
class CatalogState {
  const CatalogState({
    required this.snapshot,
    this.hasSnapshot = true,
    this.etag,
    this.serverBaseUrl,
    this.lastValidatedAt,
    this.fromNetwork = false,
    this.prunedCount = 0,
    this.isOffline = false,
    this.isSyncing = false,
    this.syncError,
  });

  final CatalogSnapshot snapshot;
  final bool hasSnapshot;
  final String? etag;
  final String? serverBaseUrl;
  final DateTime? lastValidatedAt;

  /// True only when the snapshot came from a 200 response in this session.
  /// Cached fallbacks must never trigger destructive reconciliation.
  final bool fromNetwork;

  /// Local packages removed because the server no longer lists them.
  final int prunedCount;

  final bool isOffline;
  final bool isSyncing;
  final String? syncError;

  CatalogState copyWith({
    CatalogSnapshot? snapshot,
    bool? hasSnapshot,
    String? etag,
    bool clearEtag = false,
    String? serverBaseUrl,
    bool clearServerBaseUrl = false,
    DateTime? lastValidatedAt,
    bool? fromNetwork,
    int? prunedCount,
    bool? isOffline,
    bool? isSyncing,
    String? syncError,
    bool clearSyncError = false,
  }) => CatalogState(
    snapshot: snapshot ?? this.snapshot,
    hasSnapshot: hasSnapshot ?? this.hasSnapshot,
    etag: clearEtag ? null : etag ?? this.etag,
    serverBaseUrl: clearServerBaseUrl
        ? null
        : serverBaseUrl ?? this.serverBaseUrl,
    lastValidatedAt: lastValidatedAt ?? this.lastValidatedAt,
    fromNetwork: fromNetwork ?? this.fromNetwork,
    prunedCount: prunedCount ?? this.prunedCount,
    isOffline: isOffline ?? this.isOffline,
    isSyncing: isSyncing ?? this.isSyncing,
    syncError: clearSyncError ? null : syncError ?? this.syncError,
  );
}

class CatalogNotifier extends AsyncNotifier<CatalogState> {
  Future<void>? _syncOperation;

  @override
  Future<CatalogState> build() async {
    final store = await ref.watch(libraryStoreProvider.future);
    final cached = await store.readCatalogCache();
    return CatalogState(
      snapshot:
          cached?.snapshot ??
          CatalogSnapshot(
            schemaVersion: 2,
            serverTime: DateTime.now().toUtc(),
            items: const [],
          ),
      hasSnapshot: cached != null,
      etag: cached?.etag,
      serverBaseUrl: cached?.serverBaseUrl,
      lastValidatedAt: cached?.lastValidatedAt,
    );
  }

  Future<void> sync() {
    final pending = _syncOperation;
    if (pending != null) return pending;

    final operation = _sync();
    _syncOperation = operation;
    return operation.whenComplete(() {
      if (identical(_syncOperation, operation)) _syncOperation = null;
    });
  }

  Future<void> _sync() async {
    final current = state.value;
    if (current == null) return;

    state = AsyncData(current.copyWith(isSyncing: true, prunedCount: 0));
    final client = ref.read(serverClientProvider);
    if (client == null) {
      _markOffline(current, '尚未配置服务器');
      return;
    }

    try {
      final store = await ref.read(libraryStoreProvider.future);
      final sameServer =
          current.serverBaseUrl == client.config.normalizedBaseUrl;
      final requestEtag = sameServer ? current.etag : null;
      final result = await client.fetchCatalog(etag: requestEtag);
      final now = DateTime.now().toUtc();

      if (result.notModified) {
        if (!current.hasSnapshot || requestEtag == null) {
          throw ServerException('服务器返回了无缓存可用的 304');
        }
        final etag = result.etag ?? requestEtag;
        await store.writeCatalogCache(
          CatalogCache(
            snapshot: current.snapshot,
            etag: etag,
            lastValidatedAt: now,
            serverBaseUrl: client.config.normalizedBaseUrl,
          ),
        );
        await ref.read(readerTabsProvider.future);
        final protectedItemIds = ref
            .read(readerTabsProvider.notifier)
            .protectedItemIds();
        final pruned = (await store.pruneMissing(
          current.snapshot.items.map((item) => item.itemId).toSet(),
          preserveItemIds: protectedItemIds,
        )).length;
        state = AsyncData(
          (state.value ?? current).copyWith(
            etag: etag,
            serverBaseUrl: client.config.normalizedBaseUrl,
            lastValidatedAt: now,
            fromNetwork: false,
            prunedCount: pruned,
            isOffline: false,
            isSyncing: false,
            clearSyncError: true,
          ),
        );
        return;
      }

      final snapshot = result.snapshot;
      if (snapshot == null) throw ServerException('服务器未返回目录');
      await store.writeCatalogCache(
        CatalogCache(
          snapshot: snapshot,
          etag: result.etag,
          lastValidatedAt: now,
          serverBaseUrl: client.config.normalizedBaseUrl,
        ),
      );

      // Reconcile local packages only after receiving a fresh full snapshot.
      final keep = snapshot.items.map((item) => item.itemId).toSet();
      await ref.read(readerTabsProvider.future);
      final protectedItemIds = ref
          .read(readerTabsProvider.notifier)
          .protectedItemIds();
      final pruned = (await store.pruneMissing(
        keep,
        preserveItemIds: protectedItemIds,
      )).length;
      state = AsyncData(
        (state.value ?? current).copyWith(
          snapshot: snapshot,
          hasSnapshot: true,
          etag: result.etag,
          clearEtag: result.etag == null,
          serverBaseUrl: client.config.normalizedBaseUrl,
          lastValidatedAt: now,
          fromNetwork: true,
          prunedCount: pruned,
          isOffline: false,
          isSyncing: false,
          clearSyncError: true,
        ),
      );
    } on ServerException catch (error) {
      _markOffline(current, error.message);
    } catch (error) {
      _markOffline(current, _shortError(error));
    }
  }

  void _markOffline(CatalogState fallback, String message) {
    state = AsyncData(
      (state.value ?? fallback).copyWith(
        isOffline: true,
        isSyncing: false,
        syncError: message,
        fromNetwork: false,
        prunedCount: 0,
      ),
    );
  }
}

final catalogProvider = AsyncNotifierProvider<CatalogNotifier, CatalogState>(
  CatalogNotifier.new,
);

/// Local library contents (which packages are installed).
class LibraryIndexNotifier extends AsyncNotifier<Map<String, LocalItemState>> {
  @override
  Future<Map<String, LocalItemState>> build() async {
    final store = await ref.watch(libraryStoreProvider.future);
    return store.readLibrary();
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(build);
  }
}

final libraryIndexProvider =
    AsyncNotifierProvider<LibraryIndexNotifier, Map<String, LocalItemState>>(
      LibraryIndexNotifier.new,
    );

enum DownloadPhase { idle, downloading, installing, done, failed, cancelled }

class DownloadState {
  const DownloadState({
    this.phase = DownloadPhase.idle,
    this.received = 0,
    this.total = 0,
    this.message,
  });

  final DownloadPhase phase;
  final int received;
  final int total;
  final String? message;

  double? get progress => total > 0 ? received / total : null;
  bool get isActive =>
      phase == DownloadPhase.downloading || phase == DownloadPhase.installing;
  bool get isDone => phase == DownloadPhase.done;
  bool get hasFailed => phase == DownloadPhase.failed;
}

class DownloadNotifier extends Notifier<Map<String, DownloadState>> {
  final Map<String, CancelToken> _tokens = {};
  final Map<String, Future<LocalItemState?>> _operations = {};

  @override
  Map<String, DownloadState> build() => const {};

  bool isBusy(String itemId) => state[itemId]?.isActive ?? false;

  void cancel(String itemId) {
    if (state[itemId]?.phase != DownloadPhase.downloading) return;
    _tokens.remove(itemId)?.cancel('cancelled by user');
    _update(
      itemId,
      const DownloadState(phase: DownloadPhase.cancelled, message: '已取消'),
    );
  }

  Future<LocalItemState?> download(CatalogItem item) {
    final pending = _operations[item.itemId];
    if (pending != null) return pending;
    final operation = _download(item);
    _operations[item.itemId] = operation;
    return operation.whenComplete(() {
      if (identical(_operations[item.itemId], operation)) {
        _operations.remove(item.itemId);
      }
    });
  }

  Future<LocalItemState?> _download(CatalogItem item) async {
    final client = ref.read(serverClientProvider);
    if (client == null) {
      _update(
        item.itemId,
        const DownloadState(phase: DownloadPhase.failed, message: '尚未配置服务器'),
      );
      return null;
    }
    final token = CancelToken();
    _tokens[item.itemId] = token;
    _update(item.itemId, const DownloadState(phase: DownloadPhase.downloading));
    try {
      final store = await ref.read(libraryStoreProvider.future);
      final localPackage =
          (ref.read(libraryIndexProvider).value ?? const {})[item.itemId];
      final result = await client.downloadPackage(
        itemId: item.itemId,
        target: store.tempArchive(item.itemId),
        etag: localPackage?.contentHash == item.contentHash
            ? item.contentHash
            : null,
        cancelToken: token,
        onProgress: (received, total) {
          if (token.isCancelled) return;
          _update(
            item.itemId,
            DownloadState(
              phase: DownloadPhase.downloading,
              received: received,
              total: total,
            ),
          );
        },
      );
      LocalItemState? installed;
      if (result.notModified) {
        installed = localPackage;
        _update(item.itemId, const DownloadState(phase: DownloadPhase.done));
      } else if (result.file != null) {
        _update(
          item.itemId,
          const DownloadState(
            phase: DownloadPhase.installing,
            received: 1,
            total: 1,
          ),
        );
        await ref.read(readerTabsProvider.future);
        final preserveHashes = ref
            .read(readerTabsProvider.notifier)
            .protectedContentHashes(item.itemId);
        installed = await store.installPackage(
          itemId: item.itemId,
          archiveFile: result.file!,
          preserveContentHashes: preserveHashes,
        );
        _update(item.itemId, const DownloadState(phase: DownloadPhase.done));
      } else {
        _update(
          item.itemId,
          const DownloadState(
            phase: DownloadPhase.failed,
            message: '服务器未返回离线包',
          ),
        );
      }
      ref.invalidate(libraryIndexProvider);
      return installed;
    } on ServerException catch (error) {
      _update(
        item.itemId,
        token.isCancelled
            ? const DownloadState(
                phase: DownloadPhase.cancelled,
                message: '已取消',
              )
            : DownloadState(
                phase: DownloadPhase.failed,
                message: error.message,
              ),
      );
    } catch (error) {
      _update(
        item.itemId,
        token.isCancelled
            ? const DownloadState(
                phase: DownloadPhase.cancelled,
                message: '已取消',
              )
            : DownloadState(
                phase: DownloadPhase.failed,
                message: _shortError(error),
              ),
      );
    } finally {
      _tokens.remove(item.itemId);
    }
    return null;
  }

  void _update(String itemId, DownloadState state) {
    this.state = {...this.state, itemId: state};
  }
}

final downloadProvider =
    NotifierProvider<DownloadNotifier, Map<String, DownloadState>>(
      DownloadNotifier.new,
    );

/// Reading progress for every item, used by the library list.
class ProgressNotifier extends AsyncNotifier<Map<String, ReadingProgress>> {
  @override
  Future<Map<String, ReadingProgress>> build() async {
    final store = await ref.watch(libraryStoreProvider.future);
    return store.readProgress();
  }

  Future<void> refresh() async {
    state = await AsyncValue.guard(build);
  }
}

final progressProvider =
    AsyncNotifierProvider<ProgressNotifier, Map<String, ReadingProgress>>(
      ProgressNotifier.new,
    );

/// Reader state for the currently opened item.
class ReaderState {
  const ReaderState({
    required this.item,
    this.sessionId = 0,
    this.contentHash,
    this.document,
    this.outline,
    this.progress,
    this.progressConflict,
    this.offline = false,
    this.warning,
  });

  final CatalogItem item;
  final int sessionId;
  final String? contentHash;
  final KnowledgeDocument? document;
  final DocumentOutline? outline;
  final ReadingProgress? progress;
  final ReaderProgressConflict? progressConflict;
  final bool offline;
  final String? warning;

  ReaderState copyWith({
    DocumentOutline? outline,
    ReadingProgress? progress,
    bool clearProgress = false,
    ReaderProgressConflict? progressConflict,
    bool clearProgressConflict = false,
  }) => ReaderState(
    item: item,
    sessionId: sessionId,
    contentHash: contentHash,
    document: document,
    outline: outline ?? this.outline,
    progress: clearProgress ? null : progress ?? this.progress,
    progressConflict: clearProgressConflict
        ? null
        : progressConflict ?? this.progressConflict,
    offline: offline,
    warning: warning,
  );
}

class ReaderProgressConflict {
  const ReaderProgressConflict({
    required this.localProgress,
    required this.remoteProgress,
  });

  final ReadingProgress localProgress;
  final ReadingProgressSnapshot? remoteProgress;
}

class _ProgressSyncOutcome {
  const _ProgressSyncOutcome({this.progress, this.conflict});

  final ReadingProgress? progress;
  final ReaderProgressConflict? conflict;
}

class ReaderNotifier extends AsyncNotifier<ReaderState?> {
  Future<void> _progressWriteQueue = Future<void>.value();
  bool _readerPositionInteracted = false;
  int _openGeneration = 0;

  @override
  Future<ReaderState?> build() async => null;

  Future<void> open(CatalogItem item, {String? contentHash}) async {
    final generation = ++_openGeneration;
    _readerPositionInteracted = false;
    state = const AsyncLoading();
    final result = await AsyncValue.guard(
      () => _loadLocal(item, contentHash: contentHash, sessionId: generation),
    );
    if (generation != _openGeneration) return;
    state = result;
    final opened = state.value;
    if (opened?.document != null) _syncProgressInBackground(opened!);
  }

  void noteReaderPositionInteraction() {
    _readerPositionInteracted = true;
  }

  Future<ReaderState> _loadLocal(
    CatalogItem item, {
    String? contentHash,
    required int sessionId,
  }) async {
    final store = await ref.read(libraryStoreProvider.future);
    final library = await store.readLibrary();
    final local = library[item.itemId];

    final selectedHash = contentHash ?? local?.contentHash;
    if (selectedHash != null) {
      final file = store.documentFile(item.itemId, selectedHash);
      if (await file.exists()) {
        final document = KnowledgeDocument.fromJson(
          jsonDecode(await file.readAsString()) as Map<String, dynamic>,
        );
        final outlineFile = store.outlineFile(item.itemId, selectedHash);
        if (!await outlineFile.exists()) {
          return ReaderState(
            item: item,
            sessionId: sessionId,
            warning: '离线包缺少 outline.json，请重新下载',
          );
        }
        final outline = DocumentOutline.fromJson(
          jsonDecode(await outlineFile.readAsString()) as Map<String, dynamic>,
        );
        if (outline.docId != document.docId) {
          return ReaderState(
            item: item,
            sessionId: sessionId,
            warning: '离线目录与文档版本不匹配，请重新下载',
          );
        }

        final progress = (await store.readProgress())[item.itemId];
        return ReaderState(
          item: item,
          sessionId: sessionId,
          contentHash: selectedHash,
          document: document,
          outline: outline,
          progress: progress,
          offline: true,
        );
      }
    }

    final client = ref.read(serverClientProvider);
    if (client == null) {
      return ReaderState(
        item: item,
        sessionId: sessionId,
        warning: '文档未下载，且服务器未配置',
      );
    }
    return ReaderState(
      item: item,
      sessionId: sessionId,
      warning: '文档未下载，请先在库中下载离线包',
    );
  }

  void refreshProgress() {
    final opened = state.value;
    if (opened != null) _syncProgressInBackground(opened);
  }

  void _syncProgressInBackground(ReaderState opened) {
    final client = ref.read(serverClientProvider);
    final document = opened.document;
    if (client == null || document == null) return;
    unawaited(_fetchAndReconcileProgress(opened, document, client));
  }

  Future<void> _fetchAndReconcileProgress(
    ReaderState opened,
    KnowledgeDocument document,
    ServerClient client,
  ) async {
    try {
      final remote = await client.fetchReadingProgress(opened.item.itemId);
      _progressWriteQueue = _progressWriteQueue.then((_) async {
        try {
          if (_readerPositionInteracted ||
              !_isCurrentReader(state.value, opened)) {
            return;
          }

          final store = await ref.read(libraryStoreProvider.future);
          final local = (await store.readProgress())[opened.item.itemId];
          final outcome = await _reconcileProgress(
            store,
            client,
            opened.item,
            document,
            local,
            remote,
            sessionId: opened.sessionId,
          );
          if (_readerPositionInteracted ||
              !_isCurrentReader(state.value, opened)) {
            return;
          }

          final syncedProgress = outcome.progress;
          if (syncedProgress == null && local != null) {
            await store.removeProgress(opened.item.itemId);
            await ref.read(progressProvider.notifier).refresh();
          } else if (syncedProgress != null &&
              !identical(syncedProgress, local)) {
            await store.writeProgress(syncedProgress);
            await ref.read(progressProvider.notifier).refresh();
          }

          final current = state.value;
          if (!_isCurrentReader(current, opened)) return;
          state = AsyncData(
            current!.copyWith(
              progress: syncedProgress,
              clearProgress: syncedProgress == null,
              progressConflict: outcome.conflict,
              clearProgressConflict: outcome.conflict == null,
            ),
          );
        } catch (_) {
          // Background progress sync must not block or replace the local document.
        }
      });
      await _progressWriteQueue;
    } on ServerException {
      // The local package remains readable when progress sync is unavailable.
    } catch (_) {
      // Ignore malformed or unavailable remote progress; keep the local state.
    }
  }

  bool _isCurrentReader(ReaderState? current, ReaderState opened) =>
      current?.sessionId == opened.sessionId &&
      current?.item.itemId == opened.item.itemId &&
      current?.document?.docId == opened.document?.docId;

  Future<ReaderProgressConflict?> saveProgress(
    String itemId,
    int sessionId,
    String sectionId,
    double offset, {
    int? sectionIndex,
    int? sectionCount,
  }) {
    final completer = Completer<ReaderProgressConflict?>();
    _progressWriteQueue = _progressWriteQueue.then((_) async {
      try {
        completer.complete(
          await _saveProgress(
            itemId,
            sessionId,
            sectionId,
            offset,
            sectionIndex: sectionIndex,
            sectionCount: sectionCount,
          ),
        );
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<ReaderProgressConflict?> _saveProgress(
    String itemId,
    int sessionId,
    String sectionId,
    double offset, {
    int? sectionIndex,
    int? sectionCount,
  }) async {
    final current = state.value;
    final document = current?.document;
    if (current == null ||
        current.item.itemId != itemId ||
        current.sessionId != sessionId ||
        document == null) {
      return null;
    }
    final store = await ref.read(libraryStoreProvider.future);
    final previous = (await store.readProgress())[current.item.itemId];
    final latest = state.value;
    if (latest?.sessionId != sessionId || latest?.item.itemId != itemId) {
      return null;
    }
    final now = DateTime.now().toUtc();
    final sectionChanged = previous?.sectionId != sectionId;
    final progress = ReadingProgress(
      itemId: current.item.itemId,
      sectionId: sectionId,
      offset: offset,
      updatedAt: now,
      sectionIndex: sectionIndex,
      sectionCount: sectionCount,
      serverRevision: previous?.serverRevision ?? 0,
      serverUpdatedAt: previous?.serverUpdatedAt,
      syncPending: sectionChanged || (previous?.syncPending ?? false),
    );
    await store.writeProgress(progress);
    _publishProgress(progress, expectedSessionId: sessionId);
    await ref.read(progressProvider.notifier).refresh();
    if (!progress.syncPending) return null;

    final client = ref.read(serverClientProvider);
    if (client == null) return null;
    return _putProgress(
      client,
      progress,
      expectedRevision: progress.serverRevision,
      expectedSessionId: sessionId,
    );
  }

  Future<_ProgressSyncOutcome> _reconcileProgress(
    LibraryStore store,
    ServerClient client,
    CatalogItem item,
    KnowledgeDocument document,
    ReadingProgress? local,
    ReadingProgressSnapshot? remote, {
    required int sessionId,
  }) async {
    if (local == null) {
      return _ProgressSyncOutcome(
        progress: _progressFromSnapshot(item.itemId, document, remote),
      );
    }

    final remoteRevision = remote?.revision ?? 0;
    if (local.syncPending) {
      if (remoteRevision != local.serverRevision) {
        if (remote?.sectionId == local.sectionId) {
          return _ProgressSyncOutcome(progress: _acknowledge(local, remote));
        }
        return _ProgressSyncOutcome(
          progress: local,
          conflict: ReaderProgressConflict(
            localProgress: local,
            remoteProgress: remote,
          ),
        );
      }
      final conflict = await _putProgress(
        client,
        local,
        expectedRevision: local.serverRevision,
        expectedSessionId: sessionId,
      );
      if (conflict != null &&
          conflict.remoteProgress?.sectionId == local.sectionId) {
        return _ProgressSyncOutcome(
          progress: _acknowledge(local, conflict.remoteProgress),
        );
      }
      final saved = (await store.readProgress())[item.itemId];
      return _ProgressSyncOutcome(progress: saved ?? local, conflict: conflict);
    }

    if (remote != null && remote.revision > local.serverRevision) {
      return _ProgressSyncOutcome(
        progress: _progressFromSnapshot(item.itemId, document, remote),
      );
    }
    if (remoteRevision < local.serverRevision) {
      final pending = _withServerState(local, remote, syncPending: true);
      await store.writeProgress(pending);
      final conflict = await _putProgress(
        client,
        pending,
        expectedRevision: remoteRevision,
        expectedSessionId: sessionId,
      );
      if (conflict != null &&
          conflict.remoteProgress?.sectionId == pending.sectionId) {
        final acknowledged = _acknowledge(pending, conflict.remoteProgress);
        await store.writeProgress(acknowledged);
        return _ProgressSyncOutcome(progress: acknowledged);
      }
      final saved = (await store.readProgress())[item.itemId];
      return _ProgressSyncOutcome(
        progress: saved ?? pending,
        conflict: conflict,
      );
    }
    if (remote?.sectionId != local.sectionId) {
      return _ProgressSyncOutcome(
        progress: _progressFromSnapshot(item.itemId, document, remote),
      );
    }
    return _ProgressSyncOutcome(progress: local);
  }

  Future<ReaderProgressConflict?> _putProgress(
    ServerClient client,
    ReadingProgress local, {
    required int expectedRevision,
    int? expectedSessionId,
  }) async {
    try {
      final remote = await client.updateReadingProgress(
        itemId: local.itemId,
        sectionId: local.sectionId,
        expectedRevision: expectedRevision,
      );
      final acknowledged = _acknowledge(local, remote);
      final store = await ref.read(libraryStoreProvider.future);
      if (expectedSessionId != null &&
          state.value?.sessionId != expectedSessionId) {
        return null;
      }
      await store.writeProgress(acknowledged);
      _publishProgress(
        acknowledged,
        clearConflict: true,
        expectedSessionId: expectedSessionId,
      );
      await ref.read(progressProvider.notifier).refresh();
      return null;
    } on ReadingProgressConflictException catch (error) {
      return ReaderProgressConflict(
        localProgress: local,
        remoteProgress: error.currentProgress,
      );
    } on ServerException {
      // Keep the local pending marker; the next Reader open or scroll retries.
      return null;
    }
  }

  Future<ReaderProgressConflict?> resolveProgressConflict(
    ReaderProgressConflict conflict, {
    required bool keepLocal,
  }) async {
    final store = await ref.read(libraryStoreProvider.future);
    if (!keepLocal) {
      final remote = conflict.remoteProgress;
      final progress = _progressFromSnapshot(
        conflict.localProgress.itemId,
        state.value?.document,
        remote,
      );
      if (progress == null) {
        await store.removeProgress(conflict.localProgress.itemId);
      } else {
        await store.writeProgress(progress);
      }
      _publishProgress(
        progress,
        clearProgress: progress == null,
        clearConflict: true,
      );
      await ref.read(progressProvider.notifier).refresh();
      return null;
    }

    final client = ref.read(serverClientProvider);
    if (client == null) throw ServerException('尚未配置服务器');
    final latest = conflict.localProgress;
    final expectedRevision = conflict.remoteProgress?.revision ?? 0;
    try {
      final remote = await client.updateReadingProgress(
        itemId: latest.itemId,
        sectionId: latest.sectionId,
        expectedRevision: expectedRevision,
      );
      final acknowledged = _acknowledge(latest, remote);
      await store.writeProgress(acknowledged);
      _publishProgress(acknowledged, clearConflict: true);
      await ref.read(progressProvider.notifier).refresh();
      return null;
    } on ReadingProgressConflictException catch (error) {
      return ReaderProgressConflict(
        localProgress: latest,
        remoteProgress: error.currentProgress,
      );
    } on ServerException {
      _publishProgress(latest, clearConflict: true);
      await ref.read(progressProvider.notifier).refresh();
      rethrow;
    }
  }

  ReadingProgress? _progressFromSnapshot(
    String itemId,
    KnowledgeDocument? document,
    ReadingProgressSnapshot? snapshot,
  ) {
    if (snapshot == null) return null;
    final sectionId = snapshot.sectionId;
    final sectionIndex = sectionId == null || document == null
        ? null
        : document.sections.indexWhere(
            (section) =>
                section.sectionId == sectionId || section.anchorId == sectionId,
          );
    return ReadingProgress(
      itemId: itemId,
      sectionId: sectionId,
      offset: 0,
      updatedAt: snapshot.updatedAt ?? DateTime.now().toUtc(),
      sectionIndex: sectionIndex == null || sectionIndex < 0
          ? null
          : sectionIndex,
      sectionCount: document?.sections.length,
      serverRevision: snapshot.revision,
      serverUpdatedAt: snapshot.updatedAt,
      syncPending: false,
    );
  }

  ReadingProgress _acknowledge(
    ReadingProgress local,
    ReadingProgressSnapshot? remote,
  ) => _withServerState(local, remote, syncPending: false);

  ReadingProgress _withServerState(
    ReadingProgress local,
    ReadingProgressSnapshot? remote, {
    required bool syncPending,
    int? revision,
  }) => ReadingProgress(
    itemId: local.itemId,
    sectionId: local.sectionId,
    offset: local.offset,
    updatedAt: local.updatedAt,
    sectionIndex: local.sectionIndex,
    sectionCount: local.sectionCount,
    serverRevision: revision ?? remote?.revision ?? local.serverRevision,
    serverUpdatedAt: remote?.updatedAt ?? local.serverUpdatedAt,
    syncPending: syncPending,
  );

  void _publishProgress(
    ReadingProgress? progress, {
    bool clearProgress = false,
    ReaderProgressConflict? conflict,
    bool clearConflict = false,
    int? expectedSessionId,
  }) {
    final current = state.value;
    if (current == null ||
        (expectedSessionId != null && current.sessionId != expectedSessionId)) {
      return;
    }
    final progressItemId = progress?.itemId ?? conflict?.localProgress.itemId;
    if (progressItemId != null && progressItemId != current.item.itemId) return;
    state = AsyncData(
      current.copyWith(
        progress: progress,
        clearProgress: clearProgress,
        progressConflict: conflict,
        clearProgressConflict: clearConflict,
      ),
    );
  }
}

final readerProvider = AsyncNotifierProvider<ReaderNotifier, ReaderState?>(
  ReaderNotifier.new,
);

class PreferencesNotifier extends AsyncNotifier<ReaderPreferences> {
  Future<void> _preferencesWrite = Future<void>.value();

  @override
  Future<ReaderPreferences> build() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_preferencesKey);
    if (raw == null || raw.isEmpty) return const ReaderPreferences();
    try {
      return ReaderPreferences.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return const ReaderPreferences();
    }
  }

  Future<void> save(ReaderPreferences next) {
    state = AsyncData(next);
    final write = _preferencesWrite.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_preferencesKey, jsonEncode(next.toJson()));
    });
    _preferencesWrite = write.then((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}

final preferencesProvider =
    AsyncNotifierProvider<PreferencesNotifier, ReaderPreferences>(
      PreferencesNotifier.new,
    );

/// Total bytes used by installed packages.
Future<int> libraryUsage(
  LibraryStore store,
  Map<String, LocalItemState> library,
) async {
  var total = 0;
  for (final state in library.values) {
    final directory = store.contentDirectory(state.itemId, state.contentHash);
    if (!await directory.exists()) continue;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) total += await entity.length();
    }
  }
  return total;
}
