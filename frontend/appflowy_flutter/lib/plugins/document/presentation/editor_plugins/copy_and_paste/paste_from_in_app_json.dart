import 'dart:convert';

import 'package:appflowy/plugins/document/presentation/editor_plugins/copy_and_paste/paste_from_attachments.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/database/database_view_block_component.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/simple_table/simple_table.dart';
import 'package:appflowy/workspace/application/view/view_service.dart';
import 'package:appflowy_backend/log.dart';
import 'package:appflowy_backend/protobuf/flowy-folder/view.pb.dart';
import 'package:appflowy_editor/appflowy_editor.dart';

bool isDatabaseBlock(Node node) => const {
      DatabaseBlockKeys.gridType,
      DatabaseBlockKeys.boardType,
      DatabaseBlockKeys.calendarType,
    }.contains(node.type);

class DatabaseBlockPasteException implements Exception {
  const DatabaseBlockPasteException();
}

class DatabaseBlockPasteService {
  const DatabaseBlockPasteService({
    this.duplicateView = _duplicateView,
    this.discardViews = _discardViews,
  });

  final Future<ViewPB> Function(String viewId, String parentViewId)
      duplicateView;
  final Future<void> Function(List<String> viewIds) discardViews;

  Future<PreparedDatabaseBlocks> prepare(
    List<Node> nodes, {
    required String parentViewId,
  }) async {
    final created = <String>[];
    var prepared = false;
    Future<Node> copy(Node node) async {
      final attributes = {...node.attributes};
      if (isDatabaseBlock(node)) {
        final wasCut = attributes.remove(DatabaseBlockKeys.wasCut) == true;
        if (!wasCut) {
          final viewId = attributes[DatabaseBlockKeys.viewID];
          if (viewId is! String || viewId.isEmpty || parentViewId.isEmpty) {
            Log.error(
              'A source table and destination document are required to copy a database block.',
            );
            throw const DatabaseBlockPasteException();
          }
          final view = await duplicateView(viewId, parentViewId);
          if (view.id.isEmpty || view.id == viewId) {
            Log.error(
              'Database block duplication did not return an independent view.',
            );
            throw const DatabaseBlockPasteException();
          }
          created.add(view.id);
          attributes[DatabaseBlockKeys.viewID] = view.id;
          attributes[DatabaseBlockKeys.parentID] = parentViewId;
        }
      }
      final children = <Node>[];
      for (final child in node.children) {
        children.add(await copy(child));
      }
      return Node(type: node.type, attributes: attributes, children: children);
    }

    try {
      final copies = <Node>[];
      for (final node in nodes) {
        copies.add(await copy(node));
      }
      prepared = true;
      return PreparedDatabaseBlocks(copies, created, discardViews);
    } finally {
      if (!prepared && created.isNotEmpty) await discardViews(created);
    }
  }

  static Future<ViewPB> _duplicateView(
    String viewId,
    String parentViewId,
  ) async {
    final source = (await ViewBackendService.getView(viewId)).fold(
      (view) => view,
      (error) {
        Log.error(error);
        throw const DatabaseBlockPasteException();
      },
    );
    return (await ViewBackendService.duplicate(
      view: source,
      parentViewId: parentViewId,
      openAfterDuplicate: false,
      includeChildren: true,
      syncAfterDuplicate: true,
      suffix: '',
    ))
        .fold(
      (view) => view,
      (error) {
        Log.error(error);
        throw const DatabaseBlockPasteException();
      },
    );
  }

  static Future<void> _discardViews(List<String> viewIds) async {
    final result = await ViewBackendService.deleteViews(viewIds: viewIds);
    result.onFailure(
      (error) => Log.error('Unable to discard unpasted table copies: $error'),
    );
  }
}

class PreparedDatabaseBlocks {
  PreparedDatabaseBlocks(this.nodes, this._createdViews, this._discardViews);

  final List<Node> nodes;
  final List<String> _createdViews;
  final Future<void> Function(List<String>) _discardViews;

  Future<void> discard() async {
    if (_createdViews.isNotEmpty) await _discardViews(_createdViews);
  }
}

bool _containsDatabase(Iterable<Node> nodes) => nodes
    .any((node) => isDatabaseBlock(node) || _containsDatabase(node.children));

extension PasteFromInAppJson on EditorState {
  Future<bool> pasteInAppJson(
    String inAppJson, {
    String? parentViewId,
    DatabaseBlockPasteService databases = const DatabaseBlockPasteService(),
    AttachmentPasteTarget? target,
  }) async {
    final List<Node> nodes;
    try {
      nodes = Document.fromJson(jsonDecode(inAppJson)).root.children.toList();
    } on FormatException {
      Log.info('Unable to decode the in-app clipboard representation.');
      return false;
    } on TypeError {
      Log.info('The in-app clipboard representation has an invalid structure.');
      return false;
    }

    // skip pasting a table block to another table block
    final containsTable =
        nodes.any((node) => node.type == SimpleTableBlockKeys.type);
    if (containsTable) {
      final selectedNodes = getSelectedNodes(withCopy: false);
      if (selectedNodes.any((node) => node.parentTableNode != null)) {
        return false;
      }
    }

    if (nodes.isEmpty) {
      Log.info('pasteInAppJson: nodes is empty');
      return false;
    }
    if (_containsDatabase(nodes)) {
      final pasteTarget = target ?? AttachmentPasteTarget(this);
      PreparedDatabaseBlocks? prepared;
      var inserted = false;
      try {
        if (!pasteTarget.isCurrent) return true;
        prepared =
            await databases.prepare(nodes, parentViewId: parentViewId ?? '');
        if (!pasteTarget.isCurrent) return true;
        inserted = await insertPastedAttachments(this, prepared.nodes);
        if (!inserted) {
          Log.error('The copied database blocks could not be inserted.');
          throw const DatabaseBlockPasteException();
        }
        return true;
      } finally {
        if (!inserted) await prepared?.discard();
        if (target == null) pasteTarget.dispose();
      }
    }
    // Text-only paste helpers silently ignore a non-delta block in a
    // populated paragraph. Reuse block insertion for copied media/embeds.
    if (nodes.every((node) => node.delta == null)) {
      return insertPastedAttachments(this, nodes);
    }
    if (nodes.length == 1) {
      Log.info('pasteInAppJson: single line node');
      await pasteSingleLineNode(nodes.first);
    } else {
      Log.info('pasteInAppJson: multi line nodes');
      await pasteMultiLineNodes(nodes);
    }
    return true;
  }
}
