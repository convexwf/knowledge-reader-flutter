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
  bool get isTransient =>
      statusCode == null || statusCode == 408 || statusCode == 429 ||
      statusCode == 502 || statusCode == 503 || statusCode == 504;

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

  Future<({Map<String, dynamic>? data, String? etag})> fetchCollections({
    String? etag, CancelToken? cancelToken,
  }) => _conditionalSnapshot('/api/sync/collections', etag: etag, cancelToken: cancelToken);

  Future<({Map<String, dynamic>? data, String? etag})> fetchTranslation(
    String docId,
    String language, {
    String? etag,
    CancelToken? cancelToken,
  }) => _conditionalSnapshot(
    '/api/documents/${Uri.encodeComponent(docId)}/translations',
    queryParameters: {'target_lang': language}, etag: etag, cancelToken: cancelToken,
  );

  Future<({Map<String, dynamic>? data, String? etag})> fetchAnnotations(
    String docId, {String? etag, CancelToken? cancelToken}
  ) => _conditionalSnapshot(
    '/api/documents/${Uri.encodeComponent(docId)}/annotations', etag: etag, cancelToken: cancelToken,
  );

  Future<({Map<String, dynamic>? data, String? etag})> _conditionalSnapshot(
    String path, {
    String? etag, Map<String, dynamic>? queryParameters, CancelToken? cancelToken,
  }) async {
    final response = await _get(
      path, queryParameters: queryParameters, cancelToken: cancelToken,
      options: Options(headers: _ifNoneMatch(etag)),
    );
    return (
      data: response.statusCode == 304 ? null : _asMap(response.data),
      etag: _etagOf(response.headers) ?? (response.statusCode == 304 ? etag : null),
    );
  }

  Future<Map<String, dynamic>> fetchItemAnnotations(String itemId) async =>
      _asMap((await _get('/api/items/${Uri.encodeComponent(itemId)}/annotations')).data);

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
        throw ServerException('此标注已存在或无法保存', statusCode: 409);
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
    final validatorFile = File('${target.path}.resume');
    final scope = config.normalizedBaseUrl;
    final path = '/api/items/${Uri.encodeComponent(itemId)}/package';
    try {
      await target.parent.create(recursive: true);
      String? validator;
      if (await target.exists() && await validatorFile.exists()) {
        final metadata = _asMap(jsonDecode(await validatorFile.readAsString()));
        if (metadata['server'] == scope && metadata['item'] == itemId) {
          validator = metadata['etag'] as String?;
        }
      }
      var offset = validator == null ? 0 : await target.length();
      Future<Response<ResponseBody>> request() => _dio.get<ResponseBody>(
        path,
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: const Duration(minutes: 10),
          validateStatus: (code) => code == 200 || code == 206 || code == 304 || code == 416,
          headers: {
            'x-package-resume': '1',
            'accept-encoding': 'identity',
            ...?_ifNoneMatch(etag),
            if (offset > 0) 'range': 'bytes=$offset-',
            if (offset > 0) 'if-range': validator,
          },
        ),
        cancelToken: cancelToken,
      );
      var response = await request();
      if (response.statusCode == 416 && offset > 0) {
        await response.data?.stream.drain<void>();
        offset = 0;
        response = await request();
      }
      final zipEtag = _etagOf(response.headers);
      final contentEtag = response.headers.value('x-package-content-etag') ?? zipEtag;
      if (response.statusCode == 304) {
        await response.data?.stream.drain<void>();
        if (await target.exists()) await target.delete();
        if (await validatorFile.exists()) await validatorFile.delete();
        return PackageFetchResult(notModified: true, etag: contentEtag ?? etag);
      }

      final partial = response.statusCode == 206;
      final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
          .firstMatch(response.headers.value('content-range') ?? '');
      final total = partial && range != null
          ? int.parse(range.group(3)!)
          : int.tryParse(response.headers.value('content-length') ?? '') ?? -1;
      if (response.statusCode == 416 || partial &&
          (offset <= 0 || range == null || zipEtag != validator ||
              int.parse(range.group(1)!) != offset ||
              int.parse(range.group(2)!) != total - 1 || total <= offset)) {
        await response.data?.stream.listen(null).cancel();
        if (await validatorFile.exists()) await validatorFile.delete();
        throw ServerException('服务器返回了无效的续传范围');
      }
      if (!partial) {
        if (await validatorFile.exists()) await validatorFile.delete();
        offset = 0;
      }
      final file = await target.open(mode: partial ? FileMode.append : FileMode.write);
      try {
        if (!partial && zipEtag != null && zipEtag.startsWith('"zip-')) {
          await validatorFile.writeAsString(jsonEncode({
            'server': scope, 'item': itemId, 'etag': zipEtag,
          }), flush: true);
        }
        onProgress?.call(offset, total);
        var received = offset;
        await for (final chunk in response.data!.stream) {
          await file.writeFrom(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        if (total >= 0 && received != total) {
          throw ServerException('下载未完成，可以继续下载');
        }
        await file.flush();
      } finally {
        await file.close();
      }
      if (await validatorFile.exists()) await validatorFile.delete();
      return PackageFetchResult(notModified: false, etag: contentEtag, file: target);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        if (await validatorFile.exists()) await validatorFile.delete();
        if (await target.exists()) await target.delete();
        throw ServerException('下载已取消');
      }
      throw _toServerException(error);
    } on FormatException {
      if (await validatorFile.exists()) await validatorFile.delete();
      throw ServerException('续传状态已重置，请重试');
    } on SocketException {
      throw ServerException('连接中断，可以继续下载');
    } on HttpException {
      throw ServerException('连接中断，可以继续下载');
    }
  }

  Future<Response<dynamic>> _get(
    String path, {
    Options? options,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
  }) async {
    try {
      return await _dio.get<dynamic>(path, options: options, queryParameters: queryParameters, cancelToken: cancelToken);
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
