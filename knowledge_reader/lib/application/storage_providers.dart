import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local/library_store.dart';

/// Shared, lazily created local library store.
final libraryStoreProvider = FutureProvider<LibraryStore>((ref) async => LibraryStore.open());
