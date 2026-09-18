import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/application/annotation_outbox.dart';
import 'package:knowledge_reader/application/providers.dart';
import 'package:knowledge_reader/application/reader_content_providers.dart';
import 'package:knowledge_reader/data/local/library_store.dart';
import 'package:knowledge_reader/data/remote/server_client.dart';

const config = ServerConfig(baseUrl: 'http://localhost', token: 'test');

void main() {
  late Directory directory;
  late LibraryStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reader-weak-network-');
    store = await LibraryStore.open(
      rootOverride: Directory('${directory.path}/library'),
      cacheOverride: Directory('${directory.path}/cache'),
    );
  });

  tearDown(() => directory.delete(recursive: true));

  ProviderContainer container(ServerClient client) => ProviderContainer(
    overrides: [
      libraryStoreProvider.overrideWith((_) async => store),
      serverClientProvider.overrideWithValue(client),
    ],
  );

  test(
    'cached collections render while the network is still waiting',
    () async {
      await store.writeReaderCache(config.normalizedBaseUrl, 'collections', {
        'etag': '"cached"',
        'data': {
          'collections': [
            {
              'collection': {'collectionId': 'id', 'title': 'Cached'},
              'members': [],
            },
          ],
        },
      });
      final client = _WaitingServer();
      final app = container(client);
      final keepAlive = app.listen(collectionsProvider, (_, _) {});
      addTearDown(app.dispose);
      expect(
        (await app.read(collectionsProvider.future)).single.title,
        'Cached',
      );
      await client.started.future;
      expect(client.etag, '"cached"');
      expect(client.response.isCompleted, isFalse);
      keepAlive.close();
      await app.pump();
      expect(client.cancel!.isCancelled, isTrue);
      client.response.complete((data: {'collections': []}, etag: '"late"'));
      await app.pump();
      expect(
        (await store.readReaderCache(
          config.normalizedBaseUrl,
          'collections',
        ))?['etag'],
        '"cached"',
      );
    },
  );

  test('annotation survives restart and a lost write response does not duplicate it', () async {
    final client = _DraftServer();
    final first = container(client);
    final queue = first.read(annotationOutboxProvider.notifier);
    await queue.enqueue(
      const PendingAnnotation(
        itemId: 'item',
        docId: 'doc',
        id: 'mark',
        body: {
          'annotation_id': 'mark',
          'doc_id': 'doc',
          'section_id': 's',
          'type': 'note',
          'note': 'Offline',
        },
      ),
    );
    await queue.sync(force: true);
    expect(first.read(annotationOutboxProvider).single.id, 'mark');
    first.dispose();

    final second = container(client);
    addTearDown(second.dispose);
    client.online = true;
    final recovered = second.read(annotationOutboxProvider.notifier);
    await recovered.sync(force: true);
    expect(client.writes, 1);
    expect(second.read(annotationOutboxProvider), hasLength(1));
    await recovered.sync(force: true);
    expect(client.writes, 1);
    expect(second.read(annotationOutboxProvider), isEmpty);
  });

  test(
    'a disconnected ZIP transfer resumes from persisted byte offset',
    () async {
      final dio = Dio();
      final adapter = _InterruptedZip();
      dio.httpClientAdapter = adapter;
      final client = ServerClient(config: config, dio: dio);
      final target = store.tempArchive('item');
      await expectLater(
        client.downloadPackage(itemId: 'item', target: target),
        throwsA(isA<ServerException>()),
      );
      expect(await target.readAsBytes(), [1, 2, 3]);
      await store.cleanupTemp();
      final received = <int>[];
      final result = await client.downloadPackage(
        itemId: 'item',
        target: target,
        onProgress: (bytes, _) => received.add(bytes),
      );
      expect(result.etag, '"content"');
      expect(adapter.requests.last.headers['range'], 'bytes=3-');
      expect(adapter.requests.last.headers['if-range'], '"zip-fixture"');
      expect(received, [3, 6]);
      expect(await result.file!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
      expect(await File('${target.path}.resume').exists(), isFalse);
    },
  );
}

class _WaitingServer extends ServerClient {
  _WaitingServer() : super(config: config);
  final started = Completer<void>();
  final response = Completer<({Map<String, dynamic>? data, String? etag})>();
  String? etag;
  CancelToken? cancel;

  @override
  Future<({Map<String, dynamic>? data, String? etag})> fetchCollections({
    String? etag,
    CancelToken? cancelToken,
  }) {
    this.etag = etag;
    cancel = cancelToken;
    started.complete();
    return response.future;
  }
}

class _DraftServer extends ServerClient {
  _DraftServer() : super(config: config);

  bool online = false;
  int writes = 0;
  Map<String, dynamic>? mark;

  @override
  Future<Map<String, dynamic>> fetchItemAnnotations(String itemId) async {
    if (!online) throw ServerException('offline');
    return {
      'doc_id': 'doc',
      'annotations': [?mark],
    };
  }

  @override
  Future<void> saveAnnotation({
    required String itemId,
    required String docId,
    required Map<String, dynamic> annotation,
    String? expectedUpdatedAt,
  }) async {
    writes++;
    mark = annotation;
    throw ServerException('response lost');
  }
}

class _InterruptedZip implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requests.length == 1) {
      return ResponseBody(
        _broken(),
        200,
        headers: {
          'etag': ['"zip-fixture"'],
          'content-length': ['6'],
        },
      );
    }
    return ResponseBody.fromBytes(
      [4, 5, 6],
      206,
      headers: {
        'etag': ['"zip-fixture"'],
        'x-package-content-etag': ['"content"'],
        'content-range': ['bytes 3-5/6'],
        'content-length': ['3'],
      },
    );
  }

  Stream<Uint8List> _broken() async* {
    yield Uint8List.fromList([1, 2, 3]);
    throw const SocketException('test connection interrupted');
  }

  @override
  void close({bool force = false}) {}
}
