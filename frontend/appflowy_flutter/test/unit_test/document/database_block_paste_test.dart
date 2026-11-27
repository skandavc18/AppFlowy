import 'dart:async';
import 'dart:convert';

import 'package:appflowy/plugins/document/presentation/editor_plugins/copy_and_paste/clipboard_service.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/copy_and_paste/custom_copy_command.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/copy_and_paste/paste_from_in_app_json.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/database/database_view_block_component.dart';
import 'package:appflowy/startup/startup.dart';
import 'package:appflowy_backend/protobuf/flowy-folder/view.pb.dart';
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('each database block and repeated paste gets a fresh database view',
      () async {
    final calls = <(String, String)>[];
    final discarded = <List<String>>[];
    final service = _service(calls, discarded);
    final nodes = [
      _database('grid'),
      Node(
        type: 'callout',
        children: [_database('board'), _database('calendar')],
      ),
    ];
    final first = await service.prepare(nodes, parentViewId: 'destination');
    final second = await service.prepare(nodes, parentViewId: 'destination');
    expect(calls, [
      ('source-grid', 'destination'),
      ('source-board', 'destination'),
      ('source-calendar', 'destination'),
      ('source-grid', 'destination'),
      ('source-board', 'destination'),
      ('source-calendar', 'destination'),
    ]);
    final copies = [
      first.nodes.first,
      ...first.nodes.last.children,
      second.nodes.first,
      ...second.nodes.last.children,
    ];
    expect(
      copies.map((node) => node.attributes[DatabaseBlockKeys.viewID]).toSet(),
      hasLength(6),
    );
    for (final node in copies) {
      expect(node.attributes[DatabaseBlockKeys.parentID], 'destination');
      expect(node.attributes[DatabaseBlockKeys.width], 640);
    }
    expect(nodes.first.attributes[DatabaseBlockKeys.viewID], 'source-grid');
    await first.discard();
    expect(discarded, [
      ['copy-1', 'copy-2', 'copy-3'],
    ]);
  });

  test('pasting a table preserves surrounding text in one undoable transaction',
      () async {
    final calls = <(String, String)>[];
    final service = _service(calls, []);
    final editor = _editor('beforeafter', offset: 6);
    expect(
      await editor.pasteInAppJson(
        _clipboard([_database('grid')]),
        parentViewId: 'destination',
        databases: service,
      ),
      isTrue,
    );
    final nodes = editor.document.root.children;
    expect(nodes.map((node) => node.type), ['paragraph', 'grid', 'paragraph']);
    expect(nodes.first.delta!.toPlainText(), 'before');
    expect(nodes.last.delta!.toPlainText(), 'after');
    expect(nodes.elementAt(1).attributes[DatabaseBlockKeys.viewID], 'copy-1');
    expect(editor.undoManager.undoStack.isEmpty, isFalse);
    editor.undoManager.undoStack.last.seal();
    editor.undoManager.undo();
    await Future<void>.value();
    expect(
      editor.document.root.children.single.delta!.toPlainText(),
      'beforeafter',
    );
    expect(editor.undoManager.undoStack.isEmpty, isTrue);
    expect(calls, hasLength(1));
  });

  test('cut markers reach nested databases and cut paste keeps their identity',
      () async {
    final clipboard = _Clipboard();
    getIt.pushNewScope();
    getIt.registerSingleton<ClipboardService>(clipboard);
    addTearDown(getIt.popScope);
    final original = Node(type: 'callout', children: [_database('grid')]);
    final editor =
        EditorState(document: Document(root: pageNode(children: [original])))
          ..disableSealTimer = true
          ..selection = Selection.collapsed(Position(path: [0]));
    addTearDown(editor.dispose);
    await copySelectionToClipboard(editor, isCut: true);
    final copied = Document.fromJson(jsonDecode(clipboard.data!.inAppJson!))
        .root
        .children
        .single
        .children
        .single;
    expect(copied.attributes[DatabaseBlockKeys.wasCut], isTrue);
    expect(
      original.children.single.attributes.containsKey(DatabaseBlockKeys.wasCut),
      isFalse,
    );
    final calls = <(String, String)>[];
    final prepared = await _service(calls, []).prepare(
      [copied],
      parentViewId: 'destination',
    );
    expect(calls, isEmpty);
    expect(
      prepared.nodes.single.attributes[DatabaseBlockKeys.viewID],
      'source-grid',
    );
    expect(
      prepared.nodes.single.attributes.containsKey(DatabaseBlockKeys.wasCut),
      isFalse,
    );
    await copySelectionToClipboard(editor);
    final normalCopy = Document.fromJson(jsonDecode(clipboard.data!.inAppJson!))
        .root
        .children
        .single
        .children
        .single;
    expect(
      normalCopy.attributes.containsKey(DatabaseBlockKeys.wasCut),
      isFalse,
    );
  });

  test(
      'a failed batch removes only new copies and never inserts linked fallbacks',
      () async {
    final discarded = <List<String>>[];
    final service = DatabaseBlockPasteService(
      duplicateView: (viewId, _) async {
        if (viewId == 'source-board') throw const DatabaseBlockPasteException();
        return ViewPB(id: 'copy-grid');
      },
      discardViews: (ids) async => discarded.add([...ids]),
    );
    final editor = _editor('keep this');
    await expectLater(
      editor.pasteInAppJson(
        _clipboard([_database('grid'), _database('board')]),
        parentViewId: 'destination',
        databases: service,
      ),
      throwsA(isA<DatabaseBlockPasteException>()),
    );
    expect(
      editor.document.root.children.single.delta!.toPlainText(),
      'keep this',
    );
    expect(discarded, [
      ['copy-grid'],
    ]);
    expect(editor.undoManager.undoStack, isEmpty);
  });

  test('a late database copy is discarded after the caret moves', () async {
    final copy = Completer<ViewPB>();
    final started = Completer<void>();
    final discarded = <List<String>>[];
    final editor = _editor('keep this');
    final paste = editor.pasteInAppJson(
      _clipboard([_database('grid')]),
      parentViewId: 'destination',
      databases: DatabaseBlockPasteService(
        duplicateView: (_, __) {
          started.complete();
          return copy.future;
        },
        discardViews: (ids) async => discarded.add([...ids]),
      ),
    );
    await started.future;
    editor.selection = Selection.collapsed(Position(path: [0], offset: 1));
    copy.complete(ViewPB(id: 'late-copy'));
    expect(await paste, isTrue);
    expect(
      editor.document.root.children.single.delta!.toPlainText(),
      'keep this',
    );
    expect(discarded, [
      ['late-copy'],
    ]);
  });

  test(
      'a missing destination or non-independent result cannot paste a reference',
      () async {
    final calls = <(String, String)>[];
    final editor = _editor('keep this');
    await expectLater(
      editor.pasteInAppJson(
        _clipboard([_database('grid')]),
        databases: _service(calls, []),
      ),
      throwsA(isA<DatabaseBlockPasteException>()),
    );
    expect(calls, isEmpty);
    await expectLater(
      DatabaseBlockPasteService(
        duplicateView: (id, _) async => ViewPB(id: id),
        discardViews: (_) async => fail('The original must never be discarded'),
      ).prepare([_database('grid')], parentViewId: 'destination'),
      throwsA(isA<DatabaseBlockPasteException>()),
    );
    expect(
      editor.document.root.children.single.delta!.toPlainText(),
      'keep this',
    );
  });

  test('ordinary text paste still works without a destination document',
      () async {
    final calls = <(String, String)>[];
    final editor = _editor('before', offset: 6);
    expect(
      await editor.pasteInAppJson(
        _clipboard([paragraphNode(text: 'after')]),
        databases: _service(calls, []),
      ),
      isTrue,
    );
    expect(
      editor.document.root.children.single.delta!.toPlainText(),
      'beforeafter',
    );
    expect(calls, isEmpty);
    expect(await editor.pasteInAppJson('not json'), isFalse);
  });
}

