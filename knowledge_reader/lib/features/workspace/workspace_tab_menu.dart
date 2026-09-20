import 'package:flutter/material.dart';

import '../../application/reader_tabs.dart';

/// A compact tab switcher anchored to the active page's app bar.
class WorkspaceTabMenu extends StatefulWidget {
  const WorkspaceTabMenu({
    super.key,
    required this.tabs,
    required this.onSelect,
    required this.onAdd,
    required this.onClose,
  });

  final ReaderTabsState tabs;
  final ValueChanged<String> onSelect;
  final VoidCallback onAdd;
  final ValueChanged<ReaderTab> onClose;

  @override
  State<WorkspaceTabMenu> createState() => _WorkspaceTabMenuState();
}

class _WorkspaceTabMenuState extends State<WorkspaceTabMenu> {
  final MenuController _controller = MenuController();

  @override
  Widget build(BuildContext context) {
    final tabCount = widget.tabs.tabs.length;
    final canAdd = tabCount < maxReaderTabs;
    final colors = Theme.of(context).colorScheme;
    final screenSize = MediaQuery.sizeOf(context);
    final menuWidth = (screenSize.width - 24).clamp(0.0, 360.0);
    return MenuAnchor(
      controller: _controller,
      crossAxisUnconstrained: false,
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(colors.surfaceContainerLowest),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        alignment: AlignmentDirectional.bottomEnd,
        fixedSize: WidgetStatePropertyAll(Size.fromWidth(menuWidth)),
      ),
      menuChildren: [
        for (final tab in widget.tabs.tabs)
          _WorkspaceTabOption(
            key: ValueKey('workspace-tab-${tab.id}'),
            tab: tab,
            isActive: tab.id == widget.tabs.activeTabId,
            details: _details(tab),
            onSelect: () {
              widget.onSelect(tab.id);
              _controller.close();
            },
            onClose: () => widget.onClose(tab),
          ),
        const Divider(height: 1),
        MenuItemButton(
          key: const ValueKey('add-workspace-tab'),
          onPressed: canAdd
              ? () {
                  _controller.close();
                  widget.onAdd();
                }
              : null,
          leadingIcon: const Icon(Icons.add),
          child: Text(canAdd ? '新建标签页' : '已达到标签页上限（5/5）'),
        ),
      ],
      builder: (context, controller, child) => IconButton(
        key: const ValueKey('open-workspace-tabs'),
        tooltip: '窗口 · $tabCount/$maxReaderTabs',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: Badge(
          isLabelVisible: tabCount > 1,
          backgroundColor: colors.secondaryContainer,
          textColor: colors.onSecondaryContainer,
          label: Text('$tabCount'),
          child: const Icon(Icons.tab_outlined),
        ),
      ),
    );
  }

  String _details(ReaderTab tab) {
    if (!tab.isReader) return '知识库 · 条目列表';
    final item = tab.item!;
    final details = <String>['离线阅读', item.sourceLabel];
    if (item.sectionCount != null) details.add('${item.sectionCount} 节');
    final location = tab.location;
    if (location != null) details.add('读到第 ${location.sectionIndex + 1} 节');
    return details.join(' · ');
  }
}

class _WorkspaceTabOption extends StatelessWidget {
  const _WorkspaceTabOption({
    super.key,
    required this.tab,
    required this.isActive,
    required this.details,
    required this.onSelect,
    required this.onClose,
  });

  final ReaderTab tab;
  final bool isActive;
  final String details;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dismissible(
      key: ValueKey('dismiss-workspace-tab-${tab.id}'),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => onClose(),
      background: ColoredBox(color: colors.errorContainer),
      secondaryBackground: ColoredBox(color: colors.errorContainer),
      child: Material(
        color: isActive ? colors.secondaryContainer : Colors.transparent,
        child: SizedBox(
          height: 58,
          child: InkWell(
            onTap: onSelect,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Icon(
                    tab.isReader
                        ? Icons.menu_book_outlined
                        : Icons.library_books_outlined,
                    color: isActive
                        ? colors.onSecondaryContainer
                        : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tab.isReader ? tab.label : '条目列表',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          details,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: isActive
                                    ? colors.onSecondaryContainer
                                    : colors.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
