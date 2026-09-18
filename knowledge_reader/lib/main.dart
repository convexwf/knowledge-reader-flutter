import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'app/theme.dart';
import 'application/annotation_outbox.dart';
import 'application/providers.dart';
import 'application/reader_content_providers.dart';
import 'features/settings/settings_page.dart';
import 'features/workspace/reader_workspace_page.dart';

void main() {
  runApp(const ProviderScope(child: KnowledgeReaderApp()));
}

final _routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/library',
    routes: [
      GoRoute(
        path: '/library',
        builder: (context, state) => const ReaderWorkspacePage(),
      ),
      GoRoute(
        path: '/reader/:itemId',
        builder: (context, state) => ReaderWorkspacePage(
          initialItemId: Uri.decodeComponent(
            state.pathParameters['itemId'] ?? '',
          ),
        ),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsPage(),
      ),
      GoRoute(
        path: '/settings/server',
        builder: (context, state) => const SettingsPage(focusServer: true),
      ),
    ],
  );
});

class KnowledgeReaderApp extends ConsumerStatefulWidget {
  const KnowledgeReaderApp({super.key});

  @override
  ConsumerState<KnowledgeReaderApp> createState() => _KnowledgeReaderAppState();
}

class _KnowledgeReaderAppState extends ConsumerState<KnowledgeReaderApp>
    with WidgetsBindingObserver {
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startRetryTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(ref.read(annotationOutboxProvider.notifier).sync());
      }
    });
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _startRetryTimer() {
    _retryTimer ??= Timer.periodic(const Duration(seconds: 12), (_) {
      ref.read(readerRefreshProvider).retryFailed();
      if (ref
          .read(annotationOutboxProvider)
          .any((draft) => draft.error == null)) {
        unawaited(ref.read(annotationOutboxProvider.notifier).sync());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startRetryTimer();
      ref.invalidate(collectionsProvider);
      ref.invalidate(translationProvider);
      ref.invalidate(annotationsProvider);
      ref.read(readerProvider.notifier).refreshProgress();
      unawaited(ref.read(annotationOutboxProvider.notifier).sync(force: true));
    } else {
      _retryTimer?.cancel();
      _retryTimer = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(serverClientProvider, (previous, next) {
      if (next != null && !identical(previous, next)) {
        unawaited(
          ref.read(annotationOutboxProvider.notifier).sync(force: true),
        );
      }
    });
    final preferences =
        ref.watch(preferencesProvider).value ?? const ReaderPreferences();
    return MaterialApp.router(
      title: 'Knowledge Reader',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(preferences.theme),
      routerConfig: ref.watch(_routerProvider),
    );
  }
}
