import 'dart:async';

import 'package:appflowy/plugins/database/application/cell/cell_controller_builder.dart';
import 'package:appflowy/plugins/database/application/cell/cell_data_loader.dart';
import 'package:appflowy/plugins/database/application/field/field_info.dart';
import 'package:appflowy_backend/log.dart';
import 'package:appflowy_backend/protobuf/flowy-error/errors.pb.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'number_cell_bloc.freezed.dart';

class NumberCellBloc extends Bloc<NumberCellEvent, NumberCellState> {
  NumberCellBloc({
    required this.cellController,
  }) : super(NumberCellState.initial(cellController)) {
    _dispatch();
    _startListening();
  }

  final NumberCellController cellController;
  void Function()? _onCellChangedFn;

  @override
  Future<void> close() async {
    if (_onCellChangedFn != null) {
      cellController.removeListener(
        onCellChanged: _onCellChangedFn!,
        onFieldChanged: _onFieldChangedListener,
      );
    }
    await cellController.dispose();
    return super.close();
  }

  void _dispatch() {
    on<NumberCellEvent>(
      (event, emit) async {
        await event.when(
          didReceiveCellUpdate: (cellData) {
            emit(
              state.copyWith(
                content: cellData?.displayValue ?? '',
                formula: cellData?.formula ?? '',
                error: null,
              ),
            );
          },
          didUpdateField: (fieldInfo) {
            final wrap = fieldInfo.wrapCellContent;
            if (wrap != null) {
              emit(state.copyWith(wrap: wrap));
            }
          },
          updateCell: (text) async {
            final editingValue =
                state.formula.isEmpty ? state.content : state.formula;
            if (editingValue != text) {
              emit(state.copyWith(error: null));
              FlowyError? failure;
              await cellController.saveCellData(
                text,
                onFinish: (error) => failure = error,
              );
              if (failure != null) {
                Log.error(failure);
                emit(state.copyWith(error: failure!.msg));
              }
            }
          },
        );
      },
    );
  }

  void _startListening() {
    _onCellChangedFn = cellController.addListener(
      onCellChanged: (cellContent) {
        if (!isClosed) {
          add(NumberCellEvent.didReceiveCellUpdate(cellContent));
        }
      },
      onFieldChanged: _onFieldChangedListener,
    );
  }

  void _onFieldChangedListener(FieldInfo fieldInfo) {
    if (!isClosed) {
      add(NumberCellEvent.didUpdateField(fieldInfo));
    }
  }
}

@freezed
class NumberCellEvent with _$NumberCellEvent {
  const factory NumberCellEvent.didReceiveCellUpdate(
    NumberCellData? cellContent,
  ) = _DidReceiveCellUpdate;
  const factory NumberCellEvent.didUpdateField(FieldInfo fieldInfo) =
      _DidUpdateField;
  const factory NumberCellEvent.updateCell(String text) = _UpdateCell;
}

@freezed
class NumberCellState with _$NumberCellState {
  const factory NumberCellState({
    required String content,
    required bool wrap,
    @Default('') String formula,
    String? error,
  }) = _NumberCellState;

  factory NumberCellState.initial(NumberCellController cellController) {
    final wrap = cellController.fieldInfo.wrapCellContent;
    final cell = cellController.getCellData();
    return NumberCellState(
      content: cell?.displayValue ?? '',
      formula: cell?.formula ?? '',
      wrap: wrap ?? true,
    );
  }
}
