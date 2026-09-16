import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/model/catalog.dart';
import 'storage_providers.dart';

const maxReaderTabs = 5;

class ReaderLocation {
  const ReaderLocation({
    this.sectionIndex = 0,
    this.sectionId,
    this.alignment = 0,
  });

  final int sectionIndex;
  final String? sectionId;
  final double alignment;

  Map<String, dynamic> toJson() => {
    'sectionIndex': sectionIndex,
    if (sectionId != null) 'sectionId': sectionId,
    'alignment': alignment,
  };

  factory ReaderLocation.fromJson(Map<String, dynamic> json) => ReaderLocation(
    sectionIndex: (json['sectionIndex'] as int?) ?? 0,
    sectionId: json['sectionId'] as String?,
    alignment: ((json['alignment'] as num?)?.toDouble() ?? 0)
        .clamp(0, 1)
        .toDouble(),
  );
}

class ReaderTab {
  const ReaderTab({
    required this.id,
    this.item,
    this.contentHash,
    this.location,
    this.locationItemId,
  });

  final String id;
  final CatalogItem? item;
  final String? contentHash;
  final ReaderLocation? location;
  final String? locationItemId;

  bool get isReader => item != null;
  String get label =>
      item?.title.isNotEmpty == true ? item!.title : item?.itemId ?? '知识库';

  ReaderTab copyWith({
    CatalogItem? item,
    String? contentHash,
    ReaderLocation? location,
    String? locationItemId,
    bool clearReader = false,
    bool clearLocation = false,
  }) => ReaderTab(
    id: id,
    item: clearReader ? null : item ?? this.item,
    contentHash: clearReader ? null : contentHash ?? this.contentHash,
    location: clearLocation ? null : location ?? this.location,
    locationItemId: clearLocation
        ? null
        : locationItemId ?? this.locationItemId,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    if (item != null) 'item': item!.toJson(),
    if (contentHash != null) 'contentHash': contentHash,
    if (location != null) 'location': location!.toJson(),
    if (locationItemId != null) 'locationItemId': locationItemId,
  };

  factory ReaderTab.fromJson(Map<String, dynamic> json) {
    final rawItem = json['item'];
    final rawLocation = json['location'];
    final itemJson = rawItem is Map ? _stringMap(rawItem) : null;
    final rawLocationItemId = json['locationItemId'];
    final itemId = itemJson == null ? null : itemJson['itemId'] as String?;
    return ReaderTab(
      id: json['id'] as String,
      item: itemJson == null ? null : CatalogItem.fromJson(itemJson),
      contentHash: json['contentHash'] as String?,
      location: rawLocation is Map
          ? ReaderLocation.fromJson(_stringMap(rawLocation))
          : null,
      locationItemId: rawLocationItemId is String ? rawLocationItemId : itemId,
    );
  }
}

class ReaderTabsState {
  const ReaderTabsState({required this.tabs, required this.activeTabId});

  final List<ReaderTab> tabs;
  final String activeTabId;

  ReaderTab? get activeTab =>
      tabs.where((tab) => tab.id == activeTabId).firstOrNull;

  ReaderTabsState copyWith({List<ReaderTab>? tabs, String? activeTabId}) =>
      ReaderTabsState(
        tabs: tabs ?? this.tabs,
        activeTabId: activeTabId ?? this.activeTabId,
      );
}

class ReaderTabsNotifier extends AsyncNotifier<ReaderTabsState> {
  Future<void> _writeQueue = Future<void>.value();
  Timer? _locationWriteTimer;

  @override
  Future<ReaderTabsState> build() async {
    ref.onDispose(() => _locationWriteTimer?.cancel());
    final store = await ref.watch(libraryStoreProvider.future);
    final json = await store.readReaderTabs();
    final rawTabs = json?['tabs'];
    final parsedTabs = rawTabs is List
        ? rawTabs
              .whereType<Map>()
              .map((entry) {
                try {
                  return ReaderTab.fromJson(_stringMap(entry));
                } catch (_) {
                  return null;
                }
              })
              .whereType<ReaderTab>()
              .toList(growable: false)
        : <ReaderTab>[];
    final seenIds = <String>{};
    final tabs = parsedTabs
        .where((tab) => seenIds.add(tab.id))
        .take(maxReaderTabs)
        .toList(growable: false);
    if (tabs.isEmpty) {
      final tab = ReaderTab(id: _newTabId());
      return ReaderTabsState(tabs: [tab], activeTabId: tab.id);
    }
    final rawActiveTabId = json?['activeTabId'];
    final requestedActiveId = rawActiveTabId is String ? rawActiveTabId : null;
    final activeTabId = tabs.any((tab) => tab.id == requestedActiveId)
        ? requestedActiveId!
        : tabs.first.id;
    return ReaderTabsState(tabs: tabs, activeTabId: activeTabId);
  }

