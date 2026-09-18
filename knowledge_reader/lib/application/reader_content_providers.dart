import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/remote/server_client.dart';
import '../domain/model/reader_content.dart';
import 'providers.dart';

final collectionsProvider = FutureProvider.autoDispose<List<ReaderCollection>>((
  ref,
) {
  return _loadReaderCache(
    ref,
    key: 'collections',
    fetch: (client, _) => client.fetchCollections(),
    decode: (json) =>
        readerRecords(json['collections'])
            .map(ReaderCollection.fromJson)
            .toList(growable: false),
  );
});

typedef TranslationKey = ({String docId, String language});

final translationProvider = FutureProvider.autoDispose
    .family<ReaderTranslation?, TranslationKey>((ref, key) async {
      try {
        return await _loadReaderCache(
          ref,
          key: 'translation-${key.docId}-${key.language}',
          fetch: (client, cached) async {
            final response = await client.fetchTranslation(
              key.docId,
              key.language,
              etag: cached?['etag'] as String?,
            );
            if (response.bundle == null && cached != null) return cached;
            return {'bundle': response.bundle, 'etag': response.etag};
          },
          decode: (json) {
            final bundle = ReaderTranslation.fromJson(
              json['bundle'] as Map<String, dynamic>,
            );
            if (bundle.docId != key.docId) {
              throw const FormatException('译文与文档版本不匹配');
            }
            return bundle;
          },
        );
      } on ServerException catch (error) {
        if (error.statusCode == 404) return null;
        rethrow;
      }
    });

final annotationsProvider = FutureProvider.autoDispose
    .family<List<ReaderAnnotation>, String>((ref, docId) {
      return _loadReaderCache(
        ref,
        key: 'annotations-$docId',
        fetch: (client, _) => client.fetchAnnotations(docId),
        decode: (json) {
          if (json['doc_id'] != docId) {
            throw const FormatException('标注与文档版本不匹配');
          }
          return readerRecords(json['annotations'])
              .map(ReaderAnnotation.fromJson)
              .toList();
        },
      );
    });

Future<T> _loadReaderCache<T>(
  Ref ref, {
  required String key,
  required Future<Map<String, dynamic>> Function(
    ServerClient client,
    Map<String, dynamic>? cached,
  )
  fetch,
  required T Function(Map<String, dynamic>) decode,
}) async {
  final client = ref.watch(serverClientProvider);
  if (client == null) throw ServerException('尚未配置服务器');
  final store = await ref.watch(libraryStoreProvider.future);
  final server = client.config.normalizedBaseUrl;
  final cached = await store.readReaderCache(server, key);
  try {
    final response = await fetch(client, cached);
    final decoded = decode(response);
    if (ref.mounted && !identical(response, cached)) {
      await store.writeReaderCache(server, key, response);
    }
    return decoded;
  } on ServerException catch (error) {
    if (error.statusCode == null && cached != null) return decode(cached);
    rethrow;
  }
}
