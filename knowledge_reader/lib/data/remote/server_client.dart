import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../domain/model/catalog.dart';

class ServerConfig {
  const ServerConfig({required this.baseUrl, required this.token});

  final String baseUrl;
  final String token;

  String get normalizedBaseUrl {
    var value = baseUrl.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  bool get isConfigured => normalizedBaseUrl.isNotEmpty && token.isNotEmpty;

  Map<String, dynamic> toJson() => {'baseUrl': baseUrl, 'token': token};

  factory ServerConfig.fromJson(Map<String, dynamic> json) => ServerConfig(
        baseUrl: (json['baseUrl'] ?? '') as String,
        token: (json['token'] ?? '') as String,
      );
}

class ServerException implements Exception {
  ServerException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => 'ServerException(${statusCode ?? '-'}): $message';
}

class ReadingProgressConflictException extends ServerException {
  ReadingProgressConflictException(this.currentProgress)
      : super('阅读进度已在其他设备更新', statusCode: 409);

  final ReadingProgressSnapshot? currentProgress;
}

class ServerHealth {
  const ServerHealth({required this.service, required this.version});

  final String service;
  final String version;
}

class CatalogFetchResult {
  const CatalogFetchResult({this.snapshot, this.etag});

  final CatalogSnapshot? snapshot;
  final String? etag;

  bool get notModified => snapshot == null;
}

class PackageFetchResult {
  const PackageFetchResult({required this.notModified, this.etag, this.file});

  final bool notModified;
  final String? etag;
  final File? file;
}

/// Thin typed wrapper over the server's reader API.
class ServerClient {
  ServerClient({required this.config, Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 30),
              validateStatus: (status) => status != null && (status < 400 || status == 304),
            )) {
    _dio.options.baseUrl = config.normalizedBaseUrl;
    _dio.options.headers['authorization'] = 'Bearer ${config.token}';
  }

  final ServerConfig config;
  final Dio _dio;

  Future<ServerHealth> health() async {
    final response = await _get('/api/health');
    final data = _asMap(response.data);
    return ServerHealth(
      service: '${data['service'] ?? 'knowledge-ingest-server'}',
      version: '${data['version'] ?? 'unknown'}',
    );
  }

  /// Fetches the catalog snapshot; returns `notModified` for a 304 response.
  Future<CatalogFetchResult> fetchCatalog({String? etag}) async {
    final response = await _get(
      '/api/sync/catalog',
      options: Options(headers: _ifNoneMatch(etag)),
    );
    final responseEtag = _etagOf(response.headers);
    if (response.statusCode == 304) {
      return CatalogFetchResult(etag: responseEtag ?? etag);
    }
    final snapshot = CatalogSnapshot.fromJson(_asMap(response.data));
    if (snapshot.schemaVersion != 2) {
      throw ServerException('unsupported catalog schema ${snapshot.schemaVersion}');
    }
    return CatalogFetchResult(snapshot: snapshot, etag: responseEtag);
  }

  Future<Map<String, dynamic>> fetchCollections() async =>
      _asMap((await _get('/api/sync/collections')).data);

  Future<({Map<String, dynamic>? bundle, String? etag})> fetchTranslation(
    String docId,
    String language, {
    String? etag,
  }) async {
    final response = await _get(
      '/api/documents/${Uri.encodeComponent(docId)}/translations',
      queryParameters: {'target_lang': language},
      options: Options(headers: _ifNoneMatch(etag)),
    );
    return (
      bundle: response.statusCode == 304 ? null : _asMap(response.data),
      etag: _etagOf(response.headers) ?? (response.statusCode == 304 ? etag : null),
    );
  }

  Future<Map<String, dynamic>> fetchAnnotations(String docId) async =>
      _asMap((await _get('/api/documents/${Uri.encodeComponent(docId)}/annotations')).data);

