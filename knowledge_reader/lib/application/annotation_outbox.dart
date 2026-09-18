import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local/library_store.dart';
import '../data/remote/server_client.dart';
import '../domain/model/reader_content.dart';
import 'providers.dart';
import 'reader_content_providers.dart';

class PendingAnnotation {
  const PendingAnnotation({
    required this.itemId,
    required this.docId,
    required this.id,
    this.body,
    this.expectedUpdatedAt,
    this.error,
  });

  final String itemId;
  final String docId;
  final String id;
  final Map<String, dynamic>? body;
  final String? expectedUpdatedAt;
  final String? error;

  bool get deleting => body == null;

  PendingAnnotation.failed(String message, PendingAnnotation draft)
    : this(
        itemId: draft.itemId,
        docId: draft.docId,
        id: draft.id,
        body: draft.body,
        expectedUpdatedAt: draft.expectedUpdatedAt,
        error: message,
      );

  factory PendingAnnotation.fromJson(Map<String, dynamic> json) =>
      PendingAnnotation(
        itemId: json['itemId'] as String,
        docId: json['docId'] as String,
        id: json['id'] as String,
        body: json['body'] as Map<String, dynamic>?,
        expectedUpdatedAt: json['expectedUpdatedAt'] as String?,
        error: json['error'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'docId': docId,
    'id': id,
    'body': ?body,
    'expectedUpdatedAt': ?expectedUpdatedAt,
    'error': ?error,
  };
}

final annotationOutboxProvider =
    NotifierProvider<AnnotationOutbox, List<PendingAnnotation>>(
      AnnotationOutbox.new,
    );

class AnnotationOutbox extends Notifier<List<PendingAnnotation>> {
  Future<void> _disk = Future.value();
  Future<void>? _syncing;
  ServerClient? _syncClient;
  DateTime? _retryAt;
  int _failures = 0;

  @override
  List<PendingAnnotation> build() {
    ref.watch(serverClientProvider);
    return const [];
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final operation = _disk.then((_) => action());
    _disk = operation.then((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  Future<List<PendingAnnotation>> _read(
    LibraryStore store,
    String server,
  ) async => readerRecords(
    (await store.readReaderCache(server, 'annotation-outbox'))?['entries'],
  ).map(PendingAnnotation.fromJson).toList();

  void _publish(ServerClient client, List<PendingAnnotation> drafts) {
    if (ref.mounted && identical(client, ref.read(serverClientProvider))) {
      state = List.unmodifiable(drafts);
    }
  }

  Future<void> _change(
    ServerClient client,
    void Function(List<PendingAnnotation>) update,
  ) {
    final storeFuture = ref.read(libraryStoreProvider.future);
    return _serialize(() async {
      final store = await storeFuture;
      final server = client.config.normalizedBaseUrl;
      final drafts = await _read(store, server);
      update(drafts);
      await store.writeReaderCache(server, 'annotation-outbox', {
        'entries': drafts.map((draft) => draft.toJson()).toList(),
      });
      _publish(client, drafts);
    });
  }

  Future<void> enqueue(PendingAnnotation draft) async {
    final client = ref.read(serverClientProvider);
    if (client == null) throw ServerException('尚未配置服务器');
    await _change(client, (drafts) {
      if (drafts.any((entry) => entry.id == draft.id)) {
        throw ServerException('这条标注已有待同步的修改');
      }
      drafts.add(draft);
    });
    if (ref.mounted) unawaited(sync());
  }

  Future<void> discard(PendingAnnotation draft) async {
    final client = ref.read(serverClientProvider);
    if (client == null || draft.error == null) return;
    await _change(
      client,
      (drafts) => drafts.removeWhere(
        (entry) => entry.id == draft.id && entry.error != null,
      ),
    );
  }

  Future<void> sync({bool force = false}) {
    final client = ref.read(serverClientProvider);
    if (client == null) return Future.value();
    final active = _syncing;
    if (active != null) {
      if (identical(client, _syncClient)) return active;
      return active.then((_) {
        if (ref.mounted) return sync(force: true);
      });
    }
    final retryAt = _retryAt;
    if (!force && retryAt != null && DateTime.now().isBefore(retryAt)) {
      return Future.value();
    }
    final operation = _sync(client).whenComplete(() {
      _syncing = null;
      _syncClient = null;
    });
    _syncing = operation;
    _syncClient = client;
    return operation;
  }

  Future<void> _sync(ServerClient client) async {
    try {
      final store = await ref.read(libraryStoreProvider.future);
      final server = client.config.normalizedBaseUrl;
      final snapshot = await _serialize(() => _read(store, server));
      _publish(client, snapshot);
      for (final draft in snapshot.where((entry) => entry.error == null)) {
        if (!ref.mounted ||
            !identical(client, ref.read(serverClientProvider))) {
          return;
        }
        try {
          await _send(client, draft);
          if (!ref.mounted) return;
          await _change(
            client,
            (drafts) => drafts.removeWhere((entry) => entry.id == draft.id),
          );
          if (ref.mounted &&
              identical(client, ref.read(serverClientProvider))) {
            ref.invalidate(annotationsProvider(draft.docId));
          }
        } on ServerException catch (error) {
          if (error.isTransient ||
              error.statusCode == 401 ||
              error.statusCode == 403) {
            _delayRetry();
            return;
          }
          if (!ref.mounted) return;
          await _change(client, (drafts) {
            final index = drafts.indexWhere((entry) => entry.id == draft.id);
            if (index >= 0) {
              drafts[index] = PendingAnnotation.failed(error.message, draft);
            }
          });
          if (ref.mounted &&
              identical(client, ref.read(serverClientProvider))) {
            ref.invalidate(annotationsProvider(draft.docId));
          }
        }
      }
      _failures = 0;
      _retryAt = null;
    } catch (_) {
      // Leave durable drafts in place when disk access or a response fails.
      _delayRetry();
    }
  }

  void _delayRetry() {
    _failures = min(_failures + 1, 5);
    _retryAt = DateTime.now().add(
      Duration(seconds: 2 << _failures, milliseconds: Random().nextInt(1000)),
    );
  }

  Future<void> _send(ServerClient client, PendingAnnotation draft) async {
    // Read before sending so an operation committed before a lost response can
    // be acknowledged without reapplying it or overwriting another device.
    final current = await client.fetchItemAnnotations(draft.itemId);
    if (current['doc_id'] != draft.docId) {
      throw ServerException('原文版本已变更，请核对锚点后重新标注', statusCode: 412);
    }
    final remote = readerRecords(current['annotations'])
        .where((mark) => mark['annotation_id'] == draft.id)
        .firstOrNull;
    final body = draft.body;
    if (body == null) {
      if (remote == null) return;
      await client.deleteAnnotation(
        itemId: draft.itemId,
        annotationId: draft.id,
        expectedUpdatedAt: draft.expectedUpdatedAt!,
      );
      return;
    }

    if (remote != null && _sameAnnotation(remote, body)) return;
    if (remote != null && draft.expectedUpdatedAt == null) {
      throw ServerException('该标注已在其他设备修改', statusCode: 412);
    }
    await client.saveAnnotation(
      itemId: draft.itemId,
      docId: draft.docId,
      annotation: body,
      expectedUpdatedAt: draft.expectedUpdatedAt,
    );
  }

  bool _sameAnnotation(
    Map<String, dynamic> remote,
    Map<String, dynamic> local,
  ) => const [
    'type',
    'section_id',
    'text_ref',
    'note',
    'label',
    'status',
    'color',
  ].every((key) => remote[key] == local[key]);
}
