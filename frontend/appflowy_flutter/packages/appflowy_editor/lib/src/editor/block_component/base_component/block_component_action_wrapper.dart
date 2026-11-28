import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/renderer/block_component_action.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

typedef BlockComponentActionBuilder = Widget Function(
  BuildContext context,
  BlockComponentActionState state,
);

typedef BlockComponentActionTrailingBuilder = Widget Function(
  BuildContext context,
  BlockComponentActionState state,
);

class BlockComponentActionWrapper extends StatefulWidget {
  const BlockComponentActionWrapper({
    super.key,
    required this.node,
    required this.child,
    required this.actionBuilder,
    this.actionTrailingBuilder,
  });

  final Node node;
  final Widget child;
  final BlockComponentActionBuilder actionBuilder;
  final BlockComponentActionTrailingBuilder? actionTrailingBuilder;

  @override
  State<BlockComponentActionWrapper> createState() =>
      _BlockComponentActionWrapperState();
}

class _BlockComponentActionWrapperState
    extends State<BlockComponentActionWrapper>
    implements BlockComponentActionState {
  final showActionsNotifier = ValueNotifier<bool>(false);

  bool isDisposed = false;
  bool _hovering = false;
  EditorState? _editorState;

  bool _alwaysShowActions = false;
  bool get alwaysShowActions => _alwaysShowActions;
  @override
  set alwaysShowActions(bool alwaysShowActions) {
    if (isDisposed) {
      return;
    }
    _alwaysShowActions = alwaysShowActions;
    _updateActions();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final editor = Provider.of<EditorState?>(context);
    final selectedActions =
        editor?.editorStyle.showBlockActionsOnSelection ?? false;
    final listened = selectedActions ? editor : null;
    if (!identical(listened, _editorState)) {
      _editorState?.selectionNotifier.removeListener(_updateActions);
      _editorState?.editableNotifier.removeListener(_updateActions);
      _editorState = listened;
      listened?.selectionNotifier.addListener(_updateActions);
      listened?.editableNotifier.addListener(_updateActions);
    }
    _updateActions();
  }

  @override
  void didUpdateWidget(covariant BlockComponentActionWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateActions();
  }

  void _updateActions() {
    if (isDisposed) return;
    final editor = _editorState;
    final selected = editor != null &&
        editor.editable &&
        listEquals(editor.selection?.start.path, widget.node.path);
    showActionsNotifier.value = _alwaysShowActions || _hovering || selected;
  }

  @override
  void initState() {
    super.initState();

    if (forceShowBlockAction) {
      alwaysShowActions = true;
      showActionsNotifier.value = true;
    }
  }

  @override
  void dispose() {
    isDisposed = true;
    _editorState?.selectionNotifier.removeListener(_updateActions);
    _editorState?.editableNotifier.removeListener(_updateActions);
    showActionsNotifier.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) {
        _hovering = true;
        _updateActions();
      },
      onExit: (_) {
        _hovering = false;
        _updateActions();
      },
      hitTestBehavior: HitTestBehavior.opaque,
      opaque: false,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: showActionsNotifier,
            builder: (context, value, child) => BlockComponentActionContainer(
              node: widget.node,
              showActions: value,
              actionBuilder: (context) => widget.actionBuilder(context, this),
            ),
          ),
          if (widget.actionTrailingBuilder != null)
            widget.actionTrailingBuilder!(
              context,
              this,
            ),
          Expanded(child: widget.child),
        ],
      ),
    );
  }
}
