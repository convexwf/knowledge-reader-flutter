import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Domain models mirroring the server document schema.
///
/// Field names follow the wire format (snake_case) so the mapping layer stays
/// obvious; Dart-style names are used for members consumed by widgets.
class KnowledgeDocument {
  const KnowledgeDocument({
    required this.docId,
    required this.meta,
    required this.sections,
  });

  final String docId;
  final DocumentMeta meta;
  final List<DocumentSection> sections;

  factory KnowledgeDocument.fromJson(Map<String, dynamic> json) {
    return KnowledgeDocument(
      docId: (json['doc_id'] ?? '') as String,
      meta: DocumentMeta.fromJson(_stringMap(json['meta'])),
      sections: ((json['sections'] ?? const []) as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(DocumentSection.fromJson)
          .toList(growable: false),
    );
  }

  String get title => meta.title;
}

/// Manually maintained outline shipped in the v2 offline package.
class DocumentOutline {
  const DocumentOutline({
    required this.formatVersion,
    required this.docId,
    required this.entries,
  });

  final int formatVersion;
  final String docId;
  final List<DocumentOutlineEntry> entries;

  factory DocumentOutline.fromJson(Map<String, dynamic> json) {
    final formatVersion = (json['formatVersion'] ?? 0) as int;
    final docId = (json['docId'] ?? '') as String;
    final rawEntries = json['entries'];
    if (formatVersion != 1 || rawEntries is! List<dynamic>) {
      throw const FormatException('unsupported or malformed outline.json');
    }
    final entries = <DocumentOutlineEntry>[];
    for (final rawEntry in rawEntries) {
      final entry = _stringMap(rawEntry);
      final title = entry['title'];
      final level = entry['level'];
      final target = entry['target'];
      if (title is! String ||
          title.trim().isEmpty ||
          level is! int ||
          level < 1 ||
          level > 6 ||
          target is! String ||
          target.trim().isEmpty) {
        throw const FormatException('outline.json contains an invalid entry');
      }
      entries.add(
        DocumentOutlineEntry(title: title, level: level, target: target),
      );
    }
    return DocumentOutline(
      formatVersion: formatVersion,
      docId: docId,
      entries: entries,
    );
  }
}

class DocumentOutlineEntry {
  const DocumentOutlineEntry({
    required this.title,
    required this.level,
    required this.target,
  });

  final String title;
  final int level;
  final String target;
}

class DocumentMeta {
  const DocumentMeta({
    required this.title,
    this.pageTitle,
    this.sourceUrl,
    this.authors = const [],
    this.language,
    this.sectionCount,
    this.assetCount,
  });

  final String title;
  final String? pageTitle;
  final String? sourceUrl;
  final List<String> authors;
  final String? language;
  final int? sectionCount;
  final int? assetCount;

  factory DocumentMeta.fromJson(Map<String, dynamic> json) {
    final source = _stringMap(json['source']);
    return DocumentMeta(
      title: (json['title'] ?? '') as String,
      pageTitle: json['page_title'] as String?,
      sourceUrl: source['url'] as String?,
      authors: ((json['authors'] ?? const []) as List<dynamic>)
          .whereType<String>()
          .toList(growable: false),
      language: json['language'] as String?,
      sectionCount: json['section_count'] as int?,
      assetCount: json['asset_count'] as int?,
    );
  }
}

/// Tolerant map conversion: `const {}` literals have the runtime type
/// `_ConstMap<dynamic, dynamic>` and cannot be cast to `Map<String, dynamic>`.
Map<String, dynamic> _stringMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, item) => MapEntry('$key', item));
  }
  return <String, dynamic>{};
}

/// Section types defined by the server document contract.
class SectionType {
  static const heading = 'heading';
  static const paragraph = 'paragraph';
  static const blockquote = 'blockquote';
  static const list = 'list';
  static const table = 'table';
  static const code = 'code';
  static const figure = 'figure';
}

class DocumentSection {
  const DocumentSection({
    required this.type,
    this.sectionId,
    this.anchorId,
    this.level,
    this.content,
    this.language,
    this.items = const [],
    this.rows = const [],
    this.assets = const [],
    this.renderedDiagram,
  });

  final String type;
  final String? sectionId;
  final String? anchorId;
  final int? level;
  final String? content;
  final String? language;
  final List<SectionListItem> items;
  final List<List<String>> rows;
  final List<SectionAsset> assets;
  final RenderedDiagram? renderedDiagram;

