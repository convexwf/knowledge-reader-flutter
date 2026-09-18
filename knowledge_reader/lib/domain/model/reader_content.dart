import 'document.dart';

List<Map<String, dynamic>> readerRecords(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>().toList() : [];

class ReaderCollection {
  ReaderCollection.fromJson(Map<String, dynamic> json)
    : id = (json['collection'] as Map)['collectionId'] as String,
      title = (json['collection'] as Map)['title'] as String,
      members = readerRecords(json['members'])
          .map(CollectionMember.fromJson)
          .toList(growable: false);

  final String id;
  final String title;
  final List<CollectionMember> members;
}

class CollectionMember {
  CollectionMember.fromJson(Map<String, dynamic> json)
    : itemId = json['memberItemId'] as String,
      depth = json['depth'] as int;

  final String itemId;
  final int depth;
}

/// Maps the server's blocks-v1 translation to the native document widgets.
class ReaderTranslation {
  ReaderTranslation.fromJson(Map<String, dynamic> json)
    : docId = json['docId'] as String,
      byAnchor = {} {
    if (json['schemaVersion'] != 1) {
      throw const FormatException('不支持此译文格式');
    }
    final parts = readerRecords(json['parts'])
      ..sort(
        (left, right) =>
            (left['partIndex'] as int).compareTo(right['partIndex'] as int),
      );
    for (final part in parts) {
      final content = part['content'];
      final anchor = part['endSectionId'];
      if ((part['status'] != 'done' && part['status'] != 'stale') ||
          content is! Map ||
          content['v'] != 1 ||
          anchor is! String) {
        continue;
      }
      final blocks = readerRecords(content['blocks'])
          .map(_translationSection)
          .whereType<DocumentSection>()
          .toList(growable: false);
      if (blocks.isEmpty) continue;
      (byAnchor[anchor] ??= []).add(
        TranslationPart(blocks: blocks, stale: part['status'] == 'stale'),
      );
    }
  }

  final String docId;
  final Map<String, List<TranslationPart>> byAnchor;

  static String sectionKey(DocumentSection section, int index) {
    final sectionId = section.sectionId?.trim();
    return sectionId == null || sectionId.isEmpty ? 'idx:$index' : sectionId;
  }
}

class TranslationPart {
  const TranslationPart({required this.blocks, required this.stale});

  final List<DocumentSection> blocks;
  final bool stale;
}

DocumentSection? _translationSection(Map<String, dynamic> block) {
  final type = switch (block['k']) {
    'h' => SectionType.heading,
    'p' || 'cap' => SectionType.paragraph,
    'bq' => SectionType.blockquote,
    'ul' => SectionType.list,
    'table' => SectionType.table,
    _ => null,
  };
  if (type == null) return null;
  final items = block['items'];
  return DocumentSection.fromJson({
    'type': type,
    'level': block['lvl'],
    'content': block['t'],
    'rows': block['rows'],
    if (items is List)
      'items': [
        for (final item in items)
          if (item is Map)
            {'text': item['t'], 'items': item['items']}
          else
            item,
      ],
  });
}

class ReaderAnnotation {
  ReaderAnnotation.fromJson(Map<String, dynamic> json)
    : _json = Map.unmodifiable(json);

  final Map<String, dynamic> _json;

  String get id => _json['annotation_id'] as String;
  String get sectionId => _json['section_id'] as String;
  String get type => _json['type'] as String;
  String get updatedAt => _json['updated_at'] as String;
  String? get quote => _json['text_ref'] as String?;
  String? get note => (_json['note'] ?? _json['label']) as String?;
  bool get orphaned => _json['orphaned'] == true;
  bool get done => _json['status'] == 'done';
  String? get author => (_json['created_by'] as Map?)?['name'] as String?;

  Map<String, dynamic> edited({String? note, bool? done}) => {
    // The read API exposes nullable database fields. The write API's
    // optional fields only accept their declared non-null values.
    for (final entry in _json.entries) entry.key: ?entry.value,
    (type == 'bookmark' ? 'label' : 'note'): ?note,
    if (done != null) 'status': done ? 'done' : 'open',
  };
}
