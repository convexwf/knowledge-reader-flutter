import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/remote/server_client.dart';
import '../domain/model/reader_content.dart';
import 'providers.dart';

final readerRefreshProvider = Provider<ReaderRefresh>((ref) => ReaderRefresh());

/// Stores callbacks only for active reads that exhausted their immediate retries.
class ReaderRefresh {
  final _failed = <CancelToken, void Function()>{};

  void retryFailed() {
    final retries = _failed.values.toList();
    _failed.clear();
    for (final retry in retries) {
      retry();
    }
  }
}

final collectionsProvider = StreamProvider.autoDispose<List<ReaderCollection>>(
  (ref) => _loadReaderCache(
    ref,
    key: 'collections',
    fetch: (client, etag, cancel) =>
        client.fetchCollections(etag: etag, cancelToken: cancel),
    decode: (json) =>
        readerRecords(json['collections'])
            .map(ReaderCollection.fromJson)
            .toList(growable: false),
  ),
);

typedef TranslationKey = ({String docId, String language});

final translationProvider = StreamProvider.autoDispose
    .family<ReaderTranslation?, TranslationKey>(
      (ref, key) => _loadReaderCache(
        ref,
        key: 'translation-${key.docId}-${key.language}',
        fetch: (client, etag, cancel) async {
          try {
            return await client.fetchTranslation(
              key.docId,
              key.language,
              etag: etag,
              cancelToken: cancel,
            );
          } on ServerException catch (error) {
            if (error.statusCode == 404) {
              return (data: <String, dynamic>{}, etag: null);
            }
            rethrow;
          }
        },
        decode: (json) {
          if (json.isEmpty) return null;
          final bundle = ReaderTranslation.fromJson(json);
          if (bundle.docId != key.docId) {
            throw const FormatException('译文与文档版本不匹配');
          }
          return bundle;
        },
      ),
    );

final annotationsProvider = StreamProvider.autoDispose
    .family<List<ReaderAnnotation>, String>(
      (ref, docId) => _loadReaderCache(
        ref,
        key: 'annotations-$docId',
        fetch: (client, etag, cancel) =>
            client.fetchAnnotations(docId, etag: etag, cancelToken: cancel),
        decode: (json) {
          if (json['doc_id'] != docId) {
            throw const FormatException('标注与文档版本不匹配');
          }
          return readerRecords(json['annotations'])
              .map(ReaderAnnotation.fromJson)
              .toList();
        },
      ),
    );

Stream<T> _loadReaderCache<T>(
  Ref ref, {
  required String key,
  required Future<({Map<String, dynamic>? data, String? etag})> Function(
    ServerClient client,
    String? etag,
    CancelToken cancel,
  )
  fetch,
  required T Function(Map<String, dynamic>) decode,
}) {
  final client = ref.watch(serverClientProvider);
  final storeFuture = ref.watch(libraryStoreProvider.future);
  final cancel = CancelToken();
  final refresh = ref.read(readerRefreshProvider);
  ref.onDispose(() {
    refresh._failed.remove(cancel);
    cancel.cancel();
  });
  return (() async* {
    if (client == null) throw ServerException('尚未配置服务器');
    final store = await storeFuture;
    final server = client.config.normalizedBaseUrl;
    final record = await store.readReaderCache(server, key);
    var cached = record?['data'] as Map<String, dynamic>?;
    // The first cache format stored collection and annotation payloads directly.
    cached ??=
        record?['bundle'] as Map<String, dynamic>? ??
        (record?.containsKey('data') == false &&
                record?.containsKey('bundle') == false
            ? record
            : null);
    if (cancel.isCancelled) return;
    if (cached != null) {
      try {
        yield decode(cached);
      } on FormatException {
        cached = null;
      } on TypeError {
        cached = null;
      }
    }

    for (var attempt = 0; attempt < 3 && !cancel.isCancelled; attempt++) {
      try {
        final response = await fetch(
          client,
          cached == null ? null : record?['etag'] as String?,
          cancel,
        );
        if (cancel.isCancelled) return;
        final data = response.data;
        if (data == null) {
          if (cached == null) throw ServerException('服务器返回了无缓存可用的 304');
          return;
        }
        final decoded = decode(data);
        yield decoded;
        if (!cancel.isCancelled) {
          await store.writeReaderCache(server, key, {
            'data': data,
            'etag': ?response.etag,
          }, isCurrent: () => !cancel.isCancelled);
        }
        return;
      } on ServerException catch (error) {
        if (cancel.isCancelled) return;
        if (!error.isTransient || attempt == 2) {
          if (error.isTransient) {
            refresh._failed[cancel] = ref.invalidateSelf;
            if (cached != null) return;
          }
          rethrow;
        }
        await Future.any([
          Future<void>.delayed(
            Duration(milliseconds: (800 << attempt) + Random().nextInt(400)),
          ),
          cancel.whenCancel,
        ]);
      }
    }
  })();
}
