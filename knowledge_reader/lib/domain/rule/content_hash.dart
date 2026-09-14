import 'dart:convert';

import 'package:crypto/crypto.dart';

/// A single file inside an offline package.
class PackageFile {
  const PackageFile({required this.path, required this.bytes});

  final String path;
  final List<int> bytes;
}

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Hashes package entries other than `outline.json` using the core v2 file
/// manifest algorithm. `manifest.json` is never passed by callers.
String corePackageContentHash(List<PackageFile> files) {
  final sorted = files
      .where((file) => file.path != 'outline.json' && file.path != 'manifest.json')
      .toList()
    ..sort((left, right) => left.path.compareTo(right.path));
  final manifest = sorted
      .map((file) => '${file.path}\u0000${sha256Hex(file.bytes)}\n')
      .join();
  return sha256Hex(utf8.encode(manifest));
}

/// Content hash defined by the server's reader package v2 contract.
///
/// The document package hash and the outline byte hash are combined with a
/// versioned prefix so any document or outline edit changes one contentHash.
String packageContentHash(List<PackageFile> files) {
  final outlines = files.where((file) => file.path == 'outline.json').toList();
  if (outlines.length != 1) {
    throw ArgumentError('package v2 requires exactly one outline.json');
  }
  final coreHash = corePackageContentHash(files);
  final outlineHash = sha256Hex(outlines.single.bytes);
  return sha256Hex(utf8.encode('knowledge-package-v2\n$coreHash\n$outlineHash\n'));
}

int packageContentBytes(List<PackageFile> files) =>
    files.fold(0, (total, file) => total + file.bytes.length);