  bool addTab() {
    final current = state.value;
    if (current == null || current.tabs.length >= maxReaderTabs) return false;
    final tab = ReaderTab(id: _newTabId());
    state = AsyncData(
      current.copyWith(tabs: [...current.tabs, tab], activeTabId: tab.id),
    );
    _schedulePersist();
    return true;
  }

  void selectTab(String tabId) {
    final current = state.value;
    if (current == null ||
        !current.tabs.any((tab) => tab.id == tabId) ||
        current.activeTabId == tabId) {
      return;
    }
    state = AsyncData(current.copyWith(activeTabId: tabId));
    _schedulePersist();
  }

  void closeTab(String tabId) {
    final current = state.value;
    if (current == null) return;
    final index = current.tabs.indexWhere((tab) => tab.id == tabId);
    if (index < 0) return;
    final tabs = [...current.tabs]..removeAt(index);
    if (tabs.isEmpty) {
      final tab = ReaderTab(id: _newTabId());
      state = AsyncData(ReaderTabsState(tabs: [tab], activeTabId: tab.id));
    } else {
      final active = current.activeTabId == tabId
          ? tabs[index == 0 ? 0 : index - 1]
          : current.activeTab!;
      state = AsyncData(current.copyWith(tabs: tabs, activeTabId: active.id));
    }
    _schedulePersist();
  }

  void showLibrary(String tabId) {
    final current = state.value;
    if (current == null) return;
    final index = current.tabs.indexWhere((tab) => tab.id == tabId);
    if (index < 0 || !current.tabs[index].isReader) return;
    final tabs = [...current.tabs];
    tabs[index] = tabs[index].copyWith(clearReader: true);
    state = AsyncData(current.copyWith(tabs: tabs));
    _schedulePersist();
  }

  bool openItem(String tabId, CatalogItem item, String contentHash) {
    final current = state.value;
    if (current == null) return false;
    final existingIndex = current.tabs.indexWhere(
      (tab) => tab.id != tabId && tab.item?.itemId == item.itemId,
    );
    if (existingIndex >= 0) {
      final existing = current.tabs[existingIndex];
      final tabs = [...current.tabs];
      tabs[existingIndex] = existing.copyWith(
        item: item,
        contentHash: contentHash,
        clearLocation: existing.locationItemId != item.itemId,
      );
      state = AsyncData(current.copyWith(tabs: tabs, activeTabId: existing.id));
      _schedulePersist();
      return false;
    }
    final index = current.tabs.indexWhere((tab) => tab.id == tabId);
    if (index < 0) return false;
    final tabs = [...current.tabs];
    tabs[index] = tabs[index].copyWith(
      item: item,
      contentHash: contentHash,
      clearLocation: tabs[index].locationItemId != item.itemId,
    );
    state = AsyncData(current.copyWith(tabs: tabs));
    _schedulePersist();
    return true;
  }

  void updateLocation(String tabId, String itemId, ReaderLocation location) {
    if (!ref.mounted) return;
    final current = state.value;
    if (current == null) return;
    final index = current.tabs.indexWhere(
      (tab) => tab.id == tabId && tab.item?.itemId == itemId,
    );
    if (index < 0) return;
    final tabs = [...current.tabs];
    tabs[index] = tabs[index].copyWith(
      location: location,
      locationItemId: itemId,
    );
    state = AsyncData(current.copyWith(tabs: tabs));
    _locationWriteTimer?.cancel();
    _locationWriteTimer = Timer(
      const Duration(milliseconds: 400),
      _schedulePersist,
    );
  }

  bool isItemOpen(String itemId) =>
      state.value?.tabs.any((tab) => tab.item?.itemId == itemId) ?? false;

  Set<String> protectedContentHashes(String itemId) =>
      state.value?.tabs
          .where((tab) => tab.item?.itemId == itemId && tab.contentHash != null)
          .map((tab) => tab.contentHash!)
          .toSet() ??
      const <String>{};

  Set<String> protectedItemIds() =>
      state.value?.tabs
          .map((tab) => tab.item?.itemId)
          .whereType<String>()
          .toSet() ??
      const <String>{};

  Future<void> persistNow() {
    _locationWriteTimer?.cancel();
    return _persist();
  }

  void _schedulePersist() => unawaited(_persist().catchError((_) {}));

  Future<void> _persist() {
    final current = state.value;
    if (current == null) return Future<void>.value();
    final json = {
      'schemaVersion': 1,
      'activeTabId': current.activeTabId,
      'tabs': current.tabs.map((tab) => tab.toJson()).toList(growable: false),
    };
    final operation = _writeQueue.then((_) async {
      final store = await ref.read(libraryStoreProvider.future);
      await store.writeReaderTabs(json);
    });
    _writeQueue = operation.catchError((_) {});
    return operation;
  }

  String _newTabId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${Random().nextInt(1 << 32).toRadixString(36)}';
}

final readerTabsProvider =
    AsyncNotifierProvider<ReaderTabsNotifier, ReaderTabsState>(
      ReaderTabsNotifier.new,
    );

Map<String, dynamic> _stringMap(Map value) =>
    value.map((key, item) => MapEntry('$key', item));
