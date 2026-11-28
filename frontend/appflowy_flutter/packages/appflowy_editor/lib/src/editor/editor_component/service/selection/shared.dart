import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

extension EditorStateSelection on EditorState {
  List<Node> getVisibleNodes(EditorScrollController controller) {
    final List<Node> sortedNodes = [];
    final positions = controller.visibleRangeNotifier.value;
    // https://github.com/AppFlowy-IO/AppFlowy/issues/3651
    final min = math.max(positions.$1 - 1, 0);
    final max = positions.$2;
    if (min < 0 || max < 0) {
      return sortedNodes;
    }

    int i = -1;
    for (final child in document.root.children) {
      i++;
      if (min > i) {
        continue;
      }
      if (i > max) {
        break;
      }
      sortedNodes.add(child);
    }
    return sortedNodes;
  }

  Node? getNodeInOffset(
    List<Node> sortedNodes,
    Offset offset,
    int start,
    int end,
  ) {
    if (start < 0 && end >= sortedNodes.length) {
      return null;
    }

    var min = _findCloseNode(
      sortedNodes,
      start,
      end,
      match: (index, rect) {
        final isMatch = rect.contains(offset);
        AppFlowyEditorLog.selection.debug(
          'findNodeInOffset: $index, rect: $rect, offset: $offset, isMatch: $isMatch',
        );
        return isMatch;
      },
      compare: (index, rect) => rect.bottom <= offset.dy,
    );

    final filteredNodes = List.of(sortedNodes)
      ..retainWhere((n) => n.rect.bottom == sortedNodes[min].rect.bottom);
    min = 0;
    if (filteredNodes.length > 1) {
      min = _findCloseNode(
        sortedNodes,
        0,
        filteredNodes.length - 1,
        match: (index, rect) {
          final isMatch = rect.contains(offset);
          AppFlowyEditorLog.selection.debug(
            'findNodeInOffset: $index, rect: $rect, offset: $offset, isMatch: $isMatch',
          );
          return isMatch;
        },
        compare: (index, rect) => rect.right <= offset.dx,
      );
    }

    final node = filteredNodes[min];
    if (node.children.isNotEmpty &&
        node.children.first.renderBox != null &&
        node.children.first.rect.top <= offset.dy) {
      final children = node.children.toList(growable: false)
        ..sort(
          (a, b) => a.rect.bottom != b.rect.bottom
              ? a.rect.bottom.compareTo(b.rect.bottom)
              : a.rect.left.compareTo(b.rect.left),
        );

      return getNodeInOffset(
        children,
        offset,
        0,
        children.length - 1,
      );
    }
    return node;
  }

  int _findCloseNode(
    List<Node> sortedNodes,
    int start,
    int end, {
    bool Function(int index, Rect rect)? match,
    required bool Function(int index, Rect rect) compare,
  }) {
    for (var i = start; i <= end; i++) {
      final rect = sortedNodes[i].rect;
      if (match != null && match(i, rect)) {
        return i;
      }
    }

    var min = start;
    var max = end;
    while (min <= max) {
      final mid = min + ((max - min) >> 1);
      final rect = sortedNodes[mid].rect;
      if (compare(mid, rect)) {
        min = mid + 1;
      } else {
        max = mid - 1;
      }
    }

    return min.clamp(start, end);
  }
}

mixin SelectionDropTarget<T extends StatefulWidget> on State<T> {
  AppFlowyDropTargetStyle get dropTargetStyle;
  Node? getNodeInOffset(Offset offset);

  OverlayEntry? _dropTargetEntry;

  @override
  void dispose() {
    removeDropTarget();
    super.dispose();
  }

  void removeDropTarget() {
    _dropTargetEntry?.remove();
    _dropTargetEntry = null;
  }

  void renderDropTargetForOffset(
    Offset offset, {
    DragAreaBuilder? builder,
    DragTargetNodeInterceptor? interceptor,
  }) {
    removeDropTarget();
    final data = getDropTargetRenderData(offset, interceptor: interceptor);
    final node = data?.cursorNode;
    final selectable = node?.selectable;
    if (node == null || selectable == null) {
      return;
    }

    final blockRect = selectable.getBlockRect();
    final isCloserToStart = listEquals(data?.dropPath, node.path);
    _dropTargetEntry = OverlayEntry(
      builder: (context) {
        if (builder != null) {
          return builder(
            context,
            DragAreaBuilderData(targetNode: node, dragOffset: offset),
          );
        }
        final overlayRenderBox =
            Overlay.of(context).context.findRenderObject() as RenderBox;
        final editorRenderBox =
            selectable.context.findRenderObject() as RenderBox;
        final editorOffset = editorRenderBox.localToGlobal(
          Offset.zero,
          ancestor: overlayRenderBox,
        );
        final indicatorTop =
            (isCloserToStart ? blockRect.top : blockRect.bottom) +
                editorOffset.dy;
        return Positioned(
          top: indicatorTop,
          left: blockRect.left + editorOffset.dx,
          child: Container(
            height: dropTargetStyle.height,
            width: blockRect.width,
            margin: dropTargetStyle.margin,
            constraints: dropTargetStyle.constraints,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(dropTargetStyle.borderRadius),
              color: dropTargetStyle.color,
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_dropTargetEntry!);
  }

  DropTargetRenderData? getDropTargetRenderData(
    Offset offset, {
    DragTargetNodeInterceptor? interceptor,
  }) {
    Node? node = getNodeInOffset(offset);
    if (node == null) {
      return null;
    }
    if (interceptor != null) {
      node = interceptor(context, node);
    }
    final selectable = node.selectable;
    if (selectable == null) {
      return null;
    }
    final blockRect = selectable.getBlockRect();
    final renderBox = selectable.context.findRenderObject() as RenderBox;
    final globalStart = renderBox.localToGlobal(blockRect.topLeft);
    final globalEnd = renderBox.localToGlobal(blockRect.bottomLeft);
    final isCloserToStart = (globalStart - offset).distanceSquared <
        (globalEnd - offset).distanceSquared;
    return DropTargetRenderData(
      dropPath: isCloserToStart ? node.path : node.path.next,
      cursorNode: node,
    );
  }
}
