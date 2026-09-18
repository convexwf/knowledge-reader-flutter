import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/domain/model/document.dart';
import 'package:knowledge_reader/domain/model/reader_content.dart';

void main() {
  test('translations preserve the source anchor and structured blocks', () {
    final translation = ReaderTranslation.fromJson({
      'docId': 'v2',
      'schemaVersion': 1,
      'parts': [
        {
          'partIndex': 2,
          'status': 'pending',
          'endSectionId': 's-missing',
          'content': null,
        },
        {
          'partIndex': 1,
          'status': 'stale',
          'startSectionId': 's-start',
          'endSectionId': 'idx:3',
          'content': {
            'v': 1,
            'blocks': [
              {'k': 'h', 't': '标题', 'lvl': 2},
              {
                'k': 'ul',
                'items': [
                  {
                    't': '一级',
                    'items': ['二级'],
                  },
                ],
              },
              {
                'k': 'table',
                'rows': [
                  ['列名'],
                  ['单元格'],
                ],
              },
            ],
          },
        },
      ],
    });
    final anchor = ReaderTranslation.sectionKey(
      const DocumentSection(type: SectionType.paragraph),
      3,
    );
    expect(translation.byAnchor.keys, [anchor]);
    final part = translation.byAnchor[anchor]!.single;
    expect(part.stale, isTrue);
    expect(part.blocks.map((block) => block.type), [
      'heading',
      'list',
      'table',
    ]);
    expect(part.blocks.first.level, 2);
    expect(part.blocks[1].items.single.children.single.text, '二级');
    expect(part.blocks[2].rows.last.single, '单元格');
  });

  test('annotation edits preserve wire metadata and selection', () {
    final original = {
      'annotation_id': 'mark-1',
      'doc_id': 'original-doc',
      'section_id': 'section-2',
      'updated_at': '2026-12-22T04:00:00.000Z',
      'created_by': {'name': 'Original Author', 'source': 'extension'},
      'type': 'todo',
      'status': 'open',
      'text_ref': 'Passage',
      'note': 'Original note',
    };
    final mark = ReaderAnnotation.fromJson({
      ...original,
      'color': null,
      'label': null,
    });
    expect(mark.edited(note: 'Edited note', done: true), {
      ...original,
      'note': 'Edited note',
      'status': 'done',
    });
    expect(mark.note, 'Original note');
    expect(mark.done, isFalse);
  });
}
