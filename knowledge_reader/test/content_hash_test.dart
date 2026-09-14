import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:knowledge_reader/domain/rule/content_hash.dart';

void main() {
  // Vector produced by the server implementation of the same contract
  // (apps/knowledge-ingest-server/src/package.ts) so both sides stay aligned.
  const serverVector = '1030d9363e1373a3c2b9d3291b4ece5a65affe5b0a46c729da8190c9f80ae84b';

  final entries = <PackageFile>[
    PackageFile(path: 'document.json', bytes: utf8.encode('{"doc_id":"x","sections":[]}')),
    PackageFile(path: 'markdown.md', bytes: utf8.encode('# title\n')),
    PackageFile(path: 'assets/a.png', bytes: const [1, 2, 3, 4]),
    PackageFile(path: 'outline.json', bytes: utf8.encode('{"docId":"x","entries":[],"formatVersion":1}\n')),
  ];

  test('content hash matches the server implementation', () {
    expect(packageContentHash(entries), serverVector);
  });

  test('content hash ignores entry order', () {
    final reversed = entries.reversed.toList(growable: false);
    expect(packageContentHash(reversed), serverVector);
  });

  test('content bytes count uncompressed sizes', () {
    expect(packageContentBytes(entries), 28 + 8 + 4 + 45);
  });
}
