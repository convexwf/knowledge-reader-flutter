import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../domain/model/document.dart';

class ReaderOutlineDrawer extends StatefulWidget {
  const ReaderOutlineDrawer({
    super.key,
    required this.document,
    required this.outline,
    required this.readerTheme,
    required this.onSelect,
  });

  final KnowledgeDocument document;
  final DocumentOutline outline;
  final ReaderTheme readerTheme;
  final void Function(int listIndex) onSelect;

  @override
  State<ReaderOutlineDrawer> createState() => _ReaderOutlineDrawerState();
}

class _ReaderOutlineDrawerState extends State<ReaderOutlineDrawer> {
  late List<_OutlineNode> _roots;
  late Set<int> _expandableEntryIndexes;
  late Set<int> _expandedEntryIndexes;
  late Map<String, int> _sectionIndexes;

  @override
  void initState() {
    super.initState();
    _resetTree();
  }

  @override
  void didUpdateWidget(covariant ReaderOutlineDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document != widget.document ||
        oldWidget.outline != widget.outline) {
      _resetTree();
    }
  }

  void _resetTree() {
    _roots = _buildOutlineTree(widget.outline.entries);
    _sectionIndexes = <String, int>{};
    for (var index = 0; index < widget.document.sections.length; index++) {
      final section = widget.document.sections[index];
      final sectionId = section.sectionId;
      final anchorId = section.anchorId;
      if (sectionId != null) {
        _sectionIndexes.putIfAbsent(sectionId, () => index);
      }
      if (anchorId != null) {
        _sectionIndexes.putIfAbsent(anchorId, () => index);
      }
    }
    _expandableEntryIndexes = <int>{};
    void collectExpandable(List<_OutlineNode> nodes) {
      for (final node in nodes) {
        if (node.children.isNotEmpty) {
          _expandableEntryIndexes.add(node.entryIndex);
          collectExpandable(node.children);
        }
      }
    }

    collectExpandable(_roots);
    _expandedEntryIndexes = Set<int>.of(_expandableEntryIndexes);
  }

  List<_VisibleOutlineNode> _visibleNodes() {
    final result = <_VisibleOutlineNode>[];
    void append(List<_OutlineNode> nodes, int depth) {
      for (final node in nodes) {
        result.add(_VisibleOutlineNode(node, depth));
        if (_expandedEntryIndexes.contains(node.entryIndex)) {
          append(node.children, depth + 1);
        }
      }
    }

    append(_roots, 0);
    return result;
  }

  void _toggleAll() {
    setState(() {
      if (_expandedEntryIndexes.length == _expandableEntryIndexes.length) {
        _expandedEntryIndexes.clear();
      } else {
        _expandedEntryIndexes = Set<int>.of(_expandableEntryIndexes);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.readerTheme;
    final colors = Theme.of(context).colorScheme;
    final width = math.min(MediaQuery.sizeOf(context).width * 0.88, 420.0);
    final allExpanded =
        _expandedEntryIndexes.length == _expandableEntryIndexes.length;
    final visibleNodes = _visibleNodes();

    return Drawer(
      width: width,
      backgroundColor: theme.background,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(22)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            _header(theme, colors, allExpanded),
            Divider(height: 1, color: theme.divider),
            Expanded(
              child: widget.outline.entries.isEmpty
                  ? _emptyState(theme)
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      itemCount: visibleNodes.length,
                      itemBuilder: (context, index) {
                        final visible = visibleNodes[index];
                        return _outlineRow(visible, theme);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(ReaderTheme theme, ColorScheme colors, bool allExpanded) {
    final headerBackground = Color.alphaBlend(
      colors.primary.withValues(alpha: 0.07),
      theme.background,
    );
    return Container(
      color: headerBackground,
      padding: const EdgeInsets.fromLTRB(18, 16, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.format_list_bulleted, color: colors.primary),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  '阅读目录',
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.1,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _expandableEntryIndexes.isEmpty ? null : _toggleAll,
                icon: Icon(
                  allExpanded ? Icons.unfold_less : Icons.unfold_more,
                  size: 18,
                ),
                label: Text(allExpanded ? '全部收起' : '全部展开'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 7),
                  textStyle: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            widget.document.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: theme.muted, fontSize: 13, height: 1.35),
          ),
          const SizedBox(height: 5),
          Text(
            '${widget.outline.entries.length} 个标题',
            style: TextStyle(color: theme.muted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(ReaderTheme theme) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.subject, size: 38, color: theme.muted),
          const SizedBox(height: 10),
          Text('本文档没有标题', style: TextStyle(color: theme.muted)),
        ],
      ),
    ),
  );

  Widget _outlineRow(_VisibleOutlineNode visible, ReaderTheme theme) {
    final node = visible.node;
    final sectionIndex = node.entry.target == 'top'
        ? -1
        : _sectionIndexes[node.entry.target] ?? -1;
    final isAvailable =
        node.entry.target == 'top' ||
        _sectionIndexes.containsKey(node.entry.target);
    final listIndex = sectionIndex < 0 ? 0 : sectionIndex + 1;
    final hasChildren = node.children.isNotEmpty;
    final isExpanded = _expandedEntryIndexes.contains(node.entryIndex);
    final textColor = isAvailable ? theme.foreground : theme.muted;
    final depth = math.min(visible.depth, 5);

    return Padding(
      padding: EdgeInsets.fromLTRB(12 + depth * 14.0, 1, 12, 1),
      child: Row(
        children: [
          SizedBox(
            width: 30,
            height: 42,
            child: hasChildren
                ? IconButton(
                    tooltip: isExpanded ? '收起' : '展开',
                    onPressed: () => setState(() {
                      if (isExpanded) {
                        _expandedEntryIndexes.remove(node.entryIndex);
                      } else {
                        _expandedEntryIndexes.add(node.entryIndex);
                      }
                    }),
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    iconSize: 19,
                    color: theme.muted,
                    icon: Icon(
                      isExpanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.chevron_right_rounded,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: isAvailable ? () => widget.onSelect(listIndex) : null,
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 42),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        node.entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor,
                          fontSize: visible.depth == 0 ? 14 : 13,
                          height: 1.25,
                          fontWeight: visible.depth == 0
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OutlineNode {
  const _OutlineNode({
    required this.entry,
    required this.entryIndex,
    required this.children,
  });

  final DocumentOutlineEntry entry;
  final int entryIndex;
  final List<_OutlineNode> children;
}

class _VisibleOutlineNode {
  const _VisibleOutlineNode(this.node, this.depth);

  final _OutlineNode node;
  final int depth;
}

List<_OutlineNode> _buildOutlineTree(List<DocumentOutlineEntry> entries) {
  final roots = <_MutableOutlineNode>[];
  final stack = <_MutableOutlineNode>[];

  for (var index = 0; index < entries.length; index++) {
    final node = _MutableOutlineNode(entries[index], index);
    while (stack.isNotEmpty && stack.last.entry.level >= node.entry.level) {
      stack.removeLast();
    }
    if (stack.isEmpty) {
      roots.add(node);
    } else {
      stack.last.children.add(node);
    }
    stack.add(node);
  }

  return roots.map((node) => node.freeze()).toList(growable: false);
}

class _MutableOutlineNode {
  _MutableOutlineNode(this.entry, this.entryIndex);

  final DocumentOutlineEntry entry;
  final int entryIndex;
  final List<_MutableOutlineNode> children = [];

  _OutlineNode freeze() => _OutlineNode(
    entry: entry,
    entryIndex: entryIndex,
    children: children.map((node) => node.freeze()).toList(growable: false),
  );
}
