import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/annotation_outbox.dart';
import '../../application/reader_content_providers.dart';
import '../../data/remote/server_client.dart';
import '../../domain/model/reader_content.dart';

String annotationLabel(String type) => switch (type) {
  'highlight' => '高亮',
  'note' => '笔记',
  'todo' => '待办',
  'bookmark' => '书签',
  'summary' => '摘要',
  'tag' => '标签',
  _ => '标注',
};

class AnnotationSelection extends StatefulWidget {
  const AnnotationSelection({
    super.key,
    required this.child,
    required this.onMark,
  });

  final Widget child;
  final void Function(String type, String quote) onMark;

  @override
  State<AnnotationSelection> createState() => _AnnotationSelectionState();
}

class _AnnotationSelectionState extends State<AnnotationSelection> {
  String _selected = '';

  @override
  Widget build(BuildContext context) => SelectionArea(
    onSelectionChanged: (selection) =>
        _selected = selection?.plainText.trim() ?? '',
    contextMenuBuilder: (context, region) {
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: region.contextMenuAnchors,
        buttonItems: [
          if (_selected.isNotEmpty)
            for (final type in ['highlight', 'note', 'todo'])
              ContextMenuButtonItem(
                label: annotationLabel(type),
                onPressed: () {
                  final selected = _selected;
                  if (selected.isEmpty) return;
                  ContextMenuController.removeAny();
                  region.clearSelection();
                  widget.onMark(type, selected);
                },
              ),
          ...region.contextMenuButtonItems,
        ],
      );
    },
    child: widget.child,
  );
}

Future<void> createReaderAnnotation(
  BuildContext context,
  WidgetRef ref, {
  required String itemId,
  required String docId,
  required String sectionId,
  required String type,
  String? quote,
}) async {
  final outbox = ref.read(annotationOutboxProvider.notifier);
  final snackbar = ScaffoldMessenger.of(context);
  String? note;
  if (type == 'note' || type == 'todo') {
    note = await _editText(context, type);
    if (note == null || !context.mounted) return;
  }

  final now = DateTime.now().toUtc().toIso8601String();
  final random = Random.secure();
  final id = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  try {
    await outbox.enqueue(
      PendingAnnotation(
        itemId: itemId,
        docId: docId,
        id: id,
        body: {
          'annotation_id': id,
          'doc_id': docId,
          'section_id': sectionId,
          'type': type,
          'created_at': now,
          'updated_at': now,
          'created_by': {'name': 'Flutter Reader', 'source': 'system'},
          if (quote != null)
            'text_ref': String.fromCharCodes(quote.runes.take(500)),
          'note': ?note,
          if (type == 'todo') 'status': 'open',
        },
      ),
    );
    if (!context.mounted) return;
    snackbar.showSnackBar(
      SnackBar(content: Text('已保存${annotationLabel(type)}，待同步')),
    );
  } catch (error) {
    if (context.mounted) {
      snackbar.showSnackBar(
        SnackBar(
          content: Text(error is ServerException ? error.message : '无法保存本地标注'),
        ),
      );
    }
  }
}

Future<String?> _editText(
  BuildContext context,
  String type, {
  String? initial,
}) => showDialog<String>(
  context: context,
  builder: (_) => _AnnotationTextDialog(type: type, initial: initial),
);

class _AnnotationTextDialog extends StatefulWidget {
  const _AnnotationTextDialog({required this.type, this.initial});

  final String type;
  final String? initial;

  @override
  State<_AnnotationTextDialog> createState() => _AnnotationTextDialogState();
}

class _AnnotationTextDialogState extends State<_AnnotationTextDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(annotationLabel(widget.type)),
    content: TextField(
      autofocus: true,
      controller: _text,
      minLines: 2,
      maxLines: 5,
      decoration: const InputDecoration(hintText: '内容'),
      onChanged: (_) => setState(() {}),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _text.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _text.text.trim()),
        child: const Text('保存'),
      ),
    ],
  );
}

class ReaderAnnotationsSheet extends ConsumerStatefulWidget {
  const ReaderAnnotationsSheet({
    super.key,
    required this.itemId,
    required this.docId,
    required this.currentSectionId,
    required this.onJump,
    this.focusSectionId,
  });

  final String itemId;
  final String docId;
  final String? currentSectionId;
  final void Function(String sectionId) onJump;
  final String? focusSectionId;

  @override
  ConsumerState<ReaderAnnotationsSheet> createState() =>
      _ReaderAnnotationsSheetState();
}