  Future<void> saveAnnotation({
    required String itemId,
    required String docId,
    required Map<String, dynamic> annotation,
    String? expectedUpdatedAt,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        expectedUpdatedAt == null
            ? '/api/documents/${Uri.encodeComponent(docId)}/annotations'
            : '/api/items/${Uri.encodeComponent(itemId)}/annotations',
        data: annotation,
        options: _annotationWriteOptions(expectedUpdatedAt),
      );
      if (_asMap(response.data)['saved'] != true) {
        throw ServerException('此标注已存在或无法保存');
      }
    } on DioException catch (error) {
      throw _toServerException(error);
    }
  }

  Future<void> deleteAnnotation({
    required String itemId,
    required String annotationId,
    required String expectedUpdatedAt,
  }) async {
    try {
      await _dio.delete<dynamic>(
        '/api/items/${Uri.encodeComponent(itemId)}/annotations/${Uri.encodeComponent(annotationId)}',
        options: _annotationWriteOptions(expectedUpdatedAt),
      );
    } on DioException catch (error) {
      throw _toServerException(error);
    }
  }

  Options? _annotationWriteOptions(String? updatedAt) =>
      updatedAt == null
          ? null
          : Options(headers: {'if-match': jsonEncode(updatedAt)});

  Future<ReadingProgressSnapshot?> fetchReadingProgress(String itemId) async {
    final response = await _get('/api/items/${Uri.encodeComponent(itemId)}/reading-progress');
    final data = _asMap(response.data);
    return _parseProgress(data['progress']);
  }

  Future<ReadingProgressSnapshot> updateReadingProgress({
    required String itemId,
    required String? sectionId,
    required int expectedRevision,
  }) async {
    try {
      final response = await _dio.put<dynamic>(
        '/api/items/${Uri.encodeComponent(itemId)}/reading-progress',
        data: {'section_id': sectionId, 'expected_revision': expectedRevision},
      );
      final data = _asMap(response.data);
      final progress = _parseProgress(data['progress']);
      if (progress == null) throw ServerException('服务器未返回阅读进度');
      return progress;
    } on DioException catch (error) {
      throw _toServerException(error);
    }
  }

  /// Downloads an offline package into [target].
  Future<PackageFetchResult> downloadPackage({
    required String itemId,
    required File target,
    String? etag,
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      await target.parent.create(recursive: true);
      final response = await _dio.download(
        '/api/items/${Uri.encodeComponent(itemId)}/package',
        target.path,
        options: Options(
          headers: _ifNoneMatch(etag),
          receiveTimeout: const Duration(minutes: 10),
        ),
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
      );
      if (response.statusCode == 304) {
        if (await target.exists()) await target.delete();
        return PackageFetchResult(notModified: true, etag: _etagOf(response.headers) ?? etag);
      }
      return PackageFetchResult(
        notModified: false,
        etag: _etagOf(response.headers),
        file: target,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        if (await target.exists()) await target.delete();
        throw ServerException('下载已取消');
      }
      throw _toServerException(error);
    }
  }

  Future<Response<dynamic>> _get(
    String path, {
    Options? options,
    Map<String, dynamic>? queryParameters,
  }) async {
    try {
      return await _dio.get<dynamic>(path, options: options, queryParameters: queryParameters);
    } on DioException catch (error) {
      throw _toServerException(error);
    }
  }

  ServerException _toServerException(DioException error) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    if (status == 412 && data is Map && data['error'] == 'annotation_conflict') {
      return ServerException('标注已被修改，请查看最新内容后重试', statusCode: status);
    }
    if (status == 409 && data is Map && data['error'] == 'reading_progress_conflict') {
      return ReadingProgressConflictException(_parseProgress(data['currentProgress']));
    }
    if (data is Map && data['message'] is String) {
      return ServerException(data['message'] as String, statusCode: status);
    }
    // Map transport failures to short, actionable text: Dio's own messages run
    // to several lines and leak implementation detail into the UI.
    final message = switch (error.type) {
      DioExceptionType.connectionError => '无法连接到服务器，请检查地址与网络',
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        '连接超时，请稍后重试',
      DioExceptionType.badCertificate => '服务器证书校验失败',
      DioExceptionType.badResponse => '服务器返回错误${status == null ? '' : '（HTTP $status）'}',
      DioExceptionType.cancel => '请求已取消',
      _ => '网络请求失败，请检查地址与网络',
    };
    return ServerException(message, statusCode: status);
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.map((key, item) => MapEntry('$key', item));
    return const {};
  }

  static ReadingProgressSnapshot? _parseProgress(dynamic value) {
    if (value == null) return null;
    final progress = ReadingProgressSnapshot.fromJson(_asMap(value));
    if (progress.schemaVersion != 1 || progress.revision < 0) {
      throw ServerException('unsupported reading progress snapshot');
    }
    return progress;
  }

  static String? _etagOf(Headers? headers) {
    final value = headers?.value('etag');
    if (value == null) return null;
    return value;
  }

  /// `If-None-Match` requires quoted entity tags; callers may pass a raw
  /// content hash (for example straight from the catalog snapshot).
  static Map<String, dynamic>? _ifNoneMatch(String? etag) {
    if (etag == null || etag.isEmpty) return null;
    final trimmed = etag.trim();
    final quoted = trimmed.startsWith('"') || trimmed.startsWith('W/"') ? trimmed : '"$trimmed"';
    return {'if-none-match': quoted};
  }
}