  factory DocumentSection.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] ?? const []) as List<dynamic>;
    final rawRows = (json['rows'] ?? const []) as List<dynamic>;
    return DocumentSection(
      type: (json['type'] ?? SectionType.paragraph) as String,
      sectionId: json['section_id'] as String?,
      anchorId: json['anchor_id'] as String?,
      level: json['level'] as int?,
      content: json['content'] as String?,
      language: json['language'] as String?,
      items: rawItems.map(SectionListItem.fromJson).toList(growable: false),
      rows: rawRows
          .whereType<List<dynamic>>()
          .map(
            (row) => row.map((cell) => '${cell ?? ''}').toList(growable: false),
          )
          .toList(growable: false),
      assets: ((json['assets'] ?? const []) as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(SectionAsset.fromJson)
          .toList(growable: false),
      renderedDiagram: RenderedDiagram.tryParse(json['rendered_diagram']),
    );
  }
}

class RenderedDiagram {
  const RenderedDiagram({
    required this.renderer,
    required this.rendererVersion,
    required this.renderConfigVersion,
    required this.sourceHash,
    required this.lightAssetId,
    required this.darkAssetId,
  });

  final String renderer;
  final String rendererVersion;
  final int renderConfigVersion;
  final String sourceHash;
  final String lightAssetId;
  final String darkAssetId;

  static RenderedDiagram? tryParse(dynamic value) {
    if (value is! Map) return null;
    final json = _stringMap(value);
    final renderer = json['renderer'];
    final rendererVersion = json['renderer_version'];
    final configVersion = json['render_config_version'];
    final sourceHash = json['source_hash'];
    final lightAssetId = json['light_asset_id'];
    final darkAssetId = json['dark_asset_id'];
    if (renderer != 'mermaid' ||
        rendererVersion is! String ||
        rendererVersion.isEmpty ||
        configVersion is! int ||
        configVersion < 1 ||
        sourceHash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sourceHash) ||
        lightAssetId is! String ||
        !RegExp(r'^[a-f0-9]{16}\.svg$').hasMatch(lightAssetId) ||
        darkAssetId is! String ||
        !RegExp(r'^[a-f0-9]{16}\.svg$').hasMatch(darkAssetId)) {
      return null;
    }
    return RenderedDiagram(
      renderer: renderer,
      rendererVersion: rendererVersion,
      renderConfigVersion: configVersion,
      sourceHash: sourceHash,
      lightAssetId: lightAssetId,
      darkAssetId: darkAssetId,
    );
  }

  bool matchesSection(DocumentSection section) {
    if (renderer != 'mermaid' ||
        rendererVersion != '12.2.0' ||
        renderConfigVersion != 1 ||
        section.type != SectionType.code ||
        section.language?.trim().toLowerCase() != 'mermaid') {
      return false;
    }
    final source = (section.content ?? '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    return sha256.convert(utf8.encode(source)).toString() == sourceHash;
  }
}

class SectionListItem {
  const SectionListItem({required this.text, this.children = const []});

  final String text;
  final List<SectionListItem> children;

  factory SectionListItem.fromJson(dynamic value) {
    if (value is String) {
      return SectionListItem(text: value);
    }
    if (value is Map<String, dynamic>) {
      return SectionListItem(
        text: (value['text'] ?? '') as String,
        children: ((value['items'] ?? const []) as List<dynamic>)
            .map(SectionListItem.fromJson)
            .toList(growable: false),
      );
    }
    return const SectionListItem(text: '');
  }
}

class SectionAsset {
  const SectionAsset({
    this.assetId,
    this.path,
    this.sourceUrl,
    this.alt,
    this.caption,
  });

  final String? assetId;
  final String? path;
  final String? sourceUrl;
  final String? alt;
  final String? caption;

  factory SectionAsset.fromJson(Map<String, dynamic> json) {
    return SectionAsset(
      assetId: json['asset_id'] as String?,
      path: json['path'] as String?,
      sourceUrl: json['source_url'] as String?,
      alt: json['alt'] as String?,
      caption: json['caption'] as String?,
    );
  }

  /// Asset id derived from a `assets/<assetId>` reference when `asset_id` is missing.
  String? get resolvedAssetId {
    final direct = assetId;
    if (direct != null && direct.isNotEmpty) return direct;
    final reference = path ?? sourceUrl;
    if (reference == null) return null;
    final match = RegExp(r'(?:^|/)assets/([^/]+)$').firstMatch(reference);
    return match?.group(1);
  }
}