DatabaseBlockPasteService _service(
  List<(String, String)> calls,
  List<List<String>> discarded,
) =>
    DatabaseBlockPasteService(
      duplicateView: (viewId, parentId) async {
        calls.add((viewId, parentId));
        return ViewPB(id: 'copy-${calls.length}');
      },
      discardViews: (ids) async => discarded.add([...ids]),
    );

Node _database(String type) => Node(
      type: type,
      attributes: {
        DatabaseBlockKeys.viewID: 'source-$type',
        DatabaseBlockKeys.parentID: 'source-document',
        DatabaseBlockKeys.width: 640,
      },
    );

String _clipboard(List<Node> nodes) =>
    jsonEncode(Document(root: pageNode(children: nodes)).toJson());

EditorState _editor(String text, {int offset = 0}) {
  final editor = EditorState(
    document: Document(root: pageNode(children: [paragraphNode(text: text)])),
  )
    ..disableSealTimer = true
    ..editorStyle = const EditorStyle.desktop()
    ..selectionType = SelectionType.inline
    ..selection = Selection.collapsed(Position(path: [0], offset: offset));
  addTearDown(editor.dispose);
  return editor;
}

class _Clipboard extends Fake implements ClipboardService {
  ClipboardServiceData? data;

  @override
  Future<void> setData(ClipboardServiceData data) async => this.data = data;
}