class _ReaderAnnotationsSheetState
    extends ConsumerState<ReaderAnnotationsSheet> {
  bool _saving = false;

  Future<void> _update(ReaderAnnotation mark, String action) async {
    final outbox = ref.read(annotationOutboxProvider.notifier);
    if (_saving) return;
    setState(() => _saving = true);
    try {
      if (action == 'delete') {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('删除这条标注？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        await outbox.enqueue(
          PendingAnnotation(
            itemId: widget.itemId,
            docId: widget.docId,
            id: mark.id,
            expectedUpdatedAt: mark.updatedAt,
          ),
        );
      } else {
        final note = action == 'edit'
            ? await _editText(context, mark.type, initial: mark.note)
            : null;
        if (!mounted || (action == 'edit' && note == null)) return;
        await outbox.enqueue(
          PendingAnnotation(
            itemId: widget.itemId,
            docId: widget.docId,
            id: mark.id,
            body: mark.edited(
              note: note,
              done: action == 'status' ? !mark.done : null,
            ),
            expectedUpdatedAt: mark.updatedAt,
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error is ServerException ? error.message : '无法保存本地标注'),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(annotationsProvider(widget.docId));
    final current = widget.currentSectionId;
    final focused = widget.focusSectionId;
    final pending = ref
        .watch(annotationOutboxProvider)
        .where(
          (entry) =>
              entry.docId == widget.docId &&
              (focused == null ||
                  entry.deleting ||
                  entry.body?['section_id'] == focused),
        )
        .toList();
    final outbox = ref.read(annotationOutboxProvider.notifier);
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '关闭',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Text(focused == null ? '标注' : '本段标注'),
        actions: [
          if (current != null)
            PopupMenuButton<String>(
              tooltip: '在当前段落添加标注',
              icon: const Icon(Icons.add),
              onSelected: (type) => createReaderAnnotation(
                context,
                ref,
                itemId: widget.itemId,
                docId: widget.docId,
                sectionId: current,
                type: type,
              ),
              itemBuilder: (_) => [
                for (final type in ['note', 'todo', 'bookmark'])
                  PopupMenuItem(
                    value: type,
                    child: Text(annotationLabel(type)),
                  ),
              ],
            ),
          IconButton(
            tooltip: '刷新标注',
            onPressed: state.isLoading || _saving
                ? null
                : () => ref.invalidate(annotationsProvider(widget.docId)),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (pending.isNotEmpty)
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                children: [
                  for (final draft in pending)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      tileColor: draft.error == null
                          ? colors.secondaryContainer
                          : colors.errorContainer,
                      title: Text(
                        draft.error ?? (draft.deleting ? '删除待同步' : '标注待同步'),
                      ),
                      subtitle: Text(
                        draft.body?['note'] as String? ??
                            draft.body?['text_ref'] as String? ??
                            annotationLabel(
                              draft.body?['type'] as String? ?? '',
                            ),
                      ),
                      trailing: draft.error == null
                          ? TextButton(
                              onPressed: () => outbox.sync(force: true),
                              child: const Text('重试'),
                            )
                          : TextButton(
                              onPressed: () => outbox.discard(draft),
                              child: const Text('放弃草稿'),
                            ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Text(
                  error is ServerException ? error.message : '无法加载标注',
                ),
              ),
              data: (all) {
                final marks = focused == null
                    ? all
                    : all
                          .where(
                            (mark) =>
                                mark.sectionId == focused && !mark.orphaned,
                          )
                          .toList();
                return marks.isEmpty
                    ? const Center(child: Text('暂无标注，可长按正文选中文字后添加。'))
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                        itemCount: marks.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final mark = marks[index];
                          return ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            tileColor: colors.surfaceContainerLow,
                            title: Text(
                              [
                                annotationLabel(mark.type),
                                if (mark.type == 'todo')
                                  mark.done ? '已完成' : '待完成',
                                if (mark.orphaned) '位置失效',
                              ].join(' · '),
                            ),
                            subtitle: Text(
                              [
                                if (mark.quote != null) mark.quote!,
                                if (mark.note != null) mark.note!,
                                if (mark.author != null) mark.author!,
                              ].join('\n'),
                            ),
                            onTap: mark.orphaned
                                ? null
                                : () {
                                    Navigator.pop(context);
                                    widget.onJump(mark.sectionId);
                                  },
                            trailing: PopupMenuButton<String>(
                              tooltip: '标注操作',
                              enabled:
                                  !_saving &&
                                  !pending.any((draft) => draft.id == mark.id),
                              onSelected: (action) => _update(mark, action),
                              itemBuilder: (_) => [
                                if ([
                                  'highlight',
                                  'note',
                                  'todo',
                                  'bookmark',
                                ].contains(mark.type))
                                  const PopupMenuItem(
                                    value: 'edit',
                                    child: Text('编辑'),
                                  ),
                                if (mark.type == 'todo')
                                  PopupMenuItem(
                                    value: 'status',
                                    child: Text(mark.done ? '重新打开' : '完成待办'),
                                  ),
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除'),
                                ),
                              ],
                            ),
                          );
                        },
                      );
              },
            ),
          ),
        ],
      ),
    );
  }
}
