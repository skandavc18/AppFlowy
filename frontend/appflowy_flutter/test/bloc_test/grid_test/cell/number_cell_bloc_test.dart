import 'dart:async';
import 'dart:convert';

import 'package:appflowy/plugins/database/application/cell/bloc/number_cell_bloc.dart';
import 'package:appflowy/plugins/database/application/cell/cell_controller.dart';
import 'package:appflowy/plugins/database/application/cell/cell_data_loader.dart';
import 'package:appflowy/plugins/database/application/field/field_info.dart';
import 'package:appflowy_backend/protobuf/flowy-database2/protobuf.dart';
import 'package:appflowy_backend/protobuf/flowy-error/errors.pb.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'number cells keep formula source separate from displayed backend results',
      () async {
    final controller = _Controller(
      NumberCellData.fromCell(
        CellPB(data: utf8.encode('480'), formula: '=120*column("Quantity")'),
      ),
    );
    final bloc = NumberCellBloc(cellController: controller);
    addTearDown(bloc.close);
    expect(bloc.state.content, '480');
    expect(bloc.state.formula, '=120*column("Quantity")');
    bloc.add(const NumberCellEvent.updateCell('=120*5'));
    expect(await controller.saved.future, '=120*5');
    expect(bloc.state.content, '480');
    final updated = bloc.stream.firstWhere((state) => state.content == '600');
    controller.publish(const NumberCellData(value: '600'));
    await updated;
    expect(bloc.state.formula, isEmpty);
    final failedDependency =
        bloc.stream.firstWhere((state) => state.content.startsWith('#DIV/0!'));
    controller.publish(
      NumberCellData.fromCell(
        CellPB(
          formula: '=120/column("Quantity")',
          formulaError: '#DIV/0! Division by zero',
        ),
      ),
    );
    await failedDependency;
    expect(bloc.state.formula, '=120/column("Quantity")');
    expect(bloc.state.error, isNull);
  });

  test(
      'a rejected formula reports the error without replacing the saved value or source',
      () async {
    final controller = _Controller(
      const NumberCellData(value: '480', formula: '=120*column("Quantity")'),
    )..failure = FlowyError(msg: '#VALUE! Invalid formula');
    final bloc = NumberCellBloc(cellController: controller);
    addTearDown(bloc.close);
    final rejected = bloc.stream.firstWhere((state) => state.error != null);
    bloc.add(const NumberCellEvent.updateCell('=120*'));
    await rejected;
    expect(bloc.state.content, '480');
    expect(bloc.state.formula, '=120*column("Quantity")');
    expect(bloc.state.error, '#VALUE! Invalid formula');
  });
}

class _Controller extends Fake
    implements CellController<NumberCellData, String> {
  _Controller(this._data);

  NumberCellData _data;
  final saved = Completer<String>();
  FlowyError? failure;
  void Function(NumberCellData?)? _listener;

  @override
  FieldInfo get fieldInfo => _FieldInfo();

  @override
  NumberCellData? getCellData({bool loadIfNotExist = true}) => _data;

  @override
  VoidCallback? addListener({
    required void Function(NumberCellData?) onCellChanged,
    void Function(FieldInfo)? onFieldChanged,
  }) {
    _listener = onCellChanged;
    return () {};
  }

  @override
  void removeListener({
    required VoidCallback onCellChanged,
    void Function(FieldInfo)? onFieldChanged,
    VoidCallback? onRowMetaChanged,
  }) {
    _listener = null;
  }

  @override
  Future<void> saveCellData(
    String data, {
    bool debounce = false,
    void Function(FlowyError?)? onFinish,
  }) async {
    saved.complete(data);
    onFinish?.call(failure);
  }

  void publish(NumberCellData data) {
    _data = data;
    _listener?.call(data);
  }

  @override
  Future<void> dispose() async {}
}

class _FieldInfo extends Fake implements FieldInfo {
  @override
  bool? get wrapCellContent => true;
}
